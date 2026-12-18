.pragma library

var PROMPT_AUTO_HIDE_MS = 10000
var MAX_SCREENSAVER_RESTARTS = 3
var RESTART_WINDOW_MS = 15000
var LAYER_POLL_INTERVAL_MS = 40
var LAYER_POLL_MAX_ATTEMPTS = 15
var MAX_TEXT_LENGTH = 256

// Neutralize markup-shaped text before passing dynamic strings into any
// shared tooltip or notification sink whose internal Text format is AutoText.
function sanitizePlainText(value, maxLength) {
  var limit = typeof maxLength === "number" && maxLength > 0 ? maxLength : MAX_TEXT_LENGTH
  var text = String(value === undefined || value === null ? "" : value)
  text = text.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "")
  text = text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  if (text.length > limit) text = text.slice(0, limit)
  return text
}

// Decide whether a wake keystroke should be seeded into the password buffer
// when the user starts typing directly from the hidden-prompt screensaver.
function extractPrintableWakeChar(keyText, modifiers) {
  if (!keyText || typeof keyText !== "string") return ""
  var mods = Number(modifiers || 0)
  // Ignore Control/Alt/Meta shortcuts (Qt.ControlModifier=0x04000000,
  // Qt.AltModifier=0x08000000, Qt.MetaModifier=0x10000000).
  if ((mods & (0x04000000 | 0x08000000 | 0x10000000)) !== 0) return ""
  if (keyText.length === 0) return ""
  for (var i = 0; i < keyText.length; i++) {
    var code = keyText.charCodeAt(i)
    if (code < 0x20 || code === 0x7f) return ""
  }
  return keyText
}

// Track screensaver restart timestamps inside a sliding window so a broken
// screensaver binary never causes a tight respawn loop.
function pruneRestartTimestamps(timestamps, nowMs, windowMs) {
  var list = Array.isArray(timestamps) ? timestamps : []
  var span = typeof windowMs === "number" && windowMs > 0 ? windowMs : RESTART_WINDOW_MS
  var cutoff = nowMs - span
  var kept = []
  for (var i = 0; i < list.length; i++) {
    var ts = Number(list[i])
    if (isFinite(ts) && ts >= cutoff && ts <= nowMs + 1000) kept.push(ts)
  }
  return kept
}

function canRestartScreensaver(timestamps, nowMs, maxRestarts, windowMs) {
  var limit = typeof maxRestarts === "number" && maxRestarts >= 0 ? maxRestarts : MAX_SCREENSAVER_RESTARTS
  var recent = pruneRestartTimestamps(timestamps, nowMs, windowMs)
  return recent.length < limit
}

function hasScreensaverLayer(layersOutput) {
  return String(layersOutput || "").indexOf("org.omarchy.screensaver") !== -1
}

function parseHelperLine(line) {
  var trimmed = String(line || "").trim()
  if (!trimmed || trimmed.charAt(0) !== "{") return null
  try {
    var parsed = JSON.parse(trimmed)
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null
    return {
      ready: parsed.ready === true,
      screenSaverInhibited: parsed.screenSaverInhibited === true,
      loginInhibited: parsed.loginInhibited === true,
      submapLocked: parsed.submapLocked === true
    }
  } catch (e) {
    return null
  }
}
