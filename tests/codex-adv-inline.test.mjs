// Run: node --test tests/codex-adv-inline.test.mjs
// Drives references/codex/codex-adv-inline.mjs against a fake plugin root, so no real Codex call is made.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "references", "codex", "codex-adv-inline.mjs");

function fakePlugin({ content = "diff --git a/x b/x\n+ok\n", status = 0, finalMessage = '{"verdict":"approve","findings":[]}' } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "codex-fake-"));
  const libDir = path.join(root, "scripts", "lib");
  fs.mkdirSync(libDir, { recursive: true });
  fs.mkdirSync(path.join(root, "schemas"));
  fs.writeFileSync(path.join(root, "schemas", "review-output.schema.json"), "{}");
  fs.writeFileSync(path.join(libDir, "git.mjs"), `
export const resolveReviewTarget = () => ({ label: "fake" });
export const collectReviewContext = () => ({ target: { label: "fake" }, collectionGuidance: "", content: ${JSON.stringify(content)}, fileCount: 1, repoRoot: "." });`);
  fs.writeFileSync(path.join(libDir, "prompts.mjs"), `
export const loadPromptTemplate = () => "{{REVIEW_INPUT}}";
export const interpolateTemplate = (t) => t;`);
  fs.writeFileSync(path.join(libDir, "codex.mjs"), `
export const readOutputSchema = () => ({});
export const runAppServerTurn = async () => ({ status: ${status}, finalMessage: ${JSON.stringify(finalMessage)} });
export const parseStructuredOutput = (raw, fb) => { try { return { parsed: raw ? JSON.parse(raw) : null, parseError: raw ? null : "empty", ...fb }; } catch (e) { return { parsed: null, parseError: e.message, ...fb }; } };`);
  return root;
}

const run = (args, env = {}) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8", env: { ...process.env, ...env } });

test("no arguments prints usage and exits 2 before touching the plugin", () => {
  const r = run([], { CODEX_PLUGIN_ROOT: path.join(os.tmpdir(), "does-not-exist-codex") });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /usage:/);
});

test("a missing plugin gives a clear message, not a stack trace", () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "codex-home-"));
  const env = { HOME: home, USERPROFILE: home, CODEX_PLUGIN_ROOT: "" };
  const r = run([".", "develop"], env);
  assert.equal(r.status, 2);
  assert.match(r.stderr, /Codex plugin not found/);
});

test("a clean structured review exits 0", () => {
  const r = run([".", "develop"], { CODEX_PLUGIN_ROOT: fakePlugin() });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).parsed.verdict, "approve");
});

test("a failed Codex run exits 1, never reads as clean", () => {
  const r = run([".", "develop"], { CODEX_PLUGIN_ROOT: fakePlugin({ status: 1 }) });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /Codex run failed/);
});

test("an empty or unparsable answer exits 1", () => {
  for (const finalMessage of ["", "not json"]) {
    const r = run([".", "develop"], { CODEX_PLUGIN_ROOT: fakePlugin({ finalMessage }) });
    assert.equal(r.status, 1, `finalMessage=${JSON.stringify(finalMessage)}`);
  }
});

test("a diff over the inline cap is refused before any Codex call", () => {
  const root = fakePlugin({ content: "x".repeat(2000), finalMessage: "" });
  const r = run([".", "develop"], { CODEX_PLUGIN_ROOT: root, CODEX_MAX_INLINE_BYTES: "1000" });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /cap 1000/);
});

test("the newest plugin version is picked numerically (1.0.10 over 1.0.9)", () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "codex-home-"));
  const parent = path.join(home, ".claude", "plugins", "cache", "openai-codex", "codex");
  fs.mkdirSync(path.join(parent, "1.0.9"), { recursive: true }); // no libs: picking it would crash on import
  fs.cpSync(fakePlugin(), path.join(parent, "1.0.10"), { recursive: true });
  const r = run([".", "develop"], { HOME: home, USERPROFILE: home, CODEX_PLUGIN_ROOT: "" });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /1\.0\.10/);
});
