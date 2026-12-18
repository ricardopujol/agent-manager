"""Read-only token audit over ~/.claude/projects/**/*.jsonl, priced at API rates as a proxy for quota weight.

Usage: py -3.14 -I scripts/token-audit.py [days=14]
Prints tables (by kind, cost part, cache rebuilds and what ran before them, model, repo, agent type,
entrypoint, day, tool-result volume, skills, top sessions) and writes a summary JSON to the temp folder.
Nothing else is written. Ledger: designs/context-budget.md. Tests: tests/test_token_audit.py.
"""
import collections
import datetime
import json
import os
import pathlib
import re
import sys
import tempfile

ROOT = pathlib.Path.home() / ".claude" / "projects"

#: $/MTok (input, output, cache read), from the claude-api skill's price sheet (cached 2026-11-03).
#: Cache reads there are not a fixed 0.1x: Opus 5.5 and Fable 5.2 list $0.20, Sonnet 5.5 $0.10.
#: Cache writes: 1.25x input for the 5-minute TTL, 2x for the 1-hour TTL.
PRICES = {
    "claude-fable-5-2": (8, 40, 0.20), "claude-mythos-5-2": (8, 40, 0.20),
    "claude-fable-5-1": (10, 50, 1.0), "claude-fable-5": (10, 50, 1.0),
    "claude-opus-5-5": (4, 20, 0.20), "claude-opus-5": (5, 25, 0.50),
    "claude-opus-4-8": (5, 25, 0.50), "claude-opus-4-7": (5, 25, 0.50), "claude-opus-4-6": (5, 25, 0.50),
    "claude-sonnet-5-5": (2, 10, 0.10), "claude-sonnet-5": (2, 10, 0.20), "claude-sonnet-4-6": (3, 15, 0.30),
    "claude-haiku-5-5": (0.1, 0.5, 0.01), "claude-haiku-4-5": (1, 5, 0.10),
}
CACHE_TTL_SEC = {"subagent": 300, "main": 3600}  # prompt-cache TTL: subagents 5 min, main sessions 1 h
REBUILD_MIN_TOKENS = 30_000  # a re-write this big after an idle gap is a rebuild, not growth
IMAGE_TOKENS = 1_500         # what the model sees for one image block, not its base64 length


def price(model):
    """Exact id, or the id plus a date suffix. An unknown model (a future fable-5-3) returns None."""
    if model in PRICES:
        return PRICES[model]
    base = re.sub(r"-20\d{6}$", "", model)
    return PRICES.get(base)


def cost(model, u):
    """(total $, parts) for one assistant message's usage; (0, {}) when the model has no price."""
    p = price(model)
    if not p:
        return 0.0, {}
    i, o, cr = p
    cc = u.get("cache_creation") or {}
    c5 = cc.get("ephemeral_5m_input_tokens", 0) or 0
    c1 = cc.get("ephemeral_1h_input_tokens", 0) or 0
    cct = u.get("cache_creation_input_tokens", 0) or 0
    if c5 + c1 < cct:
        c5 += cct - (c5 + c1)
    parts = {
        "input": (u.get("input_tokens", 0) or 0) * i,
        "cache_write": c5 * i * 1.25 + c1 * i * 2.0,
        "cache_read": (u.get("cache_read_input_tokens", 0) or 0) * cr,
        "output": (u.get("output_tokens", 0) or 0) * o,
    }
    parts = {k: v / 1e6 for k, v in parts.items()}
    return sum(parts.values()), parts


def repo_of(dirname):
    n = dirname.lower()
    if "appdata-local-temp" in n:
        return "(temp/scratch)"
    m = re.search(r"vibecode-(.+?)-(dev|feat-.*|fix-.*|chore-.*|spike-.*|wip-.*|refactor-.*|docs-.*|test-.*|-claude-worktrees-.*)$", n)
    if m:
        return m.group(1)
    m = re.search(r"vibecode-(.+)$", n)
    return m.group(1) if m else n


def session_of(rel):
    """(session id, is_subagent) from a path relative to ROOT. Handles subagents/workflows/wf_x/agent-*.jsonl."""
    if "subagents" in rel:
        return rel[rel.index("subagents") - 1], True
    return pathlib.PurePath(rel[-1]).stem, False


