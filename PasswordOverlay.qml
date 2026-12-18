import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ScreensaverLockModel.js" as Model

PanelWindow {
  id: overlayWindow

  property var strings: null
  property bool screensaverRunning: false
  property bool promptVisible: false
  property bool isPromptScreen: true
  property bool authenticating: false
  property string enteredPassword: ""
  property int failedAttempts: 0
  property bool hasAuthError: false
  property bool syncingPasswordText: false
  property bool viewReady: false

  readonly property int fieldWidth: 381
  readonly property int fieldHeight: 67
  readonly property int outlineThickness: 3
  readonly property int fieldFontSize: Math.round(Style.font.heading * 1.125)
  readonly property int passwordDotFontSize: Math.round(Style.font.heading * 1.33)
  readonly property int passwordDotLetterSpacing: Math.round(Style.font.heading * 0.19)
  readonly property real passwordDotScale: dotMetrics.advanceWidth > 0
    ? Math.min(1, (passwordInput.width - 4) / dotMetrics.advanceWidth)
    : 1
  readonly property bool showCard: promptVisible && isPromptScreen
  readonly property bool showPasswordCursor: showCard && !authenticating && !hasAuthError
  readonly property var inputBorderSpec: hasAuthError
    ? Border.surfaceSpec("lock", "border-error", Commons.Color.lock.borderError, overlayWindow.outlineThickness, "border-alpha")
    : Border.surfaceSpec("lock", "border-active", Commons.Color.lock.borderActive, overlayWindow.outlineThickness, "border-alpha")

  readonly property string screenName: overlayWindow.screen ? String(overlayWindow.screen.name || "") : ""
  readonly property string placeholderLabel: strings ? strings.t("overlay.enterPassword") : "Enter password"
  readonly property string checkingLabel: strings ? strings.t("overlay.checking") : "Checking..."
  readonly property string hintLabel: strings ? strings.t("overlay.hideHint") : "Press Esc to return to screensaver"
  readonly property string errorLabel: hasAuthError && strings
    ? strings.tn("overlay.authFailed", failedAttempts).arg(Commons.I18n.formatNumber(failedAttempts))
    : ""

  signal revealPromptRequested(string screenName, string initialChar)
  signal hidePromptRequested()
  signal passwordTextEdited(string text)
  signal submitPasswordRequested(string password)
  signal activityDetected(string screenName)
  signal clearErrorRequested()

  Binding { target: overlayWindow.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
  Binding { target: overlayWindow.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

  visible: true
  anchors { top: true; bottom: true; left: true; right: true }
  color: screensaverRunning ? "transparent" : Commons.Color.background
  WlrLayershell.namespace: "jpberrocal-screensaver-lock"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
  exclusionMode: ExclusionMode.Ignore

  function isModifierOnlyKey(key) {
    return key === Qt.Key_Shift
      || key === Qt.Key_Control
      || key === Qt.Key_Alt
      || key === Qt.Key_Meta
      || key === Qt.Key_Super_L
      || key === Qt.Key_Super_R
      || key === Qt.Key_AltGr
      || key === Qt.Key_CapsLock
      || key === Qt.Key_NumLock
      || key === Qt.Key_ScrollLock
  }

  function dropsAutoRepeat(key) {
    return key !== Qt.Key_Backspace && key !== Qt.Key_Delete
  }

  function syncPasswordText() {
    if (passwordInput.text === enteredPassword) return
    syncingPasswordText = true
    passwordInput.text = enteredPassword
    passwordInput.cursorPosition = passwordInput.text.length
    syncingPasswordText = false
  }

  function restoreFocus() {
    if (showCard && passwordInput.enabled) {
      passwordInput.forceActiveFocus()
    } else if (!promptVisible) {
      wakeCatcher.forceActiveFocus()
    }
  }

  onEnteredPasswordChanged: syncPasswordText()

  onShowCardChanged: {
    Qt.callLater(restoreFocus)
  }

  onPromptVisibleChanged: {
    Qt.callLater(restoreFocus)
  }

  onAuthenticatingChanged: {
    if (!authenticating) Qt.callLater(restoreFocus)
  }

  onFailedAttemptsChanged: {
    if (!viewReady) return
    if (failedAttempts > 0 && !Style.reduceMotion) {
      shakeAnimation.restart()
    } else {
      shakeAnimation.stop()
      shakeTransform.x = 0
    }
  }

  Component.onCompleted: {
    viewReady = true
    syncPasswordText()
    Qt.callLater(restoreFocus)
  }

  TextMetrics {
    id: dotMetrics
    font.family: Style.font.family
    font.pixelSize: overlayWindow.passwordDotFontSize
    font.letterSpacing: overlayWindow.passwordDotLetterSpacing
    text: "●".repeat(passwordInput.text.length)
  }

  // Hidden focus target while the prompt is dismissed: catches the first
  // keypress to reveal the password box (seeding printable characters so the
  // user can type immediately without losing the first letter).
  Item {
    id: wakeCatcher
    anchors.fill: parent
    focus: !overlayWindow.showCard

    Keys.onPressed: function(event) {
      if (overlayWindow.isModifierOnlyKey(event.key)) {
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Escape && overlayWindow.promptVisible) {
        overlayWindow.hidePromptRequested()
        event.accepted = true
        return
      }
      var seed = Model.extractPrintableWakeChar(event.text, event.modifiers)
      overlayWindow.revealPromptRequested(overlayWindow.screenName, seed)
      event.accepted = true
    }
  }

  // Subtle backdrop scrim only when the prompt is open, keeping the live
  // screensaver clearly visible underneath while improving field contrast.
  Rectangle {
    id: scrim
    anchors.fill: parent
    color: Qt.rgba(0, 0, 0, 0.38)
    opacity: overlayWindow.promptVisible ? 1 : 0
    visible: opacity > 0

    Behavior on opacity {
      NumberAnimation {
        duration: Style.duration(overlayWindow.promptVisible ? 180 : 120)
        easing.type: Easing.OutCubic
      }
    }
  }

  // Fullscreen pointer catcher: hides cursor when prompt is dismissed and
  // intercepts all clicks so omarchy-screensaver never receives input.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    hoverEnabled: false
    cursorShape: overlayWindow.promptVisible ? Qt.ArrowCursor : Qt.BlankCursor

    onPressed: function(mouse) {
      mouse.accepted = true
      if (!overlayWindow.promptVisible) {
        overlayWindow.revealPromptRequested(overlayWindow.screenName, "")
      } else if (!overlayWindow.isPromptScreen) {
        overlayWindow.revealPromptRequested(overlayWindow.screenName, "")
      } else {
        overlayWindow.activityDetected(overlayWindow.screenName)
        overlayWindow.restoreFocus()
      }
    }
  }

  // Centered password prompt container, following Omarchy's native lock screen
  // visual language and Plugin Motion rules.
  Item {
    id: promptContainer
    anchors.centerIn: parent
    width: overlayWindow.fieldWidth
    height: inputField.height + hintText.implicitHeight + Style.space(14)
    opacity: overlayWindow.showCard ? 1 : 0
    scale: overlayWindow.showCard ? 1 : 0.96
    visible: opacity > 0

    Behavior on opacity {
      NumberAnimation {
        duration: Style.duration(overlayWindow.showCard ? 180 : 120)
        easing.type: Easing.OutCubic
      }
    }

    Behavior on scale {
      NumberAnimation {
        duration: Style.duration(overlayWindow.showCard ? 180 : 120)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    BorderSurface {
      id: inputField
      width: overlayWindow.fieldWidth
      height: overlayWindow.fieldHeight
      anchors.top: parent.top
      anchors.horizontalCenter: parent.horizontalCenter
      color: Commons.Color.lock.background
      borderSpec: overlayWindow.inputBorderSpec
      radius: Style.cornerRadius
      clip: true

      transform: Translate {
        id: shakeTransform

        SequentialAnimation on x {
          id: shakeAnimation
          running: false
          NumberAnimation { to: -14; duration: Style.duration(45); easing.type: Easing.OutQuad }
          NumberAnimation { to: 12; duration: Style.duration(65); easing.type: Easing.InOutSine }
          NumberAnimation { to: -8; duration: Style.duration(55); easing.type: Easing.InOutSine }
          NumberAnimation { to: 4; duration: Style.duration(45); easing.type: Easing.InOutSine }
          NumberAnimation { to: 0; duration: Style.duration(40); easing.type: Easing.OutQuad }
        }
      }

      TextInput {
        id: passwordInput
        anchors.fill: parent
        anchors.topMargin: inputField.borderTop
        anchors.rightMargin: inputField.borderRight + 18
        anchors.bottomMargin: inputField.borderBottom
        anchors.leftMargin: inputField.borderLeft + 18
        verticalAlignment: TextInput.AlignVCenter
        horizontalAlignment: TextInput.AlignHCenter
        activeFocusOnPress: true
        clip: true
        enabled: overlayWindow.showCard && !overlayWindow.authenticating
        readOnly: overlayWindow.authenticating
        echoMode: TextInput.Password
        passwordCharacter: "\u25CF"
        passwordMaskDelay: 0
        color: Commons.Color.lock.text
        selectionColor: Commons.Color.lock.selection
        selectedTextColor: Commons.Color.lock.text
        font.family: Style.font.family
        font.pixelSize: text.length > 0
          ? Math.max(1, Math.floor(overlayWindow.passwordDotFontSize * overlayWindow.passwordDotScale))
          : overlayWindow.fieldFontSize
        font.letterSpacing: text.length > 0
          ? overlayWindow.passwordDotLetterSpacing * overlayWindow.passwordDotScale
          : 0
        cursorVisible: activeFocus && overlayWindow.showPasswordCursor && text.length > 0
        cursorDelegate: Rectangle {
          width: 2
          color: Commons.Color.lock.text
          visible: passwordInput.cursorVisible
        }

        onTextChanged: {
          if (!overlayWindow.syncingPasswordText) {
            overlayWindow.passwordTextEdited(text)
            overlayWindow.activityDetected(overlayWindow.screenName)
          }
          if (text.length > 0 && overlayWindow.hasAuthError) {
            overlayWindow.clearErrorRequested()
          }
        }

        onAccepted: {
          var submitted = overlayWindow.enteredPassword
          overlayWindow.passwordTextEdited("")
          if (submitted.length > 0) overlayWindow.submitPasswordRequested(submitted)
        }

        Keys.onPressed: function(event) {
          overlayWindow.activityDetected(overlayWindow.screenName)
          if (event.isAutoRepeat && overlayWindow.dropsAutoRepeat(event.key)) {
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Escape) {
            overlayWindow.hidePromptRequested()
            event.accepted = true
            return
          }
          if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_U) {
            overlayWindow.passwordTextEdited("")
            event.accepted = true
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        anchors.fill: passwordInput
        text: overlayWindow.authenticating
          ? overlayWindow.checkingLabel
          : (overlayWindow.hasAuthError ? overlayWindow.errorLabel : overlayWindow.placeholderLabel)
        visible: passwordInput.text.length === 0
        color: overlayWindow.authenticating
          ? Commons.Color.lock.text
          : (overlayWindow.hasAuthError ? Commons.Color.lock.textError : Commons.Color.lock.placeholder)
        font.family: Style.font.family
        font.pixelSize: overlayWindow.fieldFontSize
        font.italic: !overlayWindow.authenticating && overlayWindow.hasAuthError
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
      }
    }

    Text {
      id: hintText
      textFormat: Text.PlainText
      anchors.top: inputField.bottom
      anchors.topMargin: Style.space(12)
      anchors.horizontalCenter: inputField.horizontalCenter
      text: overlayWindow.hintLabel
      color: Commons.Color.lock.placeholder
      font.family: Style.font.family
      font.pixelSize: Style.font.small
      horizontalAlignment: Text.AlignHCenter
      elide: Text.ElideRight
      width: overlayWindow.fieldWidth
    }
  }
}
