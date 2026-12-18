// The Codex plugin's adversarial-review path, with the diff forced inline (its default only inlines <=2 files,
// and on Windows Codex's read-only sandbox can't run git to collect it itself, so bigger diffs come back
// as an empty "No material findings").
// Usage: node codex-adv-inline.mjs <repo cwd> <base ref> [focus]
// Plugin root: $CODEX_PLUGIN_ROOT, else the newest version under ~/.claude/plugins/cache/openai-codex/codex.
// Inline cap: $CODEX_MAX_INLINE_BYTES (default 400000); a bigger diff is refused rather than sent.
// Exit codes: 0 = Codex returned a structured review, 1 = Codex failed or returned nothing usable, 2 = bad input.
// Depends on the plugin's internal libs (scripts/lib/*.mjs, checked against 1.0.6); a plugin update can break it.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const fail = (code, msg) => {
  console.error(msg);
  process.exit(code);
};

const [cwd, base, focus] = process.argv.slice(2);
if (!cwd || !base) fail(2, "usage: node codex-adv-inline.mjs <repo cwd> <base ref> [focus]");

function pluginRoot() {
  if (process.env.CODEX_PLUGIN_ROOT) return process.env.CODEX_PLUGIN_ROOT;
  const parent = path.join(os.homedir(), ".claude", "plugins", "cache", "openai-codex", "codex");
  const versions = fs.existsSync(parent) ? fs.readdirSync(parent).filter((v) => /^\d+(\.\d+)*$/.test(v)) : [];
  if (!versions.length) fail(2, `Codex plugin not found under ${parent}; install the openai-codex plugin or set CODEX_PLUGIN_ROOT.`);
  const num = (v) => v.split(".").map(Number);
  versions.sort((a, b) => {
    const [x, y] = [num(a), num(b)];
    for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) - (y[i] ?? 0);
    return 0;
  });
  return path.join(parent, versions.at(-1));
}

const ROOT = pluginRoot();
const lib = (f) => pathToFileURL(path.join(ROOT, "scripts", "lib", f)).href;
const { collectReviewContext, resolveReviewTarget } = await import(lib("git.mjs"));
const { loadPromptTemplate, interpolateTemplate } = await import(lib("prompts.mjs"));
const { runAppServerTurn, readOutputSchema, parseStructuredOutput } = await import(lib("codex.mjs"));

const MAX_INLINE_BYTES = Number(process.env.CODEX_MAX_INLINE_BYTES) || 400_000;
const target = resolveReviewTarget(cwd, { base, scope: "branch" });
const context = collectReviewContext(cwd, target, { includeDiff: true });
// The plugin caps its own diffBytes at its inline limit, so measure what will actually be sent.
const inlineBytes = Buffer.byteLength(context.content ?? "", "utf8");
if (inlineBytes > MAX_INLINE_BYTES) {
  fail(2, `[inline] diff is ${inlineBytes} bytes (cap ${MAX_INLINE_BYTES}); use a closer base ref, or raise CODEX_MAX_INLINE_BYTES.`);
}
const prompt = interpolateTemplate(loadPromptTemplate(ROOT, "adversarial-review"), {
  REVIEW_KIND: "Adversarial Review",
  TARGET_LABEL: context.target.label,
  USER_FOCUS: `${focus || "No extra focus provided."} Shell commands may be blocked in your sandbox; the full diff is inline below.`,
  REVIEW_COLLECTION_GUIDANCE: context.collectionGuidance,
  REVIEW_INPUT: context.content
});
console.error(`[inline] plugin ${ROOT}; ${context.fileCount} files, ${inlineBytes} inline bytes, prompt ${prompt.length} chars`);
const result = await runAppServerTurn(context.repoRoot, {
  prompt,
  sandbox: "read-only",
  outputSchema: readOutputSchema(path.join(ROOT, "schemas", "review-output.schema.json")),
  onProgress: (m) => console.error(typeof m === "string" ? m : JSON.stringify(m).slice(0, 200))
});
const parsed = parseStructuredOutput(result.finalMessage, { status: result.status, failureMessage: result.error?.message ?? result.stderr });
console.log(JSON.stringify(parsed, null, 2));
// A failed or unparsed run must never read as "no findings".
if (result.status !== 0 || parsed.parsed == null) {
  fail(1, `[inline] Codex run failed (status ${result.status}): ${parsed.parseError ?? "no structured output"}`);
}
