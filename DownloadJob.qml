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
  property string errorCode: ""
  property bool cancelRequested: false
  property bool exited: false
  property int exitCode: 0
  property bool errClosed: false
  property string errText: ""
  // Internal download bookkeeping: bytes already finished for earlier
  // streams of this job (video + audio), whether any transfer started, and
  // why we are stopping early.
  property real finishedBytes: 0
  property bool started: false
  property string abortCode: ""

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
    errorCode = ""
    cancelRequested = false
    exited = false
    exitCode = 0
    errClosed = false
    errText = ""
    finishedBytes = 0
    started = false
    abortCode = ""
    killTimer.stop()
    proc.command = job.args
    proc.running = true
    changed()
  }

  function resetForRetry() {
    if (status !== "error" && status !== "cancelled") return
    killTimer.stop()
    status = "queued"
    percent = 0
    downloadedBytes = 0
    totalBytes = 0
    speedBytes = 0
    etaSeconds = -1
    pendingFile = ""
    savedPath = ""
    errorDetail = ""
    errorCode = ""
    cancelRequested = false
    exited = false
    exitCode = 0
    errClosed = false
    errText = ""
    finishedBytes = 0
    started = false
    abortCode = ""
    changed()
  }

  function cancel() {
    if (status === "queued") {
      killTimer.stop()
      status = "cancelled"
      changed()
      finished()
      return
    }
    if (status !== "running" || cancelRequested) return
    cancelRequested = true
    proc.signal(15)
    killTimer.restart()
  }

  // Stop for a policy limit (size or duration). The supervisor kills the
  // whole yt-dlp/ffmpeg process group, and the job keeps the limit reason.
  function abortWith(code) {
    if (abortCode !== "" || status !== "running") return
    abortCode = code
    if (!cancelRequested) {
      cancelRequested = true
      proc.signal(15)
      killTimer.restart()
    }
    changed()
  }

  function handleLine(line) {
    if (status !== "running") return
    var raw = String(line === undefined || line === null ? "" : line)
    if (/file is larger than max-filesize/i.test(raw)) {
      job.abortWith("tooBig")
      return
    }
    if (/does not pass filter/i.test(raw)) {
      job.abortWith("tooLong")
      return
    }
    var progress = Model.parseProgress(raw)
    if (progress) {
      job.started = true
      var next = progress.downloaded !== null ? progress.downloaded : 0
      // yt-dlp reports progress per output stream; when it resets to start
      // the audio stream, keep the bytes already used by the video stream.
      if (next < job.downloadedBytes) job.finishedBytes += job.downloadedBytes
      job.downloadedBytes = next
      job.percent = progress.percent
      job.totalBytes = progress.total !== null ? progress.total : 0
      job.speedBytes = progress.speed !== null ? progress.speed : 0
      job.etaSeconds = progress.eta !== null ? progress.eta : -1
      job.changed()
      if (job.finishedBytes + job.downloadedBytes > Model.MAX_DOWNLOAD_BYTES)
        job.abortWith("tooBig")
      return
    }
    var file = Model.parseFile(raw)
    if (file !== "") job.pendingFile = file
  }

  function maybeFinish() {
    if (status !== "running" || !exited || !errClosed) return
    killTimer.stop()
    if (abortCode !== "") {
      status = "error"
      errorCode = abortCode
    } else if (cancelRequested) {
      status = "cancelled"
      cancelRequested = false
    } else if (exitCode === 0) {
      if (pendingFile === "") {
        // A successful-looking exit with no saved file means yt-dlp skipped
        // the item (the only filter we pass is the duration/live limit).
        status = "error"
        errorCode = started ? "" : "tooLong"
      } else {
        status = "done"
        savedPath = pendingFile
        percent = 100
      }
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

  // Backstop in case the supervisor itself does not exit after its own
  // grace period; the supervisor normally KILLs the child group first.
  property Timer killTimer: Timer {
    interval: 6000
    repeat: false
    onTriggered: {
      if (job.status === "running" && job.cancelRequested) job.proc.signal(9)
    }
  }
}
