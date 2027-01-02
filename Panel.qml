import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Grab's popup: paste a link, scan its formats with yt-dlp, pick best,
// audio or one of the scanned qualities, optionally trim a section, and
// queue a download. Several downloads can run at once (with the rest
// waiting in a queue) while the panel keeps working.
Panel {
  id: root
  moduleName: "ahmad.grab"
  ipcTarget: "ahmad.grab"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  // How many yt-dlp downloads run side by side; further jobs wait their turn.
  readonly property int maxActiveDownloads: 2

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
  property string qualityFilter: ""
  readonly property var filteredChoices: {
    var choices = root.info && root.info.choices ? root.info.choices : []
    return Model.filterChoices(choices, root.qualityFilter)
  }
  property bool subtitles: false
  property bool sponsorblock: false
  property bool extrasOpen: false
  property real trimStart: 0
  property real trimEnd: 0
  property var folderSuggestions: []
  property int folderSuggestionIndex: 0
  property var folderQuery: null
  property int folderToken: 0
  property int activeFolderToken: 0
  property bool folderListPending: false
  property bool suppressFolderQuery: false
  property var jobs: []
  property int nextJobId: 1
  property int jobsRevision: 0
  property bool cancellingAll: false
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
  readonly property var trimRangeItem: panel.loadedContent ? panel.loadedContent.trimRange : null
  readonly property var folderFieldItem: panel.loadedContent ? panel.loadedContent.folderField : null
  readonly property var qualityScrollItem: panel.loadedContent ? panel.loadedContent.qualityScroll : null
  readonly property var qualityFilterItem: panel.loadedContent ? panel.loadedContent.qualityFilterField : null
  readonly property bool typing: root.urlFieldItem !== null && (
      root.urlFieldItem.activeFocus
      || root.startFieldItem.activeFocus
      || root.endFieldItem.activeFocus
      || root.trimRangeItem.activeFocus
      || root.folderFieldItem.activeFocus
      || root.qualityFilterItem.activeFocus)
  readonly property bool hasNotice: root.noticeKey !== "" && root.errorText === ""

  readonly property int runningCount: {
    void root.jobsRevision
    var n = 0
    for (var i = 0; i < root.jobs.length; i++)
      if (root.jobs[i].status === "running") n++
    return n
  }
  readonly property int queuedCount: {
    void root.jobsRevision
    var n = 0
    for (var i = 0; i < root.jobs.length; i++)
      if (root.jobs[i].status === "queued") n++
    return n
  }
  readonly property int activeCount: root.runningCount + root.queuedCount
  readonly property bool downloading: root.activeCount > 0
  // Average of the jobs currently transferring, shown on the bar.
  readonly property real percent: {
    void root.jobsRevision
    var sum = 0
    var n = 0
    for (var i = 0; i < root.jobs.length; i++) {
      var job = root.jobs[i]
      if (job.status !== "running") continue
      sum += Math.max(0, Math.min(100, job.percent))
      n++
    }
    return n > 0 ? sum / n : 0
  }
  readonly property bool hasFinishedJobs: {
    void root.jobsRevision
    for (var i = 0; i < root.jobs.length; i++) {
      var status = root.jobs[i].status
      if (status === "done" || status === "cancelled" || status === "error") return true
    }
    return false
  }

  readonly property bool hasDuration: root.info !== null && root.info.duration >= 1
  readonly property bool hasThumbnail: root.info !== null && root.info.thumbnail !== ""
  readonly property bool trimWhole: !root.hasDuration
      || (root.trimStart <= 0 && root.trimEnd >= Math.floor(root.info.duration))
  readonly property bool wantsSection: root.hasDuration
      ? !root.trimWhole
      : root.startFieldItem !== null && (root.startFieldItem.text.trim() !== "" || root.endFieldItem.text.trim() !== "")
  readonly property string downloadLabel: root.wantsSection ? strings.t("panel.downloadSection") : strings.t("panel.download")

  readonly property string statusText: {
    if (root.errorText !== "") return root.errorText
    if (root.hasNotice) return strings.t(root.noticeKey)
    return ""
  }
  readonly property string errorText: {
    if (root.missingYtdlp) return strings.t("panel.error.ytdlp")
    if (root.missingFfmpeg) return strings.t("panel.error.ffmpeg")
    if (root.errorKey === "") return ""
    return root.errorDetail !== "" ? strings.t(root.errorKey).arg(root.errorDetail) : strings.t(root.errorKey)
  }

  onSettingsChanged: root.fillFolderField()

  // ---- Panel lifecycle.
  onOpenedChanged: {
    if (!opened) {
      root.clearFolderSuggestions()
      return
    }
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    root.checkTools()
    root.fillFolderField()
    Qt.callLater(root.focusUrl)
  }

  // The popup's content is built lazily on first open, so the URL field can
  // appear after the panel opened; focus it (and offer a copied link) then.
  onUrlFieldItemChanged: {
    if (!root.opened || !root.urlFieldItem) return
    root.fillFolderField()
    Qt.callLater(root.focusUrl)
  }

  function fillFolderField() {
    if (!root.folderFieldItem || root.folderFieldItem.text.trim() !== "") return
    var stored = String(root.setting("downloadDir", "") || "")
    if (stored !== "") root.folderFieldItem.text = stored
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

  // ---- Folder autocomplete. Typing / or ~/ lists matching subfolders via
  //      `ls -1p -- <dir>` (argument array, never a shell).
  Timer {
    id: folderDebounce
    interval: 140
    repeat: false
    onTriggered: root.requestFolderSuggestions()
  }

  function clearFolderSuggestions() {
    root.folderSuggestions = []
    root.folderSuggestionIndex = 0
    root.folderQuery = null
    root.folderToken += 1
    root.activeFolderToken = 0
    root.folderListPending = false
    folderDebounce.stop()
    if (folderListProc.running) folderListProc.running = false
  }

  function requestFolderSuggestions() {
    if (!root.folderFieldItem) return
    var query = Model.parseFolderQuery(root.folderFieldItem.text, root.home)
    root.folderToken += 1
    root.folderQuery = query
    if (!query.ok) {
      root.folderSuggestions = []
      root.folderSuggestionIndex = 0
      return
    }
    if (folderListProc.running) {
      root.folderListPending = true
      return
    }
    var args = Model.buildFolderListArgs(query.dir)
    if (!args) {
      root.folderSuggestions = []
      root.folderSuggestionIndex = 0
      return
    }
    root.folderListPending = false
    root.activeFolderToken = root.folderToken
    folderListProc.command = args
    folderListProc.running = true
  }

  function moveFolderSuggestion(delta) {
    var count = root.folderSuggestions.length
    if (count === 0) return
    root.folderSuggestionIndex = (root.folderSuggestionIndex + delta + count) % count
  }

  function acceptFolderSuggestion(index) {
    var item = root.folderSuggestions[index]
    if (!item || !root.folderFieldItem) return
    root.suppressFolderQuery = true
    root.folderFieldItem.text = item.completion
    root.suppressFolderQuery = false
    root.folderFieldItem.cursorPosition = item.completion.length
    root.clearFolderSuggestions()
    root.folderFieldItem.forceActiveFocus()
  }

  Process {
    id: folderListProc
    command: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.activeFolderToken === 0 || root.activeFolderToken !== root.folderToken) return
        root.folderSuggestions = Model.folderSuggestions(String(text || ""), root.folderQuery, 6)
        root.folderSuggestionIndex = 0
      }
    }
    onExited: function(exitCode) {
      if (root.folderListPending) {
        root.folderListPending = false
        root.requestFolderSuggestions()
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

  function clearQualityFilter() {
    root.qualityFilter = ""
    if (root.qualityFilterItem && root.qualityFilterItem.text !== "")
      root.qualityFilterItem.text = ""
  }

  function scan() {
    if (root.scanning || !root.urlFieldItem) return
    var built = Model.buildScanArgs(root.urlFieldItem.text)
    if (!built.ok) {
      root.setError("panel.error." + built.code, "")
      return
    }
    root.clearFolderSuggestions()
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    root.scannedUrl = String(root.urlFieldItem.text).trim()
    root.info = null
    root.qualityFilter = ""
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
    // The wrapper stops stdout at MAX_INFO_CHARS + 1 bytes, so an oversized
    // reply is cut off before it reaches the parser (and may have ended the
    // process early with a broken pipe).
    if (root.scanOutText.length > Model.MAX_INFO_CHARS) {
      root.setError("panel.error.tooLarge", "")
      return
    }
    if (Model.isTimeoutExit(root.scanExitCode)) {
      root.setError("panel.error.timeout", "")
      return
    }
    if (root.scanExitCode !== 0) {
      var detail = Model.cleanError(root.scanErrText)
      var friendly = root.friendlyErrorKey(Model.classifyYtdlpError(detail))
      if (friendly !== "") root.setError(friendly, "")
      else if (detail !== "") root.setError("panel.error.scanFailed", detail)
      else root.setError("panel.error.badJson", "")
      return
    }
    var parsed = Model.parseInfo(root.scanOutText)
    if (!parsed.ok) {
      root.setError("panel.error." + parsed.code, "")
      return
    }
    root.fillFolderField()
    root.info = parsed
    root.mode = "best"
    root.qualityIndex = 0
    root.trimStart = 0
    root.trimEnd = parsed.duration >= 1 ? Math.floor(parsed.duration) : 0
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

  // ---- Download queue. Each job is a DownloadJob object owning one
  //      yt-dlp Process; Panel starts queued jobs up to maxActiveDownloads.
  Component {
    id: jobComponent
    DownloadJob {}
  }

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

  function queueDownload() {
    if (root.scanning) return
    if (!root.info) {
      root.scan()
      return
    }
    var choice = null
    if (root.mode === "quality") {
      var choices = root.filteredChoices
      choice = choices[root.qualityIndex] || null
    }
    var startText = ""
    var endText = ""
    if (root.hasDuration) {
      if (!root.trimWhole) {
        startText = String(Math.round(root.trimStart))
        endText = String(Math.round(root.trimEnd))
      }
    } else {
      startText = root.startFieldItem ? root.startFieldItem.text : ""
      endText = root.endFieldItem ? root.endFieldItem.text : ""
    }
    var url = root.urlFieldItem ? root.urlFieldItem.text.trim() : ""
    var built = Model.buildDownloadArgs({
      url: url,
      dir: root.effectiveDir(),
      home: root.home,
      mode: root.mode,
      formatId: choice ? choice.formatId : "",
      needsAudio: choice ? choice.needsAudio : false,
      start: startText,
      end: endText,
      duration: root.info.duration,
      subtitles: root.subtitles,
      sponsorblock: root.sponsorblock
    })
    if (!built.ok) {
      root.setError("panel.error." + built.code, "")
      return
    }
    root.persistFolder()

    var title = root.info.title !== "" ? root.info.title : url
    var modeLabel = root.mode === "best" ? strings.t("panel.modeBest")
                 : root.mode === "audio" ? strings.t("panel.modeAudio")
                 : (choice ? choice.label : strings.t("panel.modeQuality"))
    var labelParts = [modeLabel]
    if (built.section !== "") labelParts.push(strings.t("panel.trimmed"))
    if (root.subtitles && root.mode !== "audio") labelParts.push(strings.t("panel.subtitled"))
    if (root.sponsorblock) labelParts.push(strings.t("panel.sponsorsSkipped"))
    var job = jobComponent.createObject(root, {
      jobId: root.nextJobId,
      url: url,
      title: title,
      mode: root.mode,
      formatLabel: labelParts.join(" · "),
      trimmed: built.section !== "",
      dir: built.dir,
      args: built.args,
      status: "queued"
    })
    if (!job) return
    root.nextJobId += 1
    root.jobs = root.jobs.concat([job])
    job.changed.connect(function() { root.jobsRevision += 1 })
    job.finished.connect(function() { root.onJobFinished(job) })
    root.jobsRevision += 1
    root.clearFolderSuggestions()

    // Clear the scanned form so the next link can be pasted right away.
    if (root.urlFieldItem) root.urlFieldItem.text = ""
    root.scannedUrl = ""
    root.info = null
    root.mode = "best"
    root.qualityIndex = 0
    root.clearQualityFilter()
    root.trimStart = 0
    root.trimEnd = 0
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = "panel.queued"
    root.pumpQueue()
    Qt.callLater(function() {
      if (root.opened && root.urlFieldItem) {
        root.urlFieldItem.forceActiveFocus()
        root.urlFieldItem.selectAll()
      }
    })
  }

  function pumpQueue() {
    if (!root.jobs || !root.jobs.length) return
    var running = 0
    for (var i = 0; i < root.jobs.length; i++)
      if (root.jobs[i].status === "running") running++
    var snapshot = root.jobs.slice()
    for (var j = 0; j < snapshot.length && running < root.maxActiveDownloads; j++) {
      if (snapshot[j].status !== "queued") continue
      snapshot[j].start()
      running++
    }
    root.jobsRevision += 1
  }

  function onJobFinished(job) {
    root.jobsRevision += 1
    if (!root.cancellingAll) root.pumpQueue()
  }

  function cancelAll() {
    if (root.activeCount === 0) return
    root.cancellingAll = true
    var snapshot = root.jobs.slice()
    for (var i = 0; i < snapshot.length; i++) {
      var status = snapshot[i].status
      if (status === "queued" || status === "running") snapshot[i].cancel()
    }
    root.cancellingAll = false
    root.jobsRevision += 1
    root.pumpQueue()
    root.noticeKey = "panel.cancelledAll"
  }

  function clearFinished() {
    var kept = []
    for (var i = 0; i < root.jobs.length; i++) {
      var status = root.jobs[i].status
      if (status === "running" || status === "queued") kept.push(root.jobs[i])
    }
    root.jobs = kept
    root.jobsRevision += 1
    root.noticeKey = ""
    if (root.opened && root.urlFieldItem && !root.typing) root.urlFieldItem.forceActiveFocus()
  }

  function friendlyErrorKey(kind) {
    if (kind === "unsupported") return "panel.error.unsupportedSite"
    if (kind === "signIn") return "panel.error.signIn"
    if (kind === "private") return "panel.error.private"
    if (kind === "geo") return "panel.error.geo"
    if (kind === "rateLimit") return "panel.error.rateLimit"
    if (kind === "formatUnavailable") return "panel.error.formatUnavailable"
    if (kind === "tooBig") return "panel.error.tooBig"
    if (kind === "tooLong") return "panel.error.tooLong"
    if (kind === "tooLarge") return "panel.error.tooLarge"
    if (kind === "timeout") return "panel.error.timeout"
    if (kind === "downloadTimeout") return "panel.error.downloadTimeout"
    if (kind === "unavailable") return "panel.error.unavailable"
    if (kind === "network") return "panel.error.network"
    return ""
  }

  function jobErrorText(job) {
    var detail = job ? job.errorDetail : ""
    var kind = job && job.errorCode ? job.errorCode : Model.classifyYtdlpError(detail)
    var key = root.friendlyErrorKey(kind)
    if (key !== "") return strings.t(key)
    if (detail !== "") return strings.t("panel.error.downloadFailed").arg(detail)
    return strings.t("panel.error.downloadFailedPlain")
  }

  function jobStateText(job) {
    if (!job) return ""
    if (job.status === "queued") return strings.t("panel.jobQueued")
    if (job.status === "done") {
      return job.savedPath !== "" ? strings.t("panel.saved").arg(job.savedPath) : strings.t("panel.done")
    }
    if (job.status === "cancelled") return strings.t("panel.cancelled")
    if (job.status === "error") return root.jobErrorText(job)
    return ""
  }

  function retryJob(job) {
    if (!job || (job.status !== "error" && job.status !== "cancelled")) return
    job.resetForRetry()
    root.jobsRevision += 1
    root.noticeKey = ""
    root.pumpQueue()
  }

  function openPath(path) {
    var url = Model.pathToFileUrl(path)
    if (url === "" || !Qt.openUrlExternally(url)) {
      root.setError("panel.error.openFailed", "")
      return
    }
    root.errorKey = ""
    root.errorDetail = ""
  }

  function openJobFile(job) {
    if (job && job.savedPath !== "") root.openPath(job.savedPath)
  }

  function openJobFolder(job) {
    if (job && job.dir !== "") root.openPath(job.dir)
  }

  function jobSizeText(job) {
    if (!job) return ""
    var done = root.sizeText(job.downloadedBytes, false)
    var all = job.totalBytes > 0 ? root.sizeText(job.totalBytes, false) : ""
    return all !== "" ? done + " / " + all : done
  }

  function setError(key, detail) {
    root.errorKey = key
    root.errorDetail = detail
  }

  // ---- Field and keyboard actions.
  function fieldList() {
    var fields = []
    if (root.urlFieldItem) fields.push(root.urlFieldItem)
    if (root.info !== null) {
      if (root.mode === "quality" && root.qualityFilterItem) fields.push(root.qualityFilterItem)
      if (root.hasDuration) {
        if (root.trimRangeItem) fields.push(root.trimRangeItem)
      } else {
        if (root.startFieldItem) fields.push(root.startFieldItem)
        if (root.endFieldItem) fields.push(root.endFieldItem)
      }
      if (root.folderFieldItem) fields.push(root.folderFieldItem)
    }
    return fields
  }

  function currentField() {
    var fields = root.fieldList()
    for (var i = 0; i < fields.length; i++)
      if (fields[i] && fields[i].activeFocus) return fields[i]
    return null
  }

  function cycleField(direction, from) {
    var fields = root.fieldList()
    if (!fields.length) return
    var index = from ? fields.indexOf(from) : -1
    if (from && index < 0) index = -1
    var next = fields[(index + direction + fields.length * 2) % fields.length]
    if (!next) return
    next.forceActiveFocus()
    if (typeof next.selectAll === "function") next.selectAll()
  }

  function handleFieldKey(event, kind) {
    if (kind === "folder" && root.folderSuggestions.length > 0) {
      if (event.key === Qt.Key_Down) {
        root.moveFolderSuggestion(1)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Up) {
        root.moveFolderSuggestion(-1)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Escape) {
        root.clearFolderSuggestions()
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          || (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier))) {
        root.acceptFolderSuggestion(root.folderSuggestionIndex)
        event.accepted = true
        return
      }
    }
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
      else if (root.info) root.queueDownload()
      else root.scan()
    }
  }

  function toggleSubtitles() {
    if (root.scanning || !root.info || root.mode === "audio") return
    root.extrasOpen = true
    root.subtitles = !root.subtitles
  }

  function toggleSponsorblock() {
    if (root.scanning || !root.info) return
    root.extrasOpen = true
    root.sponsorblock = !root.sponsorblock
  }

  function setMode(next) {
    if (root.scanning || !root.info) return
    if (next === "quality" && (!root.info.choices || root.info.choices.length === 0)) return
    root.mode = next
    if (next === "quality") Qt.callLater(function() {
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
    })
  }

  function moveCursor(dx, dy) {
    if (root.scanning || !root.info) return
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
    if (dy !== 0 && root.mode === "quality" && root.filteredChoices.length > 0) {
      root.qualityIndex = Math.max(0, Math.min(root.filteredChoices.length - 1, root.qualityIndex + dy))
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
    }
  }

  function handleTextKey(text) {
    var key = String(text).toLowerCase()
    if (key === "c") {
      root.cancelAll()
      return
    }
    if (root.scanning) return
    if (key === "b") root.setMode("best")
    else if (key === "a") root.setMode("audio")
    else if (key === "q") root.setMode("quality")
    else if (key === "t") root.toggleSubtitles()
    else if (key === "p") root.toggleSponsorblock()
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
      property alias trimRange: trimRange
      property alias folderField: folderField
      property alias qualityScroll: qualityScroll
      property alias qualityFilterField: qualityFilterField
      implicitHeight: mainColumn.implicitHeight
      anchors.fill: parent
      blocked: root.typing
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: function(modifiers) {
        if (root.scanning) return
        if (root.info) root.queueDownload()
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
              enabled: !root.scanning
              activeFocusOnTab: true
              inputMethodHints: Qt.ImhNoPredictiveText
              onTextChanged: {
                if (text.trim() !== root.scannedUrl) {
                  root.info = null
                  root.errorKey = ""
                  root.errorDetail = ""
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
              enabled: !root.scanning && !root.missingYtdlp
              onClicked: root.scan()
            }
          }

          // ---- Status line: errors or a short notice.
          Text {
            width: parent.width
            visible: root.statusText !== ""
            textFormat: Text.PlainText
            text: root.statusText
            color: root.errorText !== "" ? Commons.Color.urgent : root.mutedColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }

          // ---- Supported-sites disclosure.
          Row {
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: Math.max(0, parent.width - sitesButton.width - parent.spacing)
              textFormat: Text.PlainText
              text: strings.t("panel.sitesNotice")
              color: root.mutedColor
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
              anchors.verticalCenter: parent.verticalCenter
            }
            Button {
              id: sitesButton
              text: strings.t("panel.sitesLink")
              foreground: root.contentForeground
              accent: root.accentColor
              fontFamily: root.contentFontFamily
              fontSize: Style.font.bodySmall
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(2)
              bordered: true
              onClicked: Qt.openUrlExternally("https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md")
            }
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

          // ---- Download queue.
          Column {
            width: parent.width
            visible: root.jobs.length > 0
            spacing: Style.space(6)

            Item {
              width: parent.width
              height: Math.max(jobsTitle.implicitHeight, jobsButtons.implicitHeight)

              Text {
                id: jobsTitle
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("panel.jobs").arg(root.jobs.length)
                color: root.contentForeground
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              Row {
                id: jobsButtons
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                Button {
                  visible: root.activeCount > 0
                  text: strings.t("panel.cancelAll")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  onClicked: root.cancelAll()
                }
                Button {
                  visible: root.hasFinishedJobs
                  text: strings.t("panel.clearFinished")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  onClicked: root.clearFinished()
                }
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: root.jobs

                Rectangle {
                  id: jobRow
                  required property var modelData
                  readonly property var job: modelData

                  width: mainColumn.width
                  height: jobBody.implicitHeight + Style.space(12)
                  radius: Style.cornerRadius
                  color: Util.alpha(root.contentForeground, 0.05)

                  Column {
                    id: jobBody
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: Style.space(10)
                    anchors.rightMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(4)

                    Row {
                      width: parent.width
                      spacing: Style.space(8)

                      Text {
                        width: parent.width - (jobCancel.visible ? jobCancel.width + parent.spacing : 0)
                        textFormat: Text.PlainText
                        text: jobRow.job.title !== "" ? jobRow.job.title : jobRow.job.url
                        color: root.contentForeground
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.body
                        font.bold: true
                        elide: Text.ElideRight
                        anchors.verticalCenter: parent.verticalCenter
                      }
                      Button {
                        id: jobCancel
                        visible: jobRow.job.status === "running" || jobRow.job.status === "queued"
                        text: strings.t("panel.cancel")
                        foreground: root.contentForeground
                        accent: root.accentColor
                        fontFamily: root.contentFontFamily
                        fontSize: Style.font.bodySmall
                        horizontalPadding: Style.space(8)
                        verticalPadding: Style.space(2)
                        bordered: true
                        onClicked: jobRow.job.cancel()
                      }
                    }

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      text: jobRow.job.formatLabel
                      color: root.mutedColor
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }

                    Rectangle {
                      visible: jobRow.job.status === "running" || jobRow.job.status === "queued"
                      width: parent.width
                      height: Style.space(4)
                      radius: Math.min(3, Style.cornerRadius)
                      color: Util.alpha(root.contentForeground, 0.15)

                      Rectangle {
                        width: parent.width * (jobRow.job.status === "running"
                               ? Math.max(0, Math.min(100, jobRow.job.percent)) / 100 : 0)
                        height: parent.height
                        radius: parent.radius
                        color: root.accentColor
                      }
                    }

                    Row {
                      visible: jobRow.job.status === "running"
                      spacing: Style.space(10)

                      Text {
                        textFormat: Text.PlainText
                        text: strings.t("panel.percent").arg(Commons.I18n.formatNumber(Math.round(jobRow.job.percent)))
                        color: root.accentColor
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.bodySmall
                        font.bold: true
                      }
                      Text {
                        textFormat: Text.PlainText
                        visible: jobRow.job.downloadedBytes > 0
                        text: root.jobSizeText(jobRow.job)
                        color: root.mutedColor
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.bodySmall
                      }
                      Text {
                        textFormat: Text.PlainText
                        visible: jobRow.job.speedBytes > 0
                        text: strings.t("panel.speed").arg(root.sizeText(jobRow.job.speedBytes, false))
                        color: root.mutedColor
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.bodySmall
                      }
                      Text {
                        textFormat: Text.PlainText
                        visible: jobRow.job.etaSeconds >= 0
                        text: strings.t("panel.eta").arg(Model.formatDuration(jobRow.job.etaSeconds))
                        color: root.mutedColor
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.bodySmall
                      }
                    }

                    Text {
                      width: parent.width
                      visible: jobRow.job.status !== "running" && text !== ""
                      textFormat: Text.PlainText
                      text: {
                        void root.jobsRevision
                        return root.jobStateText(jobRow.job)
                      }
                      color: jobRow.job.status === "error" ? Commons.Color.urgent
                           : jobRow.job.status === "done" ? root.accentColor
                           : root.mutedColor
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.Wrap
                    }

                    Row {
                      visible: jobRow.job.status === "error" || jobRow.job.status === "cancelled"
                               || (jobRow.job.status === "done" && (jobRow.job.savedPath !== "" || jobRow.job.dir !== ""))
                      spacing: Style.space(6)

                      Button {
                        visible: jobRow.job.status === "error" || jobRow.job.status === "cancelled"
                        text: strings.t("panel.retry")
                        foreground: root.contentForeground
                        accent: root.accentColor
                        fontFamily: root.contentFontFamily
                        fontSize: Style.font.caption
                        horizontalPadding: Style.space(8)
                        verticalPadding: Style.space(2)
                        bordered: true
                        onClicked: root.retryJob(jobRow.job)
                      }
                      Button {
                        visible: jobRow.job.status === "done" && jobRow.job.savedPath !== ""
                        text: strings.t("panel.openFile")
                        foreground: root.contentForeground
                        accent: root.accentColor
                        fontFamily: root.contentFontFamily
                        fontSize: Style.font.caption
                        horizontalPadding: Style.space(8)
                        verticalPadding: Style.space(2)
                        bordered: true
                        onClicked: root.openJobFile(jobRow.job)
                      }
                      Button {
                        visible: jobRow.job.status === "done" && jobRow.job.dir !== ""
                        text: strings.t("panel.openFolder")
                        foreground: root.contentForeground
                        accent: root.accentColor
                        fontFamily: root.contentFontFamily
                        fontSize: Style.font.caption
                        horizontalPadding: Style.space(8)
                        verticalPadding: Style.space(2)
                        bordered: true
                        onClicked: root.openJobFolder(jobRow.job)
                      }
                    }
                  }
                }
              }
            }
          }

          // ---- Idle empty state.
          Text {
            width: parent.width
            visible: !root.info && !root.scanning && root.jobs.length === 0
            textFormat: Text.PlainText
            text: strings.t("panel.emptyHint")
            color: root.mutedColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }

          // ---- The scan result and download form.
          Column {
            width: parent.width
            visible: root.info !== null && !root.scanning
            spacing: Style.space(12)

            Row {
              width: parent.width
              spacing: Style.space(10)

              Rectangle {
                id: thumbnailBox
                visible: root.hasThumbnail
                width: Style.space(112)
                height: Style.space(63)
                radius: Style.cornerRadius
                color: Util.alpha(root.contentForeground, 0.08)
                clip: true

                SizedImage {
                  id: thumbnailImage
                  anchors.fill: parent
                  anchors.margins: 1
                  url: root.hasThumbnail ? root.info.thumbnail : ""
                  crop: true
                  cache: true
                  asynchronous: true
                  visible: status === Image.Ready
                }
                Text {
                  anchors.centerIn: parent
                  visible: !thumbnailImage.visible
                  text: "󰐊"
                  textFormat: Text.PlainText
                  color: root.mutedColor
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.title
                }
              }

              Column {
                width: parent.width - (thumbnailBox.visible ? thumbnailBox.width + parent.spacing : 0)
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

              Row {
                spacing: Style.space(6)

                Button {
                  text: root.extrasOpen ? strings.t("panel.extrasHide") : strings.t("panel.extrasShow")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  selected: root.extrasOpen
                  hasCursor: root.extrasOpen
                  onClicked: root.extrasOpen = !root.extrasOpen
                }
                Button {
                  visible: root.extrasOpen
                  text: strings.t("panel.subtitles")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  enabled: root.mode !== "audio"
                  selected: root.subtitles && root.mode !== "audio"
                  hasCursor: root.subtitles && root.mode !== "audio"
                  onClicked: root.toggleSubtitles()
                }
                Button {
                  visible: root.extrasOpen
                  text: strings.t("panel.sponsors")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  selected: root.sponsorblock
                  hasCursor: root.sponsorblock
                  onClicked: root.toggleSponsorblock()
                }
              }
            }

            // ---- Quality list, shown only for Quality mode.
            Column {
              width: parent.width
              visible: root.mode === "quality"
              spacing: Style.space(4)

              TextField {
                id: qualityFilterField
                width: parent.width
                visible: root.info && root.info.choices.length > 0
                placeholderText: strings.t("panel.qualityFilterPlaceholder")
                foreground: root.contentForeground
                font.family: root.contentFontFamily
                activeFocusOnTab: true
                inputMethodHints: Qt.ImhNoPredictiveText
                Keys.onPressed: function(event) { root.handleFieldKey(event, "qualityFilter") }
                onTextChanged: {
                  if (root.qualityFilter === text) return
                  root.qualityFilter = text
                  root.qualityIndex = 0
                  Qt.callLater(function() {
                    if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
                  })
                }
              }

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

              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: root.info && root.info.choices.length > 0 && root.filteredChoices.length === 0
                text: strings.t("panel.noMatches")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
              }

              Flickable {
                id: qualityScroll
                width: parent.width
                height: Math.min(qualityColumn.implicitHeight, Style.space(174))
                visible: root.info && root.filteredChoices.length > 0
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
                    model: root.filteredChoices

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
              TrimRange {
                id: trimRange
                width: parent.width
                visible: root.hasDuration
                duration: root.hasDuration ? root.info.duration : 0
                startSeconds: root.trimStart
                endSeconds: root.trimEnd
                foreground: root.contentForeground
                accent: root.accentColor
                fontFamily: root.contentFontFamily
                keyHandler: function(event) { root.handleFieldKey(event, "trim") }
                onRangeChanged: function(start, end) {
                  root.trimStart = start
                  root.trimEnd = end
                }
              }
              Row {
                visible: !root.hasDuration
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
                text: root.hasDuration ? strings.t("panel.trimSliderHint") : strings.t("panel.trimHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }
            }

            // ---- Output folder with path autocomplete.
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
                onTextChanged: {
                  if (!activeFocus || root.suppressFolderQuery) return
                  root.clearFolderSuggestions()
                  folderDebounce.restart()
                }
                onActiveFocusChanged: {
                  if (activeFocus) folderDebounce.restart()
                  else folderDebounce.stop()
                }
              }
              Column {
                width: parent.width
                visible: root.folderSuggestions.length > 0
                spacing: Style.space(2)

                Repeater {
                  model: root.folderSuggestions

                  Rectangle {
                    id: suggestionRow
                    required property var modelData
                    required property int index

                    width: parent ? parent.width : 0
                    height: suggestionText.implicitHeight + Style.space(8)
                    radius: Style.cornerRadius
                    color: index === root.folderSuggestionIndex
                           ? Style.selectedFillFor(root.contentForeground, root.accentColor)
                           : suggestionMouse.containsMouse
                             ? Style.hoverFillFor(root.contentForeground, root.accentColor)
                             : "transparent"

                    Text {
                      id: suggestionText
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(8)
                      anchors.right: parent.right
                      anchors.rightMargin: Style.space(8)
                      anchors.verticalCenter: parent.verticalCenter
                      textFormat: Text.PlainText
                      text: suggestionRow.modelData.name
                      color: suggestionRow.index === root.folderSuggestionIndex
                             ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                             : root.contentForeground
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                    }

                    MouseArea {
                      id: suggestionMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      preventStealing: true
                      cursorShape: Qt.PointingHandCursor
                      onContainsMouseChanged: if (containsMouse) root.folderSuggestionIndex = suggestionRow.index
                      onPressed: {
                        root.folderSuggestionIndex = suggestionRow.index
                        root.acceptFolderSuggestion(suggestionRow.index)
                      }
                    }
                  }
                }
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: strings.t("panel.folderHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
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
                enabled: !root.scanning && !root.missingYtdlp && !root.missingFfmpeg
                onClicked: root.queueDownload()
              }
            }
          }
        }
      }
    }
  }
}
