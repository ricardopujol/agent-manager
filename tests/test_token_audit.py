"""Tests for scripts/token-audit.py (stdlib unittest; run: py -3.14 -I tests/test_token_audit.py -v)."""
import importlib.util
import pathlib
import sys
import unittest

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the repo

_SPEC = importlib.util.spec_from_file_location(
    "token_audit", pathlib.Path(__file__).resolve().parent.parent / "scripts" / "token-audit.py")
ta = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(ta)

RESULT = {"type": "tool_result", "tool_use_id": "toolu_1", "content": "x" * 400}


class ToolEvents(unittest.TestCase):
    def test_a_tool_result_and_its_api_request_blob_count_once(self):
        # Dexter, PR #44 finding 1: the blob replays the same result.
        user = {"type": "user", "message": {"role": "user", "content": [RESULT]}}
        blob = {"type": "api-request-blob", "message": {"role": "user", "content": [RESULT]}}
        events = list(ta.tool_events(user)) + list(ta.tool_events(blob))
        self.assertEqual(events, [("result", "toolu_1", 400)])

    def test_tool_use_is_read_from_assistant_records(self):
        rec = {"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": "toolu_2", "name": "Bash", "input": {"command": "npm test"}}]}}
        self.assertEqual(list(ta.tool_events(rec)), [("use", "toolu_2", "Bash", {"command": "npm test"})])


class ResultChars(unittest.TestCase):
    def test_an_image_counts_what_the_model_sees_not_its_base64(self):
        content = [{"type": "image", "source": {"type": "base64", "data": "A" * 300_000}}]
        self.assertEqual(ta.result_chars(content), ta.IMAGE_TOKENS * 4)

    def test_text_blocks_count_their_text(self):
        self.assertEqual(ta.result_chars([{"type": "text", "text": "abcd"}]), 4)
        self.assertEqual(ta.result_chars("abcdef"), 6)
        self.assertEqual(ta.result_chars(None), 0)


class Rebuild(unittest.TestCase):
    def test_growth_inside_the_ttl_is_not_a_rebuild(self):
        # Dexter finding 4: four Reads after request 1 grow the cache; that's not a rebuild.
        self.assertFalse(ta.is_rebuild(20, {"cache_creation_input_tokens": 40_000, "cache_read_input_tokens": 25_000}))

    def test_a_big_rewrite_after_the_ttl_is_a_rebuild(self):
        self.assertTrue(ta.is_rebuild(560, {"cache_creation_input_tokens": 200_000}))

    def test_a_small_write_after_a_gap_is_not(self):
        self.assertFalse(ta.is_rebuild(560, {"cache_creation_input_tokens": 5_000}))
        self.assertFalse(ta.is_rebuild(None, {"cache_creation_input_tokens": 200_000}))

    def test_a_request_that_mostly_hit_the_cache_is_not(self):
        # Dexter R2-1: 210k read from cache plus 40k new is growth, not a rebuild.
        self.assertFalse(ta.is_rebuild(900, {"cache_creation_input_tokens": 40_000,
                                             "cache_read_input_tokens": 210_000}, "main"))

    def test_main_sessions_use_the_one_hour_ttl(self):
        self.assertFalse(ta.is_rebuild(900, {"cache_creation_input_tokens": 200_000}, "main"))
        self.assertTrue(ta.is_rebuild(4000, {"cache_creation_input_tokens": 200_000}, "main"))


class Prices(unittest.TestCase):
    def test_opus_5_5_is_not_priced_as_opus_5(self):
        self.assertEqual(ta.price("claude-opus-5-5"), (4, 20, 0.20))
        self.assertEqual(ta.price("claude-opus-5"), (5, 25, 0.50))

    def test_an_unknown_model_has_no_price(self):
        # Miguel Y2: a future fable-5-3 must show up as UNPRICED, not as Fable 5.
        self.assertIsNone(ta.price("claude-fable-5-3"))

    def test_a_dated_id_matches_its_base(self):
        self.assertEqual(ta.price("claude-haiku-4-5-20251001"), ta.PRICES["claude-haiku-4-5"])

    def test_cost_splits_cache_writes_by_ttl(self):
        total, parts = ta.cost("claude-opus-5-5", {
            "input_tokens": 0, "output_tokens": 0, "cache_read_input_tokens": 0,
            "cache_creation_input_tokens": 2_000_000,
            "cache_creation": {"ephemeral_5m_input_tokens": 1_000_000, "ephemeral_1h_input_tokens": 1_000_000}})
        self.assertAlmostEqual(parts["cache_write"], 4 * 1.25 + 4 * 2.0)
        self.assertAlmostEqual(total, 13.0)