def result_chars(content):
    """What a tool result costs in context, in chars (~4 per token). Images count IMAGE_TOKENS each."""
    if content is None:
        return 0
    if isinstance(content, str):
        return len(content)
    n = 0
    for b in content if isinstance(content, list) else [content]:
        if isinstance(b, dict):
            if b.get("type") == "image":
                n += IMAGE_TOKENS * 4
            elif b.get("type") == "text":
                n += len(b.get("text", ""))
            else:
                n += len(json.dumps(b))
        else:
            n += len(str(b))
    return n


def tool_events(record):
    """Yield ('use', id, name, input) and ('result', id, chars) from one transcript record.

    Only real conversation records count: 'api-request-blob' and other replay records repeat
    the same tool results and would double every number (Dexter, PR #44 finding 1).
    """
    if record.get("type") not in ("assistant", "user"):
        return
    content = (record.get("message") or {}).get("content")
    if not isinstance(content, list):
        return
    for b in content:
        if not isinstance(b, dict):
            continue
        if b.get("type") == "tool_use":
            yield "use", b.get("id"), b.get("name", "?"), b.get("input") or {}
        elif b.get("type") == "tool_result":
            yield "result", b.get("tool_use_id"), result_chars(b.get("content"))


def is_rebuild(gap_sec, usage, kind="subagent"):
    """A big cache re-write after the cache's TTL expired, larger than what was still read from cache.

    Growth (new Reads) is not one, and neither is a request that mostly hit the cache (Dexter, PR #44 R2-1).
    """
    cc = usage.get("cache_creation_input_tokens", 0) or 0
    cr = usage.get("cache_read_input_tokens", 0) or 0
    return (gap_sec is not None and gap_sec > CACHE_TTL_SEC[kind]
            and cc > REBUILD_MIN_TOKENS and cc > cr)


def tool_label(name, inp):
    if name in ("Bash", "PowerShell"):
        head = " ".join((inp.get("command") or "").split()[:3])[:50]
        return f"{name}: {head}"
    return name


def _open_path(p):
    s = str(p)
    if os.name == "nt" and len(s) >= 240 and not s.startswith("\\\\?\\"):
        s = "\\\\?\\" + s
    return s


