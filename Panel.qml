import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Grab's popup: paste a link, scan its formats with yt-dlp, pick best,
// audio or one of the scanned qualities, optionally trim a section, and
// watch the download from the bar.
Panel {
  id: root
  moduleName: "ahmad.grab"
  ipcTarget: "ahmad.grab"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property color contentForeground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string contentFontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color accentColor: Commons.Color.accent
  readonly property color mutedColor: Qt.darker(root.contentForeground, 1.5)

  // ---- State. Fields own their text; everything derived from yt-dlp lives
  //      here so BarWidget can show progress while the panel is closed.
  property string defaultDir: root.home !== "" ? root.home + "/Downloads" : "/tmp"
  property string scannedUrl: ""
  property bool scanning: false
  property var info: null
  property string mode: "best"
  property int qualityIndex: 0
  property bool downloading: false
  property bool cancelRequested: false
  property real percent: 0
  property real downloadedBytes: 0
  property real totalBytes: 0
  property real speedBytes: 0
  property real etaSeconds: -1
  property string pendingFile: ""
  property string savedPath: ""
  property string noticeKey: ""
  property string errorKey: ""
  property string errorDetail: ""
  property bool toolsChecked: false
  property bool missingYtdlp: false
  property bool missingFfmpeg: false

  // The fields live inside KeyboardPanel's lazy content component, so root
  // code reaches them through these properties rather than their ids.
  readonly property var urlFieldItem: panel.loadedContent ? panel.loadedContent.urlField : null
  readonly property var startFieldItem: panel.loadedContent ? panel.loadedContent.startField : null
  readonly property var endFieldItem: panel.loadedContent ? panel.loadedContent.endField : null
  readonly property var folderFieldItem: panel.loadedContent ? panel.loadedContent.folderField : null
  readonly property var qualityScrollItem: panel.loadedContent ? panel.loadedContent.qualityScroll : null
  readonly property bool typing: root.urlFieldItem !== null && (root.urlFieldItem.activeFocus || root.startFieldItem.activeFocus || root.endFieldItem.activeFocus || root.folderFieldItem.activeFocus)
  readonly property bool hasNotice: root.noticeKey !== "" && root.errorText === ""
  readonly property string statusText: {
    if (root.errorText !== "") return root.errorText
    if (root.savedPath !== "") return strings.t("panel.saved").arg(root.savedPath)
    if (root.hasNotice) return strings.t(root.noticeKey)
    return ""
  }
  readonly property string errorText: {
    if (root.missingYtdlp) return strings.t("panel.error.ytdlp")
    if (root.missingFfmpeg) return strings.t("panel.error.ffmpeg")
    if (root.errorKey === "") return ""
    return root.errorDetail !== "" ? strings.t(root.errorKey).arg(root.errorDetail) : strings.t(root.errorKey)
  }
  readonly property bool wantsSection: root.startFieldItem !== null && (root.startFieldItem.text.trim() !== "" || root.endFieldItem.text.trim() !== "")
  readonly property string downloadLabel: root.wantsSection ? strings.t("panel.downloadSection") : strings.t("panel.download")

  // ---- Panel lifecycle.
  onOpenedChanged: {
    if (!opened) return
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    root.checkTools()
    if (root.folderFieldItem && root.folderFieldItem.text.trim() === "")
      root.folderFieldItem.text = String(root.setting("downloadDir", "") || "")
    Qt.callLater(root.focusUrl)
  }

  // The popup's content is built lazily on first open, so the URL field can
  // appear after the panel opened; focus it (and offer a copied link) then.
  onUrlFieldItemChanged: {
    if (!root.opened || !root.urlFieldItem) return
    Qt.callLater(root.focusUrl)
  }

  function focusUrl() {
    if (!root.opened || !root.urlFieldItem) return
    root.prefillClipboard()
    root.urlFieldItem.forceActiveFocus()
    root.urlFieldItem.selectAll()
  }

  function prefillClipboard() {
    if (!root.urlFieldItem || root.urlFieldItem.text.trim() !== "") return
    if (clipboardProc.running) clipboardProc.running = false
    clipboardProc.running = true
  }

  Process {
    id: clipboardProc
    command: ["timeout", "1", "wl-paste", "--no-newline"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var clip = String(text || "").trim()
        if (root.urlFieldItem && root.urlFieldItem.text.trim() === "" && Model.looksLikeUrl(clip)) {
          root.urlFieldItem.text = clip
          root.urlFieldItem.selectAll()
        }
      }
    }
  }

  // ---- Tool checks. Fixed shell strings, no user input goes through sh.
  function checkTools() {
    if (root.toolsChecked && !root.missingYtdlp && !root.missingFfmpeg) return
    root.toolsChecked = true
    ytdlpCheck.running = true
    ffmpegCheck.running = true
    dirProc.running = true
  }

  Process {
    id: ytdlpCheck
    command: ["sh", "-c", "command -v yt-dlp >/dev/null 2>&1"]
    onExited: function(exitCode) { root.missingYtdlp = exitCode !== 0 }
  }

  Process {
    id: ffmpegCheck
    command: ["sh", "-c", "command -v ffmpeg >/dev/null 2>&1"]
    onExited: function(exitCode) { root.missingFfmpeg = exitCode !== 0 }
  }

  Process {
    id: dirProc
    command: ["xdg-user-dir", "DOWNLOAD"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var path = String(text || "").trim()
        if (path.length > 1 && path.charAt(0) === "/" && !/[\u0000-\u001f\u007f]/.test(path))
          root.defaultDir = path
      }
    }
  }

  // ---- Scanning.
  property bool scanExited: false
  property int scanExitCode: 0
  property bool scanOutClosed: false
  property bool scanErrClosed: false
  property string scanOutText: ""
  property string scanErrText: ""

  function scan() {
    if (root.scanning || root.downloading || !root.urlFieldItem) return
    var built = Model.buildScanArgs(root.urlFieldItem.text)
    if (!built.ok) {
      root.setError("panel.error." + built.code, "")
      return
    }
    root.errorKey = ""
    root.errorDetail = ""
    root.savedPath = ""
    root.noticeKey = ""
    root.scannedUrl = String(root.urlFieldItem.text).trim()
    root.info = null
    root.scanExited = false
    root.scanOutClosed = false
    root.scanErrClosed = false
    root.scanOutText = ""
    root.scanErrText = ""
    root.scanning = true
    scanProc.command = built.args
    scanProc.running = true
  }

  function maybeFinishScan() {
    if (!root.scanning || !root.scanExited || !root.scanOutClosed || !root.scanErrClosed) return
    root.scanning = false
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
    if (!root.urlFieldItem || String(root.urlFieldItem.text).trim() !== root.scannedUrl) return
    if (root.scanExitCode !== 0) {
      var detail = Model.cleanError(root.scanErrText)
      if (detail !== "") root.setError("panel.error.scanFailed", detail)
      else root.setError("panel.error.badJson", "")
      return
    }
    var parsed = Model.parseInfo(root.scanOutText)
    if (!parsed.ok) {
      root.setError("panel.error." + parsed.code, "")
      return
    }
    root.info = parsed
    root.mode = "best"
    root.qualityIndex = 0
  }

  Process {
    id: scanProc
    command: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.scanOutText = String(text || "")
        root.scanOutClosed = true
        root.maybeFinishScan()
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.scanErrText = String(text || "")
        root.scanErrClosed = true
        root.maybeFinishScan()
      }
    }
    onExited: function(exitCode) {
      root.scanExitCode = exitCode
      root.scanExited = true
      root.maybeFinishScan()
    }
  }

  // ---- Downloading.
  property bool downloadExited: false
  property int downloadExitCode: 0
  property bool downloadErrClosed: false
  property string downloadErrText: ""

  function effectiveDir() {
    var typed = root.folderFieldItem ? root.folderFieldItem.text.trim() : ""
    if (typed !== "") return typed
    var stored = Model.normalizeDir(root.setting("downloadDir", ""), root.home)
    return stored !== "" ? stored : root.defaultDir
  }

  function persistFolder() {
    // An empty field means "use the default"; leave the setting unset so a
    // changed default folder keeps working.
    if (!root.folderFieldItem || root.folderFieldItem.text.trim() === "") return
    var dir = Model.normalizeDir(root.effectiveDir(), root.home)
    if (dir === "") return
    if (String(root.setting("downloadDir", "")) === dir) return
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry.downloadDir = dir
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function download() {
    if (root.scanning || root.downloading) return
    if (!root.info) {
      root.scan()
      return
    }
    var choice = null
    if (root.mode === "quality") {
      var choices = root.info.choices || []
      choice = choices[root.qualityIndex] || null
    }
    var built = Model.buildDownloadArgs({
      url: root.urlFieldItem ? root.urlFieldItem.text : "",
      dir: root.effectiveDir(),
      home: root.home,
      mode: root.mode,
      formatId: choice ? choice.formatId : "",
      needsAudio: choice ? choice.needsAudio : false,
      start: root.startFieldItem ? root.startFieldItem.text : "",
      end: root.endFieldItem ? root.endFieldItem.text : "",
      duration: root.info.duration
    })
    if (!built.ok) {
      root.setError("panel.error." + built.code, "")
      return
    }
    root.errorKey = ""
    root.errorDetail = ""
    root.savedPath = ""
    root.noticeKey = ""
    root.cancelRequested = false
    root.percent = 0
    root.downloadedBytes = 0
    root.totalBytes = 0
    root.speedBytes = 0
    root.etaSeconds = -1
    root.pendingFile = ""
    root.downloadExited = false
    root.downloadErrClosed = false
    root.downloadErrText = ""
    root.downloading = true
    root.persistFolder()
    // The form (and whichever field had focus) hides during a download;
    // hand the keyboard to the panel catcher so C cancels and Esc closes.
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
    downloadProc.command = built.args
    downloadProc.running = true
  }

  function cancelDownload() {
    if (!root.downloading || root.cancelRequested) return
    root.cancelRequested = true
    downloadProc.signal(15)
  }

  function handleLine(line) {
    var progress = Model.parseProgress(line)
    if (progress) {
      root.percent = progress.percent
      root.downloadedBytes = progress.downloaded !== null ? progress.downloaded : 0
      root.totalBytes = progress.total !== null ? progress.total : 0
      root.speedBytes = progress.speed !== null ? progress.speed : 0
      root.etaSeconds = progress.eta !== null ? progress.eta : -1
      return
    }
    var file = Model.parseFile(line)
    if (file !== "") root.pendingFile = file
  }

  function maybeFinishDownload() {
    if (!root.downloading || !root.downloadExited || !root.downloadErrClosed) return
    root.downloading = false
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
    if (root.cancelRequested) {
      root.cancelRequested = false
      root.noticeKey = "panel.cancelled"
      return
    }
    if (root.downloadExitCode === 0) {
      if (root.pendingFile !== "") root.savedPath = root.pendingFile
      else root.noticeKey = "panel.done"
      return
    }
    var detail = Model.cleanError(root.downloadErrText)
    if (detail !== "") root.setError("panel.error.downloadFailed", detail)
    else root.setError("panel.error.downloadFailedPlain", "")
  }

  Process {
    id: downloadProc
    command: []
    stdout: SplitParser {
      onRead: function(line) { root.handleLine(line) }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.downloadErrText = String(text || "")
        root.downloadErrClosed = true
        root.maybeFinishDownload()
      }
    }
    onExited: function(exitCode) {
      root.downloadExitCode = exitCode
      root.downloadExited = true
      root.maybeFinishDownload()
    }
  }

  function setError(key, detail) {
    root.errorKey = key
    root.errorDetail = detail
  }

  // ---- Field and keyboard actions.
  function currentField() {
    var fields = [root.urlFieldItem, root.startFieldItem, root.endFieldItem, root.folderFieldItem]
    for (var i = 0; i < fields.length; i++)
      if (fields[i] && fields[i].activeFocus) return fields[i]
    return null
  }

  function cycleField(direction, from) {
    var fields = [root.urlFieldItem, root.startFieldItem, root.endFieldItem, root.folderFieldItem]
    if (!fields[0]) return
    var index = from ? fields.indexOf(from) : -1
    if (from && index < 0) index = -1
    var next = fields[(index + direction + fields.length * 2) % fields.length]
    if (!next) return
    next.forceActiveFocus()
    next.selectAll()
  }

  function handleFieldKey(event, kind) {
    if (event.key === Qt.Key_Escape) {
      root.close()
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      var back = event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier)
      root.cycleField(back ? -1 : 1, root.currentField())
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      event.accepted = true
      if (kind === "url") root.scan()
      else if (root.info) root.download()
      else root.scan()
    }
  }

  function setMode(next) {
    if (root.downloading || root.scanning || !root.info) return
    if (next === "quality" && (!root.info.choices || root.info.choices.length === 0)) return
    root.mode = next
    if (next === "quality") Qt.callLater(function() {
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
    })
  }

  function moveCursor(dx, dy) {
    if (root.downloading || root.scanning || !root.info) return
    var modes = ["best", "audio", "quality"]
    if (dx !== 0) {
      var start = modes.indexOf(root.mode)
      if (start < 0) start = 0
      for (var step = 1; step <= modes.length; step++) {
        var candidate = modes[(start + dx * step + modes.length * step) % modes.length]
        if (candidate === "quality" && root.info.choices.length === 0) continue
        root.mode = candidate
        return
      }
    }
    if (dy !== 0 && root.mode === "quality" && root.info.choices.length > 0) {
      root.qualityIndex = Math.max(0, Math.min(root.info.choices.length - 1, root.qualityIndex + dy))
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
    }
  }

  function handleTextKey(text) {
    var key = String(text).toLowerCase()
    if (root.downloading) {
      if (key === "c") root.cancelDownload()
      return
    }
    if (root.scanning) return
    if (key === "b") root.setMode("best")
    else if (key === "a") root.setMode("audio")
    else if (key === "q") root.setMode("quality")
    else if (key === "s") root.scan()
  }

  function formatNumber(value, decimals) {
    return Commons.I18n.formatNumber(value, decimals)
  }

  function sizeText(bytes, approximate) {
    var text = Model.formatSize(bytes, function(n, d) { return Commons.I18n.formatNumber(n, d) })
    if (text === "") return ""
    return approximate ? "~" + text : text
  }

  function qualityDetail(choice) {
    var parts = []
    if (choice.ext !== "") parts.push(choice.ext)
    if (choice.codec !== "") parts.push(choice.codec)
    if (choice.fps > 0) parts.push(Commons.I18n.formatNumber(choice.fps) + " fps")
    var size = root.sizeText(choice.sizeBytes, true)
    if (size !== "") parts.push(size)
    if (choice.needsAudio) parts.push(strings.t("panel.plusAudio"))
    return parts.join(" · ")
  }

  // ---- Panel UI.
  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: root.urlFieldItem ? root.urlFieldItem : panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias urlField: urlField
      property alias startField: startField
      property alias endField: endField
      property alias folderField: folderField
      property alias qualityScroll: qualityScroll
      implicitHeight: mainColumn.implicitHeight
      anchors.fill: parent
      blocked: root.typing
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: function(modifiers) {
        if (root.downloading || root.scanning) return
        if (root.info) root.download()
        else root.scan()
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) {
        root.cycleField(direction, null)
      }
      onTextKey: function(text, modifiers) { root.handleTextKey(text) }

      Flickable {
        id: mainScroll
        anchors.fill: parent
        contentWidth: width
        contentHeight: mainColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: mainColumn
          width: mainScroll.width
          spacing: Style.space(12)

          // ---- URL row.
          Row {
            width: parent.width
            spacing: Style.space(8)

            TextField {
              id: urlField
              width: parent.width - scanButton.width - parent.spacing
              placeholderText: strings.t("panel.urlPlaceholder")
              foreground: root.contentForeground
              font.family: root.contentFontFamily
              enabled: !root.scanning && !root.downloading
              activeFocusOnTab: true
              inputMethodHints: Qt.ImhNoPredictiveText
              onTextChanged: {
                if (text.trim() !== root.scannedUrl) {
                  root.info = null
                  root.errorKey = ""
                  root.errorDetail = ""
                  root.savedPath = ""
                  root.noticeKey = ""
                }
              }
              Keys.onPressed: function(event) { root.handleFieldKey(event, "url") }
            }

            Button {
              id: scanButton
              text: strings.t("panel.scan")
              foreground: root.contentForeground
              accent: root.accentColor
              fontFamily: root.contentFontFamily
              bordered: true
              hasCursor: urlField.activeFocus
              enabled: !root.scanning && !root.downloading && !root.missingYtdlp
              onClicked: root.scan()
            }
          }

          // ---- Status line: errors, the saved path, or a short notice.
          Text {
            width: parent.width
            visible: root.statusText !== ""
            textFormat: Text.PlainText
            text: root.statusText
            color: root.errorText !== "" ? Commons.Color.urgent
                 : root.savedPath !== "" ? root.accentColor : root.mutedColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }

          // ---- Reading formats.
          Row {
            visible: root.scanning
            spacing: Style.space(8)
            Text {
              text: "󰦖"
              textFormat: Text.PlainText
              color: root.mutedColor
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.body
              RotationAnimator on rotation {
                running: root.scanning && !Style.reduceMotion
                from: 0; to: 360
                duration: Style.duration(900)
                loops: Animation.Infinite
              }
            }
            Text {
              textFormat: Text.PlainText
              text: strings.t("panel.scanning")
              color: root.mutedColor
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.bodySmall
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          // ---- Idle empty state.
          Text {
            width: parent.width
            visible: !root.info && !root.scanning && !root.downloading
            textFormat: Text.PlainText
            text: strings.t("panel.emptyHint")
            color: root.mutedColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }

          // ---- Downloading view.
          Column {
            width: parent.width
            visible: root.downloading
            spacing: Style.space(10)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.info ? root.info.title : ""
              color: root.contentForeground
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.subtitle
              elide: Text.ElideRight
            }
            Text {
              textFormat: Text.PlainText
              text: strings.t("panel.downloading")
              color: root.mutedColor
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Rectangle {
              width: parent.width
              height: Style.space(6)
              radius: Math.min(4, Style.cornerRadius)
              color: Util.alpha(root.contentForeground, 0.15)

              Rectangle {
                width: parent.width * Math.max(0, Math.min(100, root.percent)) / 100
                height: parent.height
                radius: parent.radius
                color: root.accentColor
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(12)

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.percent").arg(Commons.I18n.formatNumber(Math.round(root.percent)))
                color: root.accentColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.subtitle
                font.bold: true
              }
              Text {
                textFormat: Text.PlainText
                visible: root.downloadedBytes > 0
                text: {
                  var done = root.sizeText(root.downloadedBytes, false)
                  var all = root.totalBytes > 0 ? root.sizeText(root.totalBytes, false) : ""
                  return all !== "" ? done + " / " + all : done
                }
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                textFormat: Text.PlainText
                visible: root.speedBytes > 0
                text: strings.t("panel.speed").arg(root.sizeText(root.speedBytes, false))
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                textFormat: Text.PlainText
                visible: root.etaSeconds >= 0
                text: strings.t("panel.eta").arg(Model.formatDuration(root.etaSeconds))
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Row {
              anchors.right: parent.right
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.cancelHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                anchors.verticalCenter: parent.verticalCenter
              }
              Button {
                text: strings.t("panel.cancel")
                foreground: root.contentForeground
                accent: root.accentColor
                fontFamily: root.contentFontFamily
                bordered: true
                hasCursor: true
                onClicked: root.cancelDownload()
              }
            }
          }

          // ---- The scan result and download form.
          Column {
            width: parent.width
            visible: root.info !== null && !root.downloading && !root.scanning
            spacing: Style.space(12)

            Column {
              width: parent.width
              spacing: Style.space(3)

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.info ? root.info.title : ""
                color: root.contentForeground
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: text !== ""
                text: {
                  if (!root.info) return ""
                  var parts = []
                  if (root.info.uploader !== "") parts.push(root.info.uploader)
                  if (root.info.duration > 0) parts.push(Model.formatDuration(root.info.duration))
                  return parts.join(" · ")
                }
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }
            }

            // ---- Download type.
            Column {
              width: parent.width
              spacing: Style.space(6)

              Row {
                spacing: Style.space(6)

                Button {
                  text: strings.t("panel.modeBest")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  bordered: true
                  selected: root.mode === "best"
                  hasCursor: root.mode === "best"
                  onClicked: root.setMode("best")
                }
                Button {
                  text: strings.t("panel.modeAudio")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  bordered: true
                  selected: root.mode === "audio"
                  hasCursor: root.mode === "audio"
                  onClicked: root.setMode("audio")
                }
                Button {
                  text: strings.t("panel.modeQuality")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  bordered: true
                  enabled: root.info && root.info.choices.length > 0
                  selected: root.mode === "quality"
                  hasCursor: root.mode === "quality"
                  onClicked: root.setMode("quality")
                }
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.mode === "best" ? strings.t("panel.bestNote")
                     : root.mode === "audio" ? strings.t("panel.audioNote")
                     : strings.t("panel.qualityNote")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
              }
            }

            // ---- Quality list, shown only for Quality mode.
            Column {
              width: parent.width
              visible: root.mode === "quality"
              spacing: Style.space(4)

              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: root.info && root.info.choices.length === 0
                text: strings.t("panel.noChoices")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
              }

              Flickable {
                id: qualityScroll
                width: parent.width
                height: Math.min(qualityColumn.implicitHeight, Style.space(174))
                visible: root.info && root.info.choices.length > 0
                contentWidth: width
                contentHeight: qualityColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentHeight > height

                function revealSelected() {
                  var row = qualityColumn.children[root.qualityIndex]
                  if (!row) return
                  var top = row.y
                  var bottom = row.y + row.height
                  if (top < contentY) contentY = top
                  else if (bottom > contentY + height) contentY = bottom - height
                }

                Column {
                  id: qualityColumn
                  width: qualityScroll.width
                  spacing: Style.space(2)

                  Repeater {
                    model: root.info ? root.info.choices : []

                    Rectangle {
                      id: qualityRow
                      required property var modelData
                      required property int index

                      width: qualityColumn.width
                      height: rowContent.implicitHeight + Style.space(12)
                      radius: Style.cornerRadius
                      color: index === root.qualityIndex
                             ? Style.selectedFillFor(root.contentForeground, root.accentColor)
                             : rowMouse.containsMouse ? Style.hoverFillFor(root.contentForeground, root.accentColor) : "transparent"

                      Row {
                        id: rowContent
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(10)
                        anchors.right: parent.right
                        anchors.rightMargin: Style.space(10)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(8)

                        Text {
                          id: qualityLabel
                          textFormat: Text.PlainText
                          text: qualityRow.modelData.label
                          color: qualityRow.index === root.qualityIndex
                                 ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                                 : root.contentForeground
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.body
                          font.bold: true
                        }
                        Text {
                          width: Math.max(0, rowContent.width - qualityLabel.width - rowContent.spacing)
                          textFormat: Text.PlainText
                          text: root.qualityDetail(qualityRow.modelData)
                          color: qualityRow.index === root.qualityIndex
                                 ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                                 : root.mutedColor
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                          anchors.verticalCenter: parent.verticalCenter
                        }
                      }

                      MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.qualityIndex = qualityRow.index
                      }
                    }
                  }
                }
              }
            }

            // ---- Trim range.
            Column {
              width: parent.width
              spacing: Style.space(5)

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.trim")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
              }
              Row {
                spacing: Style.space(8)

                TextField {
                  id: startField
                  implicitWidth: Style.space(104)
                  placeholderText: strings.t("panel.start")
                  foreground: root.contentForeground
                  font.family: root.contentFontFamily
                  activeFocusOnTab: true
                  inputMethodHints: Qt.ImhNoPredictiveText
                  Keys.onPressed: function(event) { root.handleFieldKey(event, "trim") }
                }
                Text {
                  text: "–"
                  textFormat: Text.PlainText
                  color: root.mutedColor
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }
                TextField {
                  id: endField
                  implicitWidth: Style.space(104)
                  placeholderText: strings.t("panel.end")
                  foreground: root.contentForeground
                  font.family: root.contentFontFamily
                  activeFocusOnTab: true
                  inputMethodHints: Qt.ImhNoPredictiveText
                  Keys.onPressed: function(event) { root.handleFieldKey(event, "trim") }
                }
                Text {
                  visible: root.info !== null && root.info.duration > 0
                  textFormat: Text.PlainText
                  text: root.info ? "/ " + Model.formatDuration(root.info.duration) : ""
                  color: root.mutedColor
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.bodySmall
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: strings.t("panel.trimHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }
            }

            // ---- Output folder.
            Column {
              width: parent.width
              spacing: Style.space(5)

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.saveTo")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
              }
              TextField {
                id: folderField
                width: parent.width
                placeholderText: root.defaultDir
                foreground: root.contentForeground
                font.family: root.contentFontFamily
                activeFocusOnTab: true
                inputMethodHints: Qt.ImhNoPredictiveText
                Keys.onPressed: function(event) { root.handleFieldKey(event, "folder") }
              }
            }

            // ---- Primary action and key hints.
            Row {
              width: parent.width
              spacing: Style.space(8)

              Text {
                width: Math.max(0, parent.width - downloadButton.width - parent.spacing)
                textFormat: Text.PlainText
                text: strings.t("panel.keysHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
                anchors.verticalCenter: parent.verticalCenter
              }
              Button {
                id: downloadButton
                text: root.downloadLabel
                foreground: root.contentForeground
                accent: root.accentColor
                fontFamily: root.contentFontFamily
                bordered: true
                selected: true
                hasCursor: true
                enabled: !root.scanning && !root.downloading && !root.missingYtdlp && !root.missingFfmpeg
                onClicked: root.download()
              }
            }
          }
        }
      }
    }
  }
}
