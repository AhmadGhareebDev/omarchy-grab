import QtQuick
import Quickshell.Io
import "Model.js" as Model

// One yt-dlp download in Grab's queue. Panel creates one per queued job and
// starts it when a concurrency slot is free; it keeps running while the panel
// is closed and reports progress as QML properties so the list and the bar
// update live.
QtObject {
  id: job

  property int jobId: 0
  property string url: ""
  property string title: ""
  property string mode: "best"
  property string formatLabel: ""
  property bool trimmed: false
  property string dir: ""
  property var args: []
  property string status: "queued" // queued | running | done | cancelled | error
  property real percent: 0
  property real downloadedBytes: 0
  property real totalBytes: 0
  property real speedBytes: 0
  property real etaSeconds: -1
  property string pendingFile: ""
  property string savedPath: ""
  property string errorDetail: ""
  property bool cancelRequested: false
  property bool exited: false
  property int exitCode: 0
  property bool errClosed: false
  property string errText: ""

  signal changed()
  signal finished()

  function start() {
    if (status !== "queued") return
    status = "running"
    percent = 0
    downloadedBytes = 0
    totalBytes = 0
    speedBytes = 0
    etaSeconds = -1
    pendingFile = ""
    savedPath = ""
    errorDetail = ""
    cancelRequested = false
    exited = false
    exitCode = 0
    errClosed = false
    errText = ""
    proc.command = job.args
    proc.running = true
    changed()
  }

  function resetForRetry() {
    if (status !== "error" && status !== "cancelled") return
    status = "queued"
    percent = 0
    downloadedBytes = 0
    totalBytes = 0
    speedBytes = 0
    etaSeconds = -1
    pendingFile = ""
    savedPath = ""
    errorDetail = ""
    cancelRequested = false
    exited = false
    exitCode = 0
    errClosed = false
    errText = ""
    changed()
  }

  function cancel() {
    if (status === "queued") {
      status = "cancelled"
      changed()
      finished()
      return
    }
    if (status !== "running" || cancelRequested) return
    cancelRequested = true
    proc.signal(15)
  }

  function handleLine(line) {
    var progress = Model.parseProgress(line)
    if (progress) {
      percent = progress.percent
      downloadedBytes = progress.downloaded !== null ? progress.downloaded : 0
      totalBytes = progress.total !== null ? progress.total : 0
      speedBytes = progress.speed !== null ? progress.speed : 0
      etaSeconds = progress.eta !== null ? progress.eta : -1
      changed()
      return
    }
    var file = Model.parseFile(line)
    if (file !== "") pendingFile = file
  }

  function maybeFinish() {
    if (status !== "running" || !exited || !errClosed) return
    if (cancelRequested) {
      status = "cancelled"
      cancelRequested = false
    } else if (exitCode === 0) {
      status = "done"
      if (pendingFile !== "") savedPath = pendingFile
      percent = 100
    } else {
      status = "error"
      errorDetail = Model.cleanError(errText)
    }
    speedBytes = 0
    etaSeconds = -1
    changed()
    finished()
  }

  property Process proc: Process {
    command: []
    stdout: SplitParser {
      onRead: function(line) { job.handleLine(line) }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        job.errText = String(text || "")
        job.errClosed = true
        job.maybeFinish()
      }
    }
    onExited: function(exitCode) {
      job.exitCode = exitCode
      job.exited = true
      job.maybeFinish()
    }
  }
}
