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
  // A scanned playlist stays here while its entries are browsed or one entry
  // is opened in detailIndex. root.info is the single video / detail scan.
  property var playlist: null
  property string playlistSourceUrl: ""
  property var playlistItems: []
  property int detailIndex: -1
  property bool playlistExpanded: false
  property int playlistIndex: 0
  property bool detailScanning: false
  property bool loadingDetail: false
  property string detailErrorKey: ""
  property string detailErrorDetail: ""
  property int itemScanToken: 0
  property int itemScanPendingIndex: -1
  property int itemScanIndex: -1
  property bool itemScanExited: false
  property int itemScanExitCode: 0
  property bool itemScanOutClosed: false
  property bool itemScanErrClosed: false
  property string itemScanOutText: ""
  property string itemScanErrText: ""
  readonly property int playlistPreviewCount: 5
  readonly property var filteredChoices: {
    var choices = root.info && root.info.choices ? root.info.choices : []
    return Model.filterChoices(choices, root.qualityFilter)
  }
  readonly property bool isPlaylist: root.playlist !== null && root.detailIndex < 0
  readonly property bool isDetail: root.playlist !== null && root.detailIndex >= 0
  readonly property var playlistEntries: root.playlist && root.playlist.entries ? root.playlist.entries : []
  readonly property var headerInfo: root.isPlaylist ? root.playlist : root.info
  readonly property int playlistSelectedCount: {
    var n = 0
    for (var i = 0; i < root.playlistItems.length; i++)
      if (root.playlistItems[i] && root.playlistItems[i].selected === true) n++
    return n
  }
  readonly property bool playlistAllSelected: root.playlistEntries.length > 0
      && root.playlistSelectedCount === root.playlistEntries.length
  readonly property bool playlistNoneSelected: root.playlistEntries.length > 0
      && root.playlistSelectedCount === 0
  readonly property int playlistShownCount: root.playlistExpanded
      ? root.playlistEntries.length
      : Math.min(root.playlistEntries.length, root.playlistPreviewCount)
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
  readonly property var playlistRepeaterItem: panel.loadedContent ? panel.loadedContent.playlistRows : null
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
  readonly property bool hasThumbnail: root.headerInfo !== null && root.headerInfo.thumbnail !== ""
  readonly property bool trimWhole: !root.hasDuration
      || (root.trimStart <= 0 && root.trimEnd >= Math.floor(root.info.duration))
  readonly property bool wantsSection: root.info === null ? false : root.hasDuration
      ? !root.trimWhole
      : root.startFieldItem !== null && (root.startFieldItem.text.trim() !== "" || root.endFieldItem.text.trim() !== "")
  readonly property string downloadLabel: {
    if (root.isDetail) return strings.t("panel.playlistDone")
    if (root.isPlaylist) {
      var count = root.playlistSelectedCount
      if (count === 1) return strings.t("panel.downloadPlaylistOne")
      if (count > 1) return strings.t("panel.downloadPlaylist").arg(count)
      return strings.t("panel.download")
    }
    return root.wantsSection ? strings.t("panel.downloadSection") : strings.t("panel.download")
  }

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
  readonly property string detailErrorText: {
    if (root.detailErrorKey === "") return ""
    return root.detailErrorDetail !== ""
        ? strings.t(root.detailErrorKey).arg(root.detailErrorDetail)
        : strings.t(root.detailErrorKey)
  }

  onSettingsChanged: root.fillFolderField()

  // ---- Panel lifecycle.
  onOpenedChanged: {
    if (!opened) {
      if (root.isDetail) root.syncDetailState()
      root.clearFolderSuggestions()
      return
    }
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    root.checkTools()
    root.fillFolderField()
    Qt.callLater(root.focusInitial)
  }

  // The popup's content is built lazily on first open, so the URL field can
  // appear after the panel opened; focus it (and offer a copied link) then.
  onUrlFieldItemChanged: {
    if (!root.opened || !root.urlFieldItem) return
    root.fillFolderField()
    if (!root.isPlaylist && !root.isDetail) Qt.callLater(root.focusUrl)
  }

  function focusInitial() {
    if (!root.opened) return
    if (root.isPlaylist || root.isDetail) {
      if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
      return
    }
    root.focusUrl()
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

  function clearScannedResult() {
    root.cancelItemScan()
    root.info = null
    root.playlist = null
    root.playlistSourceUrl = ""
    root.playlistItems = []
    root.detailIndex = -1
    root.playlistExpanded = false
    root.playlistIndex = 0
    root.detailErrorKey = ""
    root.detailErrorDetail = ""
    root.loadingDetail = false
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
    root.clearScannedResult()
    root.clearQualityFilter()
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
    if (parsed.isPlaylist === true) {
      root.playlistSourceUrl = root.scannedUrl
      root.playlist = parsed
      root.playlistItems = root.makePlaylistState(parsed)
      root.playlistExpanded = false
      root.playlistIndex = 0
      root.detailIndex = -1
      root.info = null
    } else {
      root.playlist = null
      root.playlistSourceUrl = ""
      root.playlistItems = []
      root.detailIndex = -1
      root.info = parsed
      root.mode = "best"
      root.qualityIndex = 0
      root.trimStart = 0
      root.trimEnd = parsed.duration >= 1 ? Math.floor(parsed.duration) : 0
    }
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
  }

  // ---- Playlist entry state and detail view.
  function makePlaylistState(info) {
    var items = []
    var entries = info && info.entries ? info.entries : []
    for (var i = 0; i < entries.length; i++) {
      var duration = Number(entries[i].duration)
      if (!isFinite(duration) || duration <= 0) duration = 0
      items.push({
        selected: true,
        mode: "best",
        formatId: "",
        needsAudio: false,
        qualityLabel: "",
        trimStart: 0,
        trimEnd: Math.floor(duration),
        startText: "",
        endText: "",
        subtitles: false,
        sponsorblock: false,
        scanned: false,
        info: null
      })
    }
    return items
  }

  function copyPlaylistItem(item) {
    var out = {}
    if (item) for (var key in item) out[key] = item[key]
    return out
  }

  function playlistItemState(index) {
    var item = root.playlistItems[index]
    return item ? item : null
  }

  function updatePlaylistItem(index, patch) {
    if (!root.playlist || index < 0 || index >= root.playlistEntries.length) return
    var items = root.playlistItems.slice()
    var item = root.copyPlaylistItem(items[index])
    for (var key in patch) item[key] = patch[key]
    items[index] = item
    root.playlistItems = items
  }

  function setPlaylistSelection(selected) {
    if (!root.playlist) return
    var items = []
    for (var i = 0; i < root.playlistEntries.length; i++) {
      var item = root.copyPlaylistItem(root.playlistItems[i])
      item.selected = selected
      items.push(item)
    }
    root.playlistItems = items
    if (!selected) root.playlistIndex = 0
  }

  function togglePlaylistItem(index) {
    if (!root.playlist || index < 0 || index >= root.playlistEntries.length) return
    var item = root.playlistItemState(index)
    root.updatePlaylistItem(index, { selected: !(item && item.selected === true) })
    root.playlistIndex = index
  }

  function movePlaylistIndex(delta) {
    var count = root.playlistShownCount
    if (count <= 0) return
    root.playlistIndex = Math.max(0, Math.min(count - 1, root.playlistIndex + delta))
    root.revealPlaylistRow()
  }

  function revealPlaylistRow() {
    var rep = root.playlistRepeaterItem
    var scroll = panel.loadedContent ? panel.loadedContent.mainScroll : null
    if (!rep || !scroll) return
    var row = rep.itemAt(root.playlistIndex)
    if (!row) return
    var y = row.mapToItem(scroll.contentItem, 0, 0).y
    var top = scroll.contentY
    var bottom = top + scroll.height
    if (y < top + Style.space(8)) scroll.contentY = Math.max(0, y - Style.space(8))
    else if (y + row.height > bottom - Style.space(8)) {
      var maxY = Math.max(0, scroll.contentHeight - scroll.height)
      scroll.contentY = Math.min(maxY, y + row.height - scroll.height + Style.space(8))
    }
  }

  function togglePlaylistExpanded() {
    if (!root.playlist || root.playlistEntries.length <= root.playlistPreviewCount) return
    root.playlistExpanded = !root.playlistExpanded
    if (!root.playlistExpanded && root.playlistIndex >= root.playlistShownCount)
      root.playlistIndex = Math.max(0, root.playlistShownCount - 1)
    if (root.playlistExpanded) Qt.callLater(root.revealPlaylistRow)
  }

  function handleDeleteRequest() {
    if (root.isPlaylist && root.playlistEntries.length > 0)
      root.togglePlaylistItem(root.playlistIndex)
  }

  function cancelItemScan() {
    root.itemScanToken += 1
    root.itemScanPendingIndex = -1
    root.detailScanning = false
    if (itemScanProc.running) itemScanProc.running = false
  }

  function startItemScan(index) {
    var entry = root.playlistEntries[index]
    if (!entry || entry.url === "") {
      if (root.detailIndex === index) root.detailScanning = false
      return
    }
    var built = Model.buildScanArgs(entry.url)
    if (!built.ok) {
      if (root.detailIndex === index) root.detailScanning = false
      return
    }
    if (root.detailIndex === index) root.detailScanning = true
    if (itemScanProc.running) {
      root.itemScanPendingIndex = index
      root.itemScanToken += 1
      itemScanProc.running = false
      return
    }
    root.itemScanToken += 1
    root.itemScanIndex = index
    root.itemScanPendingIndex = -1
    root.itemScanExited = false
    root.itemScanOutClosed = false
    root.itemScanErrClosed = false
    root.itemScanExitCode = 0
    root.itemScanOutText = ""
    root.itemScanErrText = ""
    itemScanProc.runToken = root.itemScanToken
    itemScanProc.command = built.args
    itemScanProc.running = true
  }

  function maybeFinishItemScan() {
    if (!root.detailScanning) return
    if (!root.itemScanExited || !root.itemScanOutClosed || !root.itemScanErrClosed) return
    var index = root.itemScanIndex
    if (index !== root.detailIndex) return
    root.detailScanning = false
    root.detailErrorKey = ""
    root.detailErrorDetail = ""
    if (root.itemScanOutText.length > Model.MAX_INFO_CHARS) {
      root.detailErrorKey = "panel.error.tooLarge"
      return
    }
    if (Model.isTimeoutExit(root.itemScanExitCode)) {
      root.detailErrorKey = "panel.error.timeout"
      return
    }
    if (root.itemScanExitCode !== 0) {
      var detail = Model.cleanError(root.itemScanErrText)
      var friendly = root.friendlyErrorKey(Model.classifyYtdlpError(detail))
      if (friendly !== "") root.detailErrorKey = friendly
      else if (detail !== "") {
        root.detailErrorKey = "panel.error.scanFailed"
        root.detailErrorDetail = detail
      } else root.detailErrorKey = "panel.error.badJson"
      return
    }
    var parsed = Model.parseInfo(root.itemScanOutText)
    if (!parsed.ok) {
      root.detailErrorKey = "panel.error." + parsed.code
      return
    }
    if (parsed.isPlaylist) {
      root.detailErrorKey = "panel.error.emptyPlaylist"
      return
    }
    var current = root.playlistItemState(index)
    var patched = { scanned: true, info: parsed }
    if (!current || !(Number(current.trimEnd) > 0)) {
      patched.trimEnd = parsed.duration >= 1 ? Math.floor(parsed.duration) : 0
    }
    root.updatePlaylistItem(index, patched)
    root.loadingDetail = true
    root.info = parsed
    if (parsed.duration >= 1) {
      if (root.trimEnd <= 0) root.trimEnd = Math.floor(parsed.duration)
      if (root.trimEnd > Math.floor(parsed.duration)) root.trimEnd = Math.floor(parsed.duration)
    }
    if (root.mode === "quality" && (!parsed.choices || parsed.choices.length === 0)) {
      root.mode = "best"
      root.qualityIndex = 0
    } else if (root.qualityIndex >= root.filteredChoices.length) {
      root.qualityIndex = 0
    }
    root.loadingDetail = false
    root.syncDetailState()
  }

  function syncDetailState() {
    if (!root.isDetail || root.loadingDetail) return
    var item = root.copyPlaylistItem(root.playlistItemState(root.detailIndex))
    item.mode = root.mode
    item.subtitles = root.subtitles
    item.sponsorblock = root.sponsorblock
    item.trimStart = root.trimStart
    item.trimEnd = root.trimEnd
    item.startText = root.startFieldItem ? root.startFieldItem.text : (item.startText || "")
    item.endText = root.endFieldItem ? root.endFieldItem.text : (item.endText || "")
    if (root.mode === "quality") {
      var choice = root.filteredChoices[root.qualityIndex]
      item.formatId = choice ? choice.formatId : ""
      item.needsAudio = choice ? choice.needsAudio : false
      item.qualityLabel = choice ? choice.label : ""
    }
    var items = root.playlistItems.slice()
    items[root.detailIndex] = item
    root.playlistItems = items
  }

  function choiceIndexForFormat(formatId) {
    if (!formatId) return 0
    var list = root.info && root.info.choices ? root.info.choices : []
    for (var i = 0; i < list.length; i++)
      if (list[i].formatId === formatId) return i
    return 0
  }

  function openPlaylistDetail(index) {
    if (!root.playlist || index < 0 || index >= root.playlistEntries.length) return
    if (root.isDetail) root.syncDetailState()
    var entry = root.playlistEntries[index]
    var item = root.copyPlaylistItem(root.playlistItemState(index))
    root.loadingDetail = true
    root.detailIndex = index
    root.playlistIndex = index
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    root.detailErrorKey = ""
    root.detailErrorDetail = ""
    root.clearFolderSuggestions()
    root.qualityFilter = ""
    if (root.qualityFilterItem && root.qualityFilterItem.text !== "")
      root.qualityFilterItem.text = ""
    root.mode = item.mode || "best"
    root.subtitles = item.subtitles === true
    root.sponsorblock = item.sponsorblock === true
    root.extrasOpen = false
    var baseDuration = item.info && item.info.duration >= 1
        ? item.info.duration
        : (Number(entry.duration) || 0)
    root.trimStart = Number(item.trimStart) > 0 ? Number(item.trimStart) : 0
    root.trimEnd = Number(item.trimEnd) > 0 ? Number(item.trimEnd) : Math.floor(baseDuration)
    if (root.startFieldItem) root.startFieldItem.text = item.startText || ""
    if (root.endFieldItem) root.endFieldItem.text = item.endText || ""
    if (item.info) {
      root.info = item.info
    } else {
      root.info = {
        ok: true,
        isPlaylist: false,
        title: entry.title || "",
        uploader: entry.uploader || (root.playlist.uploader || ""),
        duration: Number(entry.duration) || 0,
        thumbnail: entry.thumbnail || "",
        choices: []
      }
    }
    root.qualityIndex = root.choiceIndexForFormat(item.formatId || "")
    root.loadingDetail = false
    root.detailScanning = false
    if (item.scanned !== true) root.startItemScan(index)
    Qt.callLater(function() {
      if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
    })
  }

  function closePlaylistDetail() {
    if (!root.isDetail) return
    root.syncDetailState()
    root.cancelItemScan()
    var index = root.detailIndex
    root.detailIndex = -1
    root.playlistIndex = index
    root.loadingDetail = true
    root.info = null
    root.mode = "best"
    root.qualityIndex = 0
    root.clearQualityFilter()
    root.trimStart = 0
    root.trimEnd = 0
    root.subtitles = false
    root.sponsorblock = false
    root.extrasOpen = false
    if (root.startFieldItem) root.startFieldItem.text = ""
    if (root.endFieldItem) root.endFieldItem.text = ""
    root.loadingDetail = false
    root.detailErrorKey = ""
    root.detailErrorDetail = ""
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = ""
    Qt.callLater(function() {
      if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
      root.revealPlaylistRow()
    })
  }

  function playlistItemSummary(index) {
    var item = root.playlistItemState(index)
    if (!item) return strings.t("panel.modeBest")
    var entry = root.playlistEntries[index] || {}
    var parts = []
    var modeLabel = item.mode === "audio" ? strings.t("panel.modeAudio")
                  : item.mode === "quality" ? (item.qualityLabel || strings.t("panel.modeQuality"))
                  : strings.t("panel.modeBest")
    parts.push(modeLabel)
    var duration = item.info && item.info.duration >= 1
        ? item.info.duration
        : (Number(entry.duration) || 0)
    var trimmed = false
    if (duration >= 1) {
      trimmed = Number(item.trimStart) > 0 || Number(item.trimEnd) < Math.floor(duration)
    } else {
      trimmed = String(item.startText || "") !== "" || String(item.endText || "") !== ""
    }
    if (trimmed) parts.push(strings.t("panel.trimmed"))
    if (item.subtitles === true && item.mode !== "audio") parts.push(strings.t("panel.subtitled"))
    if (item.sponsorblock === true) parts.push(strings.t("panel.sponsorsSkipped"))
    return parts.join(" · ")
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

  Process {
    id: itemScanProc
    property int runToken: 0
    command: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (itemScanProc.runToken !== root.itemScanToken) return
        root.itemScanOutText = String(text || "")
        root.itemScanOutClosed = true
        root.maybeFinishItemScan()
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (itemScanProc.runToken !== root.itemScanToken) return
        root.itemScanErrText = String(text || "")
        root.itemScanErrClosed = true
        root.maybeFinishItemScan()
      }
    }
    onExited: function(exitCode) {
      if (itemScanProc.runToken !== root.itemScanToken) {
        if (root.itemScanPendingIndex >= 0) {
          var next = root.itemScanPendingIndex
          root.itemScanPendingIndex = -1
          Qt.callLater(function() { root.startItemScan(next) })
        }
        return
      }
      root.itemScanExitCode = exitCode
      root.itemScanExited = true
      root.maybeFinishItemScan()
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

  function createDownloadJob(url, title, formatLabel, built) {
    var job = jobComponent.createObject(root, {
      jobId: root.nextJobId,
      url: url,
      title: title,
      mode: root.mode,
      formatLabel: formatLabel,
      trimmed: built.section !== "",
      dir: built.dir,
      args: built.args,
      status: "queued"
    })
    if (!job) return null
    root.nextJobId += 1
    job.changed.connect(function() { root.jobsRevision += 1 })
    job.finished.connect(function() { root.onJobFinished(job) })
    return job
  }

  function queueDownload() {
    if (root.scanning) return
    if (root.isDetail) {
      root.closePlaylistDetail()
      return
    }
    if (!root.info && !root.isPlaylist) {
      root.scan()
      return
    }
    var dir = root.effectiveDir()
    var plans = []

    if (root.isPlaylist) {
      if (root.playlistSelectedCount === 0) {
        root.setError("panel.error.playlistNone", "")
        return
      }
      for (var i = 0; i < root.playlistEntries.length; i++) {
        var item = root.playlistItemState(i)
        if (!item || item.selected !== true) continue
        var entry = root.playlistEntries[i]
        var itemMode = item.mode || "best"
        var entryUrl = entry.url !== "" ? entry.url : root.playlistSourceUrl
        var itemDuration = item.info && item.info.duration >= 1
            ? item.info.duration
            : (Number(entry.duration) || 0)
        var startText = ""
        var endText = ""
        if (itemDuration >= 1) {
          var whole = Number(item.trimStart) <= 0 && Number(item.trimEnd) >= Math.floor(itemDuration)
          if (!whole) {
            startText = String(Math.round(Number(item.trimStart) || 0))
            endText = String(Math.round(Number(item.trimEnd) || 0))
          }
        } else {
          startText = String(item.startText || "")
          endText = String(item.endText || "")
        }
        var opts = {
          url: entryUrl,
          dir: dir,
          home: root.home,
          mode: itemMode,
          formatId: itemMode === "quality" ? (item.formatId || "") : "",
          needsAudio: itemMode === "quality" ? item.needsAudio === true : false,
          start: startText,
          end: endText,
          duration: itemDuration,
          subtitles: item.subtitles === true,
          sponsorblock: item.sponsorblock === true
        }
        if (entry.url === "") opts.playlistItem = entry.index
        var builtEntry = Model.buildDownloadArgs(opts)
        if (!builtEntry.ok) {
          root.setError("panel.error." + builtEntry.code, "")
          return
        }
        var itemModeLabel = itemMode === "best" ? strings.t("panel.modeBest")
                         : itemMode === "audio" ? strings.t("panel.modeAudio")
                         : (item.qualityLabel || strings.t("panel.modeQuality"))
        var labelParts = [strings.t("panel.playlistItemLabel").arg(entry.index), itemModeLabel]
        if (builtEntry.section !== "") labelParts.push(strings.t("panel.trimmed"))
        if (item.subtitles === true && itemMode !== "audio") labelParts.push(strings.t("panel.subtitled"))
        if (item.sponsorblock === true) labelParts.push(strings.t("panel.sponsorsSkipped"))
        plans.push({
          url: entryUrl,
          title: entry.title !== "" ? entry.title : entryUrl,
          label: labelParts.join(" · "),
          built: builtEntry
        })
      }
    } else {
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
      var modeLabel = root.mode === "best" ? strings.t("panel.modeBest")
                   : root.mode === "audio" ? strings.t("panel.modeAudio")
                   : (choice ? choice.label : strings.t("panel.modeQuality"))
      var url = root.urlFieldItem ? root.urlFieldItem.text.trim() : ""
      var built = Model.buildDownloadArgs({
        url: url,
        dir: dir,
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
      var labelParts = [modeLabel]
      if (built.section !== "") labelParts.push(strings.t("panel.trimmed"))
      if (root.subtitles && root.mode !== "audio") labelParts.push(strings.t("panel.subtitled"))
      if (root.sponsorblock) labelParts.push(strings.t("panel.sponsorsSkipped"))
      plans.push({
        url: url,
        title: root.info.title !== "" ? root.info.title : url,
        label: labelParts.join(" · "),
        built: built
      })
    }

    root.persistFolder()
    var newJobs = []
    for (var p = 0; p < plans.length; p++) {
      var plan = plans[p]
      var job = root.createDownloadJob(plan.url, plan.title, plan.label, plan.built)
      if (!job) return
      newJobs.push(job)
    }
    root.jobs = root.jobs.concat(newJobs)
    root.jobsRevision += 1
    root.clearFolderSuggestions()

    // Clear the scanned form so the next link can be pasted right away.
    root.cancelItemScan()
    if (root.urlFieldItem) root.urlFieldItem.text = ""
    root.scannedUrl = ""
    root.info = null
    root.playlist = null
    root.playlistSourceUrl = ""
    root.playlistItems = []
    root.detailIndex = -1
    root.playlistExpanded = false
    root.playlistIndex = 0
    root.mode = "best"
    root.qualityIndex = 0
    root.clearQualityFilter()
    root.trimStart = 0
    root.trimEnd = 0
    root.subtitles = false
    root.sponsorblock = false
    root.errorKey = ""
    root.errorDetail = ""
    root.noticeKey = newJobs.length > 1 ? "panel.queuedPlaylist" : "panel.queued"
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
    }
    if (root.folderFieldItem) fields.push(root.folderFieldItem)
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
      if (root.isDetail) root.closePlaylistDetail()
      else root.close()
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
      else if (root.isDetail) root.closePlaylistDetail()
      else if (root.info || root.isPlaylist) root.queueDownload()
      else root.scan()
    }
  }

  function toggleSubtitles() {
    if (root.scanning || !root.info || root.mode === "audio") return
    root.extrasOpen = true
    root.subtitles = !root.subtitles
    root.syncDetailState()
  }

  function toggleSponsorblock() {
    if (root.scanning || !root.info) return
    root.extrasOpen = true
    root.sponsorblock = !root.sponsorblock
    root.syncDetailState()
  }

  function setMode(next) {
    if (root.scanning || !root.info) return
    if (next === "quality" && (!root.info.choices || root.info.choices.length === 0)) return
    root.mode = next
    if (next === "quality") Qt.callLater(function() {
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
    })
    root.syncDetailState()
  }

  function moveCursor(dx, dy) {
    if (root.scanning) return
    if (root.isPlaylist) {
      if (dy !== 0) root.movePlaylistIndex(dy)
      else if (dx > 0 && root.playlistEntries.length > 0) root.openPlaylistDetail(root.playlistIndex)
      return
    }
    if (!root.info) return
    var modes = ["best", "audio", "quality"]
    if (dx !== 0) {
      var start = modes.indexOf(root.mode)
      if (start < 0) start = 0
      for (var step = 1; step <= modes.length; step++) {
        var candidate = modes[(start + dx * step + modes.length * step) % modes.length]
        if (candidate === "quality" && root.info.choices.length === 0) continue
        root.mode = candidate
        root.syncDetailState()
        return
      }
    }
    if (dy !== 0 && root.mode === "quality" && root.filteredChoices.length > 0) {
      root.qualityIndex = Math.max(0, Math.min(root.filteredChoices.length - 1, root.qualityIndex + dy))
      if (root.qualityScrollItem) root.qualityScrollItem.revealSelected()
      root.syncDetailState()
    }
  }

  function handleTextKey(text) {
    var key = String(text).toLowerCase()
    if (key === "c") {
      root.cancelAll()
      return
    }
    if (root.scanning) return
    if (root.isPlaylist) {
      if (key === "a") root.setPlaylistSelection(true)
      else if (key === "n") root.setPlaylistSelection(false)
      else if (key === "e") root.openPlaylistDetail(root.playlistIndex)
      else if (key === "m") root.togglePlaylistExpanded()
      else if (key === "s") root.scan()
      return
    }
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
      property alias playlistRows: playlistRows
      property alias mainScroll: mainScroll
      implicitHeight: mainColumn.implicitHeight
      anchors.fill: parent
      blocked: root.typing
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: function(modifiers) {
        if (root.scanning) return
        if (root.isDetail) root.closePlaylistDetail()
        else if (root.info || root.isPlaylist) root.queueDownload()
        else root.scan()
      }
      onCloseRequested: function() {
        if (root.isDetail) root.closePlaylistDetail()
        else root.close()
      }
      onDeleteRequested: root.handleDeleteRequest()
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
                  root.clearScannedResult()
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
            visible: !root.info && !root.playlist && !root.scanning && root.jobs.length === 0
            textFormat: Text.PlainText
            text: strings.t("panel.emptyHint")
            color: root.mutedColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }

          // ---- The scan result, playlist and download form.
          Column {
            width: parent.width
            visible: (root.info !== null || root.isPlaylist) && !root.scanning
            spacing: Style.space(12)

            // ---- Detail back row.
            Row {
              width: parent.width
              visible: root.isDetail
              spacing: Style.space(8)

              Button {
                id: backButton
                text: strings.t("panel.playlistBack")
                foreground: root.contentForeground
                accent: root.accentColor
                fontFamily: root.contentFontFamily
                fontSize: Style.font.bodySmall
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(2)
                bordered: true
                onClicked: root.closePlaylistDetail()
              }
              Text {
                width: Math.max(0, parent.width - backButton.width - parent.spacing)
                textFormat: Text.PlainText
                text: root.isDetail && root.detailIndex >= 0 && root.playlistEntries[root.detailIndex]
                      ? strings.t("panel.playlistItemMeta").arg(root.playlistEntries[root.detailIndex].index).arg(root.playlistEntries.length)
                      : ""
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
                anchors.verticalCenter: parent.verticalCenter
              }
            }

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
                  url: root.hasThumbnail ? root.headerInfo.thumbnail : ""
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
                  text: root.headerInfo ? root.headerInfo.title : ""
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
                    if (!root.headerInfo) return ""
                    var parts = []
                    if (root.headerInfo.uploader !== "") parts.push(root.headerInfo.uploader)
                    if (root.isPlaylist) {
                      parts.push(root.headerInfo.entriesTruncated
                                 ? strings.t("panel.playlistMetaTruncated").arg(root.headerInfo.playlistCount).arg(root.playlistEntries.length)
                                 : strings.t("panel.playlistMeta").arg(root.playlistEntries.length))
                    } else if (root.headerInfo.duration > 0) {
                      parts.push(Model.formatDuration(root.headerInfo.duration))
                    }
                    return parts.join(" · ")
                  }
                  color: root.mutedColor
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }
              }
            }

            // ---- Playlist overview: the videos are listed directly, with a
            //      toggle per video and a detail pane for per-video options.
            Column {
              width: parent.width
              visible: root.isPlaylist
              spacing: Style.space(8)

              Row {
                width: parent.width
                spacing: Style.space(6)

                Text {
                  width: Math.max(0, parent.width - selectAllButton.width - clearButton.width - parent.spacing * 2)
                  textFormat: Text.PlainText
                  text: strings.t("panel.playlistSelected").arg(root.playlistSelectedCount).arg(root.playlistEntries.length)
                  color: root.mutedColor
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                  anchors.verticalCenter: parent.verticalCenter
                }
                Button {
                  id: selectAllButton
                  text: strings.t("panel.playlistSelectAll")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  selected: root.playlistAllSelected
                  hasCursor: root.playlistAllSelected
                  onClicked: root.setPlaylistSelection(true)
                }
                Button {
                  id: clearButton
                  text: strings.t("panel.playlistSelectNone")
                  foreground: root.contentForeground
                  accent: root.accentColor
                  fontFamily: root.contentFontFamily
                  fontSize: Style.font.bodySmall
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  bordered: true
                  selected: root.playlistNoneSelected
                  hasCursor: root.playlistNoneSelected
                  onClicked: root.setPlaylistSelection(false)
                }
              }

              Text {
                width: parent.width
                visible: root.playlistEntries.length > 0
                textFormat: Text.PlainText
                text: strings.t("panel.playlistClickHint")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }

              Column {
                id: playlistColumn
                width: parent.width
                spacing: Style.space(2)

                Repeater {
                  id: playlistRows
                  model: root.playlistShownCount

                  Rectangle {
                    id: playlistRow
                    required property int index
                    readonly property var entry: root.playlistEntries[index] || ({})
                    readonly property var itemState: root.playlistItems[index] || ({})
                    readonly property bool checked: itemState.selected === true
                    readonly property bool highlighted: index === root.playlistIndex

                    width: playlistColumn.width
                    height: playlistRowBody.implicitHeight + Style.space(10)
                    radius: Style.cornerRadius
                    color: highlighted
                           ? Style.selectedFillFor(root.contentForeground, root.accentColor)
                           : rowOpenMouse.containsMouse ? Style.hoverFillFor(root.contentForeground, root.accentColor) : "transparent"

                    MouseArea {
                      id: rowOpenMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        root.playlistIndex = playlistRow.index
                        root.openPlaylistDetail(playlistRow.index)
                      }
                    }

                    Row {
                      id: playlistRowBody
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(8)
                      anchors.right: parent.right
                      anchors.rightMargin: Style.space(8)
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(8)

                      Rectangle {
                        width: Style.space(15)
                        height: Style.space(15)
                        radius: Math.min(4, Style.cornerRadius)
                        color: playlistRow.checked ? root.accentColor : "transparent"
                        border.width: Math.max(1, Style.space(1))
                        border.color: playlistRow.checked ? root.accentColor : root.mutedColor
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                          anchors.centerIn: parent
                          visible: playlistRow.checked
                          text: "✓"
                          textFormat: Text.PlainText
                          color: Commons.Color.background
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }

                        MouseArea {
                          id: checkboxMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          cursorShape: Qt.PointingHandCursor
                          onClicked: {
                            root.playlistIndex = playlistRow.index
                            root.togglePlaylistItem(playlistRow.index)
                          }
                        }
                      }

                      Column {
                        width: Math.max(0, parent.width - Style.space(15) - durationText.implicitWidth - parent.spacing * 2)
                        spacing: Style.space(1)
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                          width: parent.width
                          textFormat: Text.PlainText
                          text: playlistRow.entry.title || ""
                          color: playlistRow.highlighted
                                 ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                                 : root.contentForeground
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                        }
                        Text {
                          width: parent.width
                          textFormat: Text.PlainText
                          text: root.playlistItemSummary(playlistRow.index)
                          color: playlistRow.highlighted
                                 ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                                 : root.mutedColor
                          font.family: root.contentFontFamily
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                        }
                      }

                      Text {
                        id: durationText
                        visible: (playlistRow.entry.duration || 0) > 0
                        textFormat: Text.PlainText
                        text: (playlistRow.entry.duration || 0) > 0 ? Model.formatDuration(playlistRow.entry.duration) : ""
                        color: playlistRow.highlighted
                               ? Style.selectedStateColor(root.contentForeground, root.accentColor)
                               : root.mutedColor
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }
                  }
                }
              }

              Button {
                visible: root.playlistEntries.length > root.playlistPreviewCount
                text: root.playlistExpanded
                      ? strings.t("panel.playlistShowLess")
                      : strings.t("panel.playlistShowMore").arg(root.playlistEntries.length - root.playlistPreviewCount)
                foreground: root.contentForeground
                accent: root.accentColor
                fontFamily: root.contentFontFamily
                fontSize: Style.font.bodySmall
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(2)
                bordered: true
                onClicked: root.togglePlaylistExpanded()
              }
            }

            // ---- Reading formats for the opened playlist video.
            Row {
              visible: root.isDetail && root.detailScanning
              spacing: Style.space(8)
              Text {
                text: "󰦖"
                textFormat: Text.PlainText
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.body
                RotationAnimator on rotation {
                  running: root.detailScanning && !Style.reduceMotion
                  from: 0; to: 360
                  duration: Style.duration(900)
                  loops: Animation.Infinite
                }
              }
              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.playlistScanningItem")
                color: root.mutedColor
                font.family: root.contentFontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Text {
              width: parent.width
              visible: root.isDetail && root.detailErrorText !== ""
              textFormat: Text.PlainText
              text: root.detailErrorText
              color: Commons.Color.urgent
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }

            // ---- Download type (single video and opened playlist item).
            Column {
              width: parent.width
              visible: !root.isPlaylist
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
                  visible: !root.isPlaylist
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
              visible: !root.isPlaylist && root.mode === "quality"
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
                  root.syncDetailState()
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
                        onClicked: {
                          root.qualityIndex = qualityRow.index
                          root.syncDetailState()
                        }
                      }
                    }
                  }
                }
              }
            }

            // ---- Trim range.
            Column {
              width: parent.width
              visible: !root.isPlaylist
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
                  root.syncDetailState()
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
                  onTextChanged: root.syncDetailState()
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
                  onTextChanged: root.syncDetailState()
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
                text: root.isPlaylist ? strings.t("panel.playlistKeysHint")
                      : root.isDetail ? strings.t("panel.detailKeysHint")
                      : strings.t("panel.keysHint")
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
                         && !(root.isPlaylist && root.playlistSelectedCount === 0)
                onClicked: root.isDetail ? root.closePlaylistDetail() : root.queueDownload()
              }
            }
          }
        }
      }
    }
  }
}
