import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "ScreensaverLockModel.js" as Model

BarWidget {
  id: root
  moduleName: "jpberrocal.screensaver-lock"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Exposed for `omarchy agent look plugin --set previewActive=true`.
  property bool previewActive: false

  readonly property var screensaverService: root.bar && root.bar.shell && typeof root.bar.shell.serviceFor === "function"
    ? root.bar.shell.serviceFor("jpberrocal.screensaver-lock")
    : null
  readonly property bool isLocked: previewActive || (screensaverService ? screensaverService.active === true : false)

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function resolveService() {
    if (screensaverService) return screensaverService
    if (root.bar && root.bar.shell && typeof root.bar.shell.serviceFor === "function") {
      return root.bar.shell.serviceFor("jpberrocal.screensaver-lock")
    }
    return null
  }

  function launchScreensaverLock() {
    var svc = resolveService()
    if (svc && typeof svc.activate === "function") {
      svc.activate()
    } else if (root.bar && typeof root.bar.run === "function") {
      root.bar.run("omarchy-shell jpberrocal.screensaver-lock activate")
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // Material Design monitor-lock glyph (md-monitor_lock, U+F0DDB).
    text: "󰷛"
    active: root.isLocked
    tooltipText: Model.sanitizePlainText(
      root.isLocked ? strings.t("widget.tooltipActive") : strings.t("widget.tooltip")
    )
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) {
        root.launchScreensaverLock()
      }
    }
  }
}