def main(argv):
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    days =int(argv[1]) if len(argv) > 1 and argv[1].isdigit() else 14
    since = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
    D = lambda: collections.defaultdict(float)
    by_model, by_repo, by_kind, by_agent, by_day, by_part, by_entry = D(), D(), D(), D(), D(), D(), D()
    agent_runs, entry_sessions = collections.Counter(), collections.Counter()
    tool_chars, tool_calls, skill_calls = collections.Counter(), collections.Counter(), collections.Counter()
    rebuild_cost, rebuild_n = D(), collections.Counter()
    rebuild_cause = collections.Counter()
    unpriced = collections.Counter()
    sessions, seen, first_ctx = {}, set(), []
    reqs, ctx_sum = collections.Counter(), D()
    skipped = 0

    files = []
    for p in ROOT.rglob("*.jsonl"):
        try:
            if datetime.datetime.fromtimestamp(os.stat(_open_path(p)).st_mtime, datetime.timezone.utc) >= since:
                files.append(p)
        except OSError:
            skipped += 1

    for p in files:
        rel = p.relative_to(ROOT).parts
        repo = repo_of(rel[0])
        session, is_sub = session_of(rel)
        if is_sub and not p.stem.startswith("agent-"):
            continue  # workflow journals etc. are not agent runs
        kind = "subagent" if is_sub else "main"
        atype = "main"
        if is_sub:
            try:
                with open(_open_path(p.with_name(p.stem + ".meta.json")), encoding="utf-8") as mf:
                    mj = json.load(mf)
                atype = mj.get("spawnedAgentType") or mj.get("customAgentType") or mj.get("agentType") or "?"
            except (OSError, ValueError):
                atype = "?"
            if "compact" in p.stem:
                atype = "compaction"
            agent_runs[atype] += 1
        s = sessions.setdefault(session, {"repo": repo, "cost": 0.0, "main_cost": 0.0, "sub_cost": 0.0,
                                           "reqs": 0, "max_ctx": 0, "subs": 0, "start": None})
        s["subs"] += is_sub
        tool_names, last_tool, prev_t, first, entry, fcost = {}, None, None, True, None, 0.0
        try:
            fh = open(_open_path(p), encoding="utf-8", errors="replace")
            lines = fh.readlines()
            fh.close()
        except OSError:
            skipped += 1
            continue
        for line in lines:
            if entry is None and '"entrypoint"' in line:
                m = re.search(r'"entrypoint":"([^"]+)"', line)
                entry = m.group(1) if m else None
            if '"usage"' not in line and '"tool_result"' not in line and '"tool_use"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            t = None
            if d.get("timestamp"):
                try:
                    t = datetime.datetime.fromisoformat(d["timestamp"].replace("Z", "+00:00"))
                except ValueError:
                    t = None
            in_window = t is None or t >= since
            prior_tool = last_tool  # what ran during the gap before this record, not this record's own calls
            for ev in tool_events(d):
                if ev[0] == "use":
                    _, tid, name, inp = ev
                    tool_names[tid] = name
                    last_tool = tool_label(name, inp)
                    if name == "Skill" and in_window:
                        skill_calls[inp.get("skill", "?")] += 1
                elif in_window:
                    _, tid, n = ev
                    nm = tool_names.get(tid, "?")
                    tool_chars[(kind, nm)] += n
                    tool_calls[(kind, nm)] += 1
            if d.get("type") != "assistant" or '"usage"' not in line:
                continue
            msg = d.get("message") or {}
            mid = msg.get("id") or d.get("requestId")
            if mid is None or mid in seen:
                continue
            seen.add(mid)
            model = msg.get("model", "?")
            if model == "<synthetic>":
                continue
            u = msg.get("usage") or {}
            gap = (t - prev_t).total_seconds() if (t and prev_t) else None
            was_first = first
            first, prev_t = False, t or prev_t
            if not in_window:
                continue  # before the window: it still sets prev_t and first, so the next request is judged right
            c, parts = cost(model, u)
            if price(model) is None:
                unpriced[model] += 1
            ctx = sum((u.get(k, 0) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
            if was_first and not is_sub:
                first_ctx.append(ctx)
            if not was_first and is_rebuild(gap, u, kind):
                rebuild_cost[kind] += parts.get("cache_write", 0)
                rebuild_n[kind] += 1
                if is_sub:
                    rebuild_cause[prior_tool or "?"] += 1
            by_model[model] += c
            by_repo[repo] += c
            by_kind[kind] += c
            by_agent[atype] += c
            if t:
                by_day[t.date().isoformat()] += c
            for k, v in parts.items():
                by_part[(kind, k)] += v
            reqs[kind] += 1
            ctx_sum[kind] += ctx
            fcost += c
            s["cost"] += c
            s["main_cost" if not is_sub else "sub_cost"] += c
            s["reqs"] += 1
            s["max_ctx"] = max(s["max_ctx"], ctx)
            if t and (s["start"] is None or t.isoformat() < s["start"]):
                s["start"] = t.isoformat()
        if not is_sub and fcost:
            by_entry[(entry or "?", repo)] += fcost
            entry_sessions[(entry or "?", repo)] += 1

    total = sum(by_kind.values())
    pct = lambda v: f"{v / total:5.1%}" if total else "  n/a"

    def table(title, rows, fmt):
        print(f"\n## {title}")
        for r in rows:
            print("  " + fmt(r))

    print(f"Window: last {days} days (UTC), {len(files)} files, {skipped} unreadable, total API-equivalent ${total:,.0f}")
    if unpriced:
        print("UNPRICED models (counted as $0):", dict(unpriced))
    table("By kind", sorted(by_kind.items(), key=lambda x: -x[1]),
          lambda r: f"{r[0]:<10} ${r[1]:>9,.0f}  {pct(r[1])}  reqs={reqs[r[0]]:,}  avg ctx/req={ctx_sum[r[0]] / max(reqs[r[0]], 1):,.0f} tok")
    table("Cost parts (kind, part)", sorted(by_part.items(), key=lambda x: -x[1]),
          lambda r: f"{r[0][0]:<9}{r[0][1]:<12} ${r[1]:>9,.0f}  {pct(r[1])}")
    table(f"Cache rebuilds (> {REBUILD_MIN_TOKENS:,} tok re-written, more than was read, after the TTL: subagent 5 min, main 1 h)", rebuild_cost.items(),
          lambda r: f"{r[0]:<9} n={rebuild_n[r[0]]:>5}  ${r[1]:,.0f}")
    table("Subagent rebuilds: the tool call that ran during the gap", rebuild_cause.most_common(12),
          lambda r: f"{r[1]:>5}  {r[0]}")
    table("By model", sorted(by_model.items(), key=lambda x: -x[1]), lambda r: f"{r[0]:<22} ${r[1]:>9,.0f}  {pct(r[1])}")
    table("By repo", sorted(by_repo.items(), key=lambda x: -x[1])[:15], lambda r: f"{r[0]:<28} ${r[1]:>9,.0f}  {pct(r[1])}")
    table("By agent type", sorted(by_agent.items(), key=lambda x: -x[1])[:30],
          lambda r: f"{r[0]:<34} ${r[1]:>8,.0f}  {pct(r[1])}" + ("" if r[0] == "main" else
                    f"  runs={agent_runs.get(r[0], 0):>4}  ${r[1] / max(agent_runs.get(r[0], 1), 1):,.1f}/run"))
    table("Main sessions by entrypoint and repo (sdk-cli = headless claude -p)", sorted(by_entry.items(), key=lambda x: -x[1])[:10],
          lambda r: f"{r[0][0]:<8} {r[0][1]:<26} sessions={entry_sessions[r[0]]:>5}  ${r[1]:>8,.0f}")
    table("By day (UTC)", sorted(by_day.items()), lambda r: f"{r[0]}  ${r[1]:,.0f}")
    fc = sorted(first_ctx)
    if fc:
        print(f"\n## Main-session first-request context: median {fc[len(fc) // 2]:,} tok, p10 {fc[len(fc) // 10]:,}, p90 {fc[len(fc) * 9 // 10]:,}  (n={len(fc)})")
    table("Top tool-result volume (kind, tool)", tool_chars.most_common(15),
          lambda r: f"{r[0][0]:<9}{r[0][1]:<28} calls={tool_calls[r[0]]:>6,}  ~{r[1] / 4:>12,.0f} tok  avg ~{r[1] / 4 / max(tool_calls[r[0]], 1):,.0f}")
    table("Skill invocations (Skill tool only; typed /commands aren't counted)", skill_calls.most_common(25), lambda r: f"{r[0]:<30} {r[1]}")
    table("Top sessions", sorted(sessions.items(), key=lambda x: -x[1]["cost"])[:12],
          lambda r: f"{r[0][:8]} {r[1]['repo']:<22} ${r[1]['cost']:>7,.0f} (main ${r[1]['main_cost']:,.0f} / subs ${r[1]['sub_cost']:,.0f}, {r[1]['subs']} subagents) reqs={r[1]['reqs']:,} maxctx={r[1]['max_ctx']:,}")
    mc = sorted(v["max_ctx"] for v in sessions.values() if v["reqs"] > 5)
    if mc:
        print(f"\n## Session max context: median {mc[len(mc) // 2]:,}, p90 {mc[len(mc) * 9 // 10]:,}, max {mc[-1]:,}; over 300k: {sum(1 for x in mc if x > 300_000)} of {len(mc)}")

    out = pathlib.Path(tempfile.gettempdir()) / f"token_audit_{days}d.json"
    out.write_text(json.dumps({
        "days": days, "total": total, "by_kind": by_kind, "by_model": by_model, "by_repo": by_repo,
        "by_agent": by_agent, "agent_runs": agent_runs, "by_day": by_day,
        "by_part": {f"{k[0]}:{k[1]}": v for k, v in by_part.items()},
        "rebuild": rebuild_cost, "rebuild_cause": dict(rebuild_cause.most_common(25)), "skills": skill_calls,
        "entry": {f"{k[0]}:{k[1]}": v for k, v in by_entry.items()},
        "tool_tok": {f"{k[0]}:{k[1]}": v / 4 for k, v in tool_chars.most_common(40)},
    }, indent=1, default=float), encoding="utf-8")
    print(f"\nWrote {out}")


if __name__ == "__main__":
    main(sys.argv)
