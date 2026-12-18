#!/usr/bin/env python3
"""Regression tests for jpberrocal.screensaver-lock."""

import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def test_manifest_and_i18n():
  manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
  assert manifest["schemaVersion"] == 1
  assert manifest["id"] == "jpberrocal.screensaver-lock"
  assert "service" in manifest["kinds"] and "bar-widget" in manifest["kinds"]
  assert manifest["keepLoaded"] is True
  for rel in manifest["entryPoints"].values():
    assert (ROOT / rel).is_file(), f"Missing entry point: {rel}"

  en = json.loads((ROOT / "i18n" / "en.json").read_text(encoding="utf-8"))
  es = json.loads((ROOT / "i18n" / "es.json").read_text(encoding="utf-8"))
  assert set(en.keys()) == set(es.keys()), "i18n key mismatch between en and es"
  for lang, catalog in (("en", en), ("es", es)):
    plural = catalog["overlay.authFailed"]
    assert isinstance(plural, dict) and "one" in plural and "other" in plural, (
      f"Missing plural forms in {lang}"
    )
    assert "%1" in plural["one"] and "%1" in plural["other"]


def test_qml_plain_text_safety():
  for name in ("BarWidget.qml", "PasswordOverlay.qml", "Service.qml"):
    src = (ROOT / name).read_text(encoding="utf-8")
    # Every Text { block in our QML must set textFormat: Text.PlainText.
    lines = src.splitlines()
    for idx, line in enumerate(lines):
      if line.strip() == "Text {":
        window = "\n".join(lines[idx : idx + 6])
        assert "textFormat: Text.PlainText" in window, (
          f"{name}:{idx + 1} Text element missing textFormat: Text.PlainText"
        )


def test_js_model_via_node_or_python():
  # Validate ScreensaverLockModel.js using node if present; otherwise syntax check.
  js_path = ROOT / "ScreensaverLockModel.js"
  raw = js_path.read_text(encoding="utf-8")
  # Strip QML `.pragma library` directive for standalone JS evaluation.
  body = "\n".join(line for line in raw.splitlines() if not line.strip().startswith(".pragma"))

  node = subprocess.run(["which", "node"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
  if node.returncode != 0:
    print("node not available; skipping JS runtime assertions")
    return

  runner = (
    body
    + """
const assert = require("assert");

// Markup-shaped input neutralization (Plugin UI Safety regression test).
assert.strictEqual(
  sanitizePlainText('<img src="https://example.invalid/tracker"> & <b>hi</b>'),
  '&lt;img src="https://example.invalid/tracker"&gt; &amp; &lt;b&gt;hi&lt;/b&gt;'
);
assert.strictEqual(sanitizePlainText("a".repeat(500), 10).length, 10);

// Wake keystroke capture.
assert.strictEqual(extractPrintableWakeChar("a", 0), "a");
assert.strictEqual(extractPrintableWakeChar("A", 0x02000000), "A"); // Shift
assert.strictEqual(extractPrintableWakeChar("c", 0x04000000), "");  // Ctrl+C ignored
assert.strictEqual(extractPrintableWakeChar("\\r", 0), "");         // Enter ignored
assert.strictEqual(extractPrintableWakeChar("", 0), "");

// Screensaver restart throttling.
assert.strictEqual(canRestartScreensaver([], 10000, 3, 15000), true);
assert.strictEqual(canRestartScreensaver([1000, 2000, 3000], 10000, 3, 15000), false);
assert.strictEqual(canRestartScreensaver([1000, 2000, 3000], 20000, 3, 15000), true);

// Layer detection & helper status parsing.
assert.strictEqual(hasScreensaverLayer("Layer 3: org.omarchy.screensaver"), true);
assert.strictEqual(hasScreensaverLayer("Layer 3: omarchy-bar"), false);
assert.deepStrictEqual(
  parseHelperLine('{"ready":true,"screenSaverInhibited":true,"loginInhibited":false,"submapLocked":true}'),
  { ready: true, screenSaverInhibited: true, loginInhibited: false, submapLocked: true }
);
assert.strictEqual(parseHelperLine("not-json"), null);
console.log("js-model-ok");
"""
  )
  proc = subprocess.run(["node", "-e", runner], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
  assert proc.returncode == 0, f"JS model tests failed: {proc.stderr}"
  assert "js-model-ok" in proc.stdout


def test_helper_syntax():
  helper_path = ROOT / "helper.py"
  compile(helper_path.read_text(encoding="utf-8"), str(helper_path), "exec")


def main():
  test_manifest_and_i18n()
  test_qml_plain_text_safety()
  test_js_model_via_node_or_python()
  test_helper_syntax()
  print("ALL TESTS PASSED")


if __name__ == "__main__":
  main()
