import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import qs.Commons
import qs.Commons as Commons
import "ScreensaverLockModel.js" as Model

Item {
  id: root

  // Injected by omarchy-shell when loading this plugin as a service.
  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  readonly property string userName: Quickshell.env("USER") || Quickshell.env("LOGNAME") || ""
  readonly property string sourceDir: manifest && manifest.__sourceDir
    ? String(manifest.__sourceDir)
    : Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string helperScriptPath: sourceDir + "/helper.py"

  property bool active: false
  property bool overlayMounted: false
  property bool promptVisible: false
  property string promptScreenName: ""
  property bool screensaverRunning: false
  property bool stoppingScreensaver: false
  property bool authenticating: false
  property bool hasAuthError: false
  property int failedAttempts: 0
  property string enteredPassword: ""
  property string pendingPassword: ""
  property bool screenSaverInhibited: false
  property bool loginInhibited: false
  property bool submapLocked: false
  property bool lockPamConfigured: false
  property bool systemAuthPamConfigured: false
  property int layerPollAttempts: 0
  property bool layerProbePending: false
  property var screensaverRestartTimes: []

  readonly property string pamServiceName: lockPamConfigured
    ? "omarchy-lock-password"
    : (systemAuthPamConfigured ? "system-auth" : "login")

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function logEvent(event, details) {
    var suffix = details ? ": " + String(details) : ""
    console.log("screensaver-lock " + new Date().toISOString() + " " + event + suffix)
  }

  function statusJson() {
    return JSON.stringify({
      active: root.active,
      overlayMounted: root.overlayMounted,
      promptVisible: root.promptVisible,
      screensaverRunning: root.screensaverRunning,
      screenSaverInhibited: root.screenSaverInhibited,
      loginInhibited: root.loginInhibited,
      submapLocked: root.submapLocked,
      pamService: root.pamServiceName
    })
  }

  function primaryScreenName() {
    var screens = Quickshell.screens || []
    for (var i = 0; i < screens.length; i++) {
      if (screens[i] && screens[i].name) return String(screens[i].name)
    }
    return ""
  }

  function sendHelperCommand(cmd) {
    if (!helperProcess.running) return
    helperProcess.write(String(cmd) + "\n")
  }

  function resetAuthState() {
    enteredPassword = ""
    pendingPassword = ""
    authenticating = false
    hasAuthError = false
    failedAttempts = 0
    if (passwordPam.active) passwordPam.abort()
  }

  function activate() {
    if (root.active) {
      logEvent("activate-ignored", "already active")
      return "already-active"
    }
    if (root.shell && root.shell.sessionLocked) {
      logEvent("activate-ignored", "system session locked")
      return "session-locked"
    }
    if (!root.userName) {
      logEvent("activate-denied", "missing userName")
      return "error:no-user"
    }

    logEvent("activate")
    resetAuthState()
    root.stoppingScreensaver = false
    root.screensaverRestartTimes = []
    root.promptVisible = false
    root.promptScreenName = primaryScreenName()
    root.overlayMounted = false
    root.active = true

    // 1. Start idle/sleep inhibitor + Hyprland submap lock immediately.
    startHelper()

    // 2. Launch the current system screensaver (force ignores idle toggle).
    launchScreensaver()

    // 3. Wait briefly for org.omarchy.screensaver to map on wlr-layer-shell
    //    so our Overlay PanelWindow stacks strictly above it.
    root.layerPollAttempts = 0
    layerPollTimer.restart()
    return "ok"
  }

  function startHelper() {
    root.screenSaverInhibited = false
    root.loginInhibited = false
    root.submapLocked = false
    if (helperProcess.running) helperProcess.running = false
    helperForceKillTimer.stop()
    helperProcess.command = ["/usr/bin/python3", "-B", root.helperScriptPath, "--submap"]
    helperProcess.running = true
  }

  function launchScreensaver() {
    root.stoppingScreensaver = false
    if (screensaverProcess.running) screensaverProcess.running = false
    screensaverProcess.command = ["omarchy-launch-screensaver", "force"]
    screensaverProcess.running = true
    root.screensaverRunning = true
  }

  function mountOverlayAboveScreensaver() {
    if (!root.active) return
    layerPollTimer.stop()
    if (root.overlayMounted) {
      // Bounce mount briefly so a relaunched screensaver never sits above the overlay.
      root.overlayMounted = false
      remountTimer.restart()
    } else {
      root.overlayMounted = true
    }
  }

  function revealPrompt(screenName, initialChar) {
    if (!root.active) return
    if (screenName) root.promptScreenName = String(screenName)
    else if (!root.promptScreenName) root.promptScreenName = primaryScreenName()

    var wasVisible = root.promptVisible
    root.promptVisible = true
    if (!wasVisible) {
      sendHelperCommand("cursor:show")
      if (initialChar && initialChar.length > 0 && !root.authenticating) {
        root.enteredPassword = root.enteredPassword + initialChar
      }
    }
    promptHideTimer.restart()
  }

  function hidePrompt() {
    if (!root.active || root.authenticating) return
    promptHideTimer.stop()
    root.promptVisible = false
    root.enteredPassword = ""
    root.hasAuthError = false
    sendHelperCommand("cursor:hide")
  }

  function notePromptActivity(screenName) {
    if (!root.active || !root.promptVisible) return
    if (screenName && !root.promptScreenName) root.promptScreenName = String(screenName)
    if (!root.authenticating) promptHideTimer.restart()
  }

  function submitPassword(value) {
    var password = String(value || "")
    if (!root.active || root.authenticating || password.length === 0) return

    promptHideTimer.stop()
    root.pendingPassword = password
    root.hasAuthError = false
    root.authenticating = true

    if (!passwordPam.start()) {
      handlePasswordFailure()
      return
    }
    Qt.callLater(respondToPasswordPrompt)
  }

  function respondToPasswordPrompt() {
    if (!root.authenticating || !passwordPam.active || !passwordPam.responseRequired) return
    passwordPam.respond(root.pendingPassword)
  }

  function handlePasswordFailure() {
    if (!root.authenticating) return
    root.authenticating = false
    root.pendingPassword = ""
    if (!root.active) return

    root.enteredPassword = ""
    root.failedAttempts += 1
    root.hasAuthError = true
    promptHideTimer.restart()
    logEvent("auth-failed", "attempts=" + root.failedAttempts)
  }

  function finishUnlock() {
    if (!root.active) return
    logEvent("unlocked")

    layerPollTimer.stop()
    remountTimer.stop()
    promptHideTimer.stop()
    screensaverRestartTimer.stop()

    root.stoppingScreensaver = true
    root.active = false
    root.overlayMounted = false
    root.promptVisible = false
    root.screensaverRunning = false
    resetAuthState()

    // Stop screensaver cleanly.
    if (screensaverProcess.running) screensaverProcess.running = false
    if (!screensaverCleanupProcess.running) screensaverCleanupProcess.running = true

    // Ask helper to reset submap, restore cursor visibility, and release inhibits.
    if (helperProcess.running) {
      sendHelperCommand("unlock")
      helperForceKillTimer.restart()
    } else {
      root.screenSaverInhibited = false
      root.loginInhibited = false
      root.submapLocked = false
    }
  }

  function handleScreensaverExited(exitCode) {
    root.screensaverRunning = false
    if (root.stoppingScreensaver || !root.active) return

    var now = Date.now()
    var recent = Model.pruneRestartTimestamps(root.screensaverRestartTimes, now)
    if (!Model.canRestartScreensaver(recent, now)) {
      logEvent("screensaver-fallback", "exitCode=" + exitCode + " keeping solid overlay")
      if (!root.overlayMounted) root.overlayMounted = true
      return
    }

    recent.push(now)
    root.screensaverRestartTimes = recent
    logEvent("screensaver-relaunch", "exitCode=" + exitCode + " count=" + recent.length)
    screensaverRestartTimer.restart()
  }

  Component.onDestruction: {
    layerPollTimer.stop()
    remountTimer.stop()
    promptHideTimer.stop()
    screensaverRestartTimer.stop()
    helperForceKillTimer.stop()
    root.stoppingScreensaver = true
    if (passwordPam.active) passwordPam.abort()
    if (screensaverProcess.running) screensaverProcess.running = false
    if (helperProcess.running) helperProcess.running = false
  }

  // Probe PAM configuration files so we use Omarchy's password PAM stack when
  // available and fall back cleanly otherwise.
  FileView {
    id: lockPamProbe
    path: "/etc/pam.d/omarchy-lock-password"
    printErrors: false
    onLoaded: root.lockPamConfigured = true
    onLoadFailed: root.lockPamConfigured = false
  }

  FileView {
    id: systemAuthPamProbe
    path: "/etc/pam.d/system-auth"
    printErrors: false
    onLoaded: root.systemAuthPamConfigured = true
    onLoadFailed: root.systemAuthPamConfigured = false
  }

  // PAM password verification.
  PamContext {
    id: passwordPam
    config: root.pamServiceName
    user: root.userName

    onResponseRequiredChanged: root.respondToPasswordPrompt()
    onPamMessage: root.respondToPasswordPrompt()

    onCompleted: function(result) {
      if (!root.authenticating) return
      if (!root.active) {
        root.authenticating = false
        root.pendingPassword = ""
        return
      }
      if (result === PamResult.Success) {
        root.authenticating = false
        root.pendingPassword = ""
        root.finishUnlock()
      } else {
        root.handlePasswordFailure()
      }
    }

    onError: function() {
      root.handlePasswordFailure()
    }
  }

  // Fullscreen transparent overlay on every monitor while active.
  Variants {
    model: root.active && root.overlayMounted ? Quickshell.screens : []

    PasswordOverlay {
      required property var modelData
      screen: modelData
      strings: strings
      screensaverRunning: root.screensaverRunning
      promptVisible: root.promptVisible
      isPromptScreen: root.promptScreenName === "" || String(modelData.name || "") === root.promptScreenName
      authenticating: root.authenticating
      enteredPassword: root.enteredPassword
      failedAttempts: root.failedAttempts
      hasAuthError: root.hasAuthError

      onRevealPromptRequested: function(screenName, initialChar) {
        root.revealPrompt(screenName, initialChar)
      }
      onHidePromptRequested: root.hidePrompt()
      onPasswordTextEdited: function(text) {
        root.enteredPassword = text
      }
      onSubmitPasswordRequested: function(password) {
        root.submitPassword(password)
      }
      onActivityDetected: function(screenName) {
        root.notePromptActivity(screenName)
      }
      onClearErrorRequested: {
        root.hasAuthError = false
      }
    }
  }

  // System screensaver process (native Rust Wayland layer-shell overlay).
  Process {
    id: screensaverProcess
    onExited: function(exitCode) {
      root.handleScreensaverExited(exitCode)
    }
  }

  // Fallback cleanup to ensure no screensaver process outlives unlock.
  Process {
    id: screensaverCleanupProcess
    command: ["pkill", "-f", "[/]usr/lib/omarchy-screensaver/omarchy-screensaver"]
  }

  // Lifecycle helper holding D-Bus idle/sleep inhibits and Hyprland submap.
  Process {
    id: helperProcess
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) {
        var status = Model.parseHelperLine(line)
        if (!status) return
        root.screenSaverInhibited = status.screenSaverInhibited
        root.loginInhibited = status.loginInhibited
        root.submapLocked = status.submapLocked
      }
    }
    onExited: function() {
      helperForceKillTimer.stop()
      root.screenSaverInhibited = false
      root.loginInhibited = false
      root.submapLocked = false
    }
  }

  // Probe hyprctl layers so we map our Overlay PanelWindow immediately after
  // org.omarchy.screensaver registers its wlr-layer-shell surface.
  Process {
    id: layerProbeProcess
    command: ["hyprctl", "layers"]
    stdout: StdioCollector {
      onStreamFinished: {
        root.layerProbePending = false
        if (!root.active) return
        if (Model.hasScreensaverLayer(text)) {
          root.mountOverlayAboveScreensaver()
        } else if (root.layerPollAttempts >= Model.LAYER_POLL_MAX_ATTEMPTS) {
          root.mountOverlayAboveScreensaver()
        } else {
          layerPollTimer.restart()
        }
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && root.active && !root.overlayMounted) {
        root.layerProbePending = false
        root.mountOverlayAboveScreensaver()
      }
    }
  }

  Timer {
    id: layerPollTimer
    interval: Model.LAYER_POLL_INTERVAL_MS
    repeat: false
    onTriggered: {
      if (!root.active) return
      root.layerPollAttempts += 1
      if (root.layerPollAttempts > Model.LAYER_POLL_MAX_ATTEMPTS) {
        root.mountOverlayAboveScreensaver()
        return
      }
      if (!root.layerProbePending && !layerProbeProcess.running) {
        root.layerProbePending = true
        layerProbeProcess.running = true
      } else {
        layerPollTimer.restart()
      }
    }
  }

  Timer {
    id: remountTimer
    interval: 25
    repeat: false
    onTriggered: {
      if (root.active) root.overlayMounted = true
    }
  }

  Timer {
    id: screensaverRestartTimer
    interval: 150
    repeat: false
    onTriggered: {
      if (!root.active) return
      root.launchScreensaver()
      root.layerPollAttempts = 0
      layerPollTimer.restart()
    }
  }

  Timer {
    id: promptHideTimer
    interval: Model.PROMPT_AUTO_HIDE_MS
    repeat: false
    onTriggered: root.hidePrompt()
  }

  Timer {
    id: helperForceKillTimer
    interval: 1000
    repeat: false
    onTriggered: {
      if (helperProcess.running) helperProcess.running = false
    }
  }

  ShellIpc {
    target: "jpberrocal.screensaver-lock"

    function activate(): string {
      return root.activate()
    }

    function status(): string {
      return root.statusJson()
    }
  }
}