class Paths(unittest.TestCase):
    def test_a_workflow_agent_belongs_to_its_session(self):
        # Dexter finding 3: rel[-3] was "workflows" for these.
        rel = ("C--proj", "sess-1", "subagents", "workflows", "wf_x", "agent-abc.jsonl")
        self.assertEqual(ta.session_of(rel), ("sess-1", True))

    def test_a_main_session_is_its_file_stem(self):
        self.assertEqual(ta.session_of(("C--proj", "sess-2.jsonl")), ("sess-2", False))

    def test_repo_of_groups_worktrees_and_scratch(self):
        self.assertEqual(ta.repo_of("C--Users-you-VibeCode-music-pipeline-feat-x"), "music-pipeline")
        self.assertEqual(ta.repo_of("C--Users-you-VibeCode-claude-custom-dev"), "claude-custom")
        self.assertEqual(ta.repo_of("C--Users-you-AppData-Local-Temp-claude-x"), "(temp/scratch)")


class MainOnAFixtureTree(unittest.TestCase):
    """Dexter R2-5: pin main()'s wiring (rebuild cause, journal skip, window edge) on a tiny tree."""

    def _asst(self, mid, t, cc, cr, tools=()):
        content = [{"type": "tool_use", "id": f"tu_{mid}", "name": "Bash", "input": {"command": c}} for c in tools]
        return {"type": "assistant", "timestamp": t.isoformat().replace("+00:00", "Z"), "message": {
            "id": mid, "model": "claude-sonnet-5-5", "content": content, "usage": {
                "input_tokens": 1, "output_tokens": 10, "cache_creation_input_tokens": cc,
                "cache_read_input_tokens": cr}}}

    def test_rebuild_cause_journal_skip_and_window_edge(self):
        import contextlib, datetime, io, json, tempfile
        now = datetime.datetime.now(datetime.timezone.utc)
        with tempfile.TemporaryDirectory() as root:
            sub = pathlib.Path(root, "C--Users-you-VibeCode-demo-dev", "sess-1", "subagents")
            sub.mkdir(parents=True)
            old = now - datetime.timedelta(days=30)
            rows = [
                self._asst("m0", old, 40_000, 0),  # before the window: sets prev_t, not counted
                self._asst("m1", now - datetime.timedelta(minutes=20), 40_000, 0, ["npm test"]),
                self._asst("m2", now - datetime.timedelta(minutes=10), 200_000, 0),  # 10 min idle: rebuild
            ]
            (sub / "agent-a1.jsonl").write_text("\n".join(json.dumps(r) for r in rows), encoding="utf-8")
            (sub / "agent-a1.meta.json").write_text(json.dumps({"agentType": "python-pro"}), encoding="utf-8")
            (sub / "journal.jsonl").write_text(json.dumps(self._asst("j1", now, 999_999, 0)), encoding="utf-8")
            saved, ta.ROOT = ta.ROOT, pathlib.Path(root)
            saved_tmp, tempfile.tempdir = tempfile.tempdir, root  # the summary JSON lands in the fixture, not real %TEMP%
            out = io.StringIO()
            try:
                with contextlib.redirect_stdout(out):
                    ta.main(["x", "14"])
            finally:
                ta.ROOT, tempfile.tempdir = saved, saved_tmp
        text = out.getvalue()
        self.assertIn("Bash: npm test", text)            # m2's cause = the call that ran during its gap
        # m1 comes 30 days after m0 (before the window): judged as a resumed session's rebuild,
        # not as a session's first request (Dexter #6). m2 after 10 idle minutes is the second.
        self.assertIn("subagent  n=    2", text)
        self.assertIn("reqs=2 ", text)                   # m0 itself isn't counted
        self.assertNotIn("999,999", text)                # journal.jsonl isn't an agent run
        self.assertIn("python-pro", text)


if __name__ == "__main__":
    unittest.main()
