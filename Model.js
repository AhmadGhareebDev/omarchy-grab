// Pure logic for Grab: reading yt-dlp's JSON and progress output, building
// its argument lists, and checking what the panel's fields hold. It uses no
// QML types so the tests can run it with plain Node.
.pragma library

var MAX_INFO_CHARS = 8 * 1024 * 1024
var MAX_ERROR_CHARS = 64 * 1024
var SCAN_TIMEOUT_SECONDS = 60
var SCAN_KILL_AFTER_SECONDS = 2
var MAX_FORMATS = 500
var MAX_CHOICES = 30
var MAX_PLAYLIST_ENTRIES = 100
var MAX_URL = 2048
var MAX_DIR = 1024
var MAX_FOLDER_OUTPUT = 256 * 1024
var MAX_SUGGESTIONS = 30
// Hard caps for one download as a whole. The file size is also enforced while
// the transfer runs (and for temporary/post-processing files on disk), for
// sites that do not report a size up front.
var MAX_DOWNLOAD_BYTES = 8 * 1024 * 1024 * 1024
var MAX_DOWNLOAD_SIZE = "8G"
var MAX_DURATION_SECONDS = 6 * 60 * 60
var MAX_DOWNLOAD_SECONDS = 6 * 60 * 60
var DOWNLOAD_HOME_PLACEHOLDER = "@GRAB_HOME@"
var DOWNLOAD_TMP_PLACEHOLDER = "@GRAB_TMP@"
var DOWNLOAD_TIMEOUT_EXIT = 124
var DOWNLOAD_BUDGET_EXIT = 125

// The progress template yt-dlp fills in for each update line. The GRAB
// marker keeps our lines apart from anything else yt-dlp prints.
var PROGRESS_TEMPLATE = "GRAB|%(progress._percent_str)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s"
var FILE_MARKER = "GRABFILE|"
// Compatibility-first "best": H.264 + AAC, then H.264 + any audio, then VP9,
// then whatever yt-dlp would pick on its own (which can be AV1).
var BEST_SELECTOR = "bestvideo[vcodec^=avc1]+bestaudio[acodec^=mp4a]/bestvideo[vcodec^=avc1]+bestaudio/bestvideo[vcodec^=vp9]+bestaudio[acodec^=mp4a]/bestvideo[vcodec^=vp9]+bestaudio/bestvideo+bestaudio/best"

function cleanText(value, maxLength) {
  var text = String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001f\u007f]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  var limit = Number(maxLength)
  if (isFinite(limit) && limit > 0 && text.length > limit)
    text = text.slice(0, limit - 1) + "…"
  return text
}

function normalizeUrl(value) {
  var url = String(value === undefined || value === null ? "" : value).trim()
  if (url.length === 0 || url.length > MAX_URL) return ""
  if (/[\s\u0000-\u001f\u007f]/.test(url)) return ""
  if (!/^https?:\/\/[^\/?#\s]+/i.test(url)) return ""
  return url
}

function looksLikeUrl(value) {
  return normalizeUrl(value) !== ""
}

function normalizeDir(value, home) {
  var dir = String(value === undefined || value === null ? "" : value).trim()
  if (dir === "") return ""
  if (dir.length > MAX_DIR) return ""
  if (/[\u0000-\u001f\u007f]/.test(dir)) return ""
  if (dir === "~") dir = String(home || "")
  else if (dir.indexOf("~/") === 0) dir = String(home || "") + dir.slice(1)
  if (dir.length < 2 || dir.charAt(0) !== "/") return ""
  dir = dir.replace(/\/{2,}/g, "/")
  while (dir.length > 1 && dir.charAt(dir.length - 1) === "/") dir = dir.slice(0, -1)
  return dir
}

// Splits what the user typed in the folder field into the directory to list
// and the prefix to match, keeping the typed base (absolute or ~/) so a chosen
// suggestion can be written back in the same form.
function parseFolderQuery(value, home) {
  var text = String(value === undefined || value === null ? "" : value)
  if (text === "" || text.length > MAX_DIR) return { ok: false }
  if (/[\u0000-\u001f\u007f]/.test(text)) return { ok: false }
  var homeDir = String(home || "")
  var expanded = text
  var base = ""
  if (text === "~") {
    if (homeDir === "") return { ok: false }
    expanded = homeDir + "/"
    base = "~/"
  } else if (text.indexOf("~/") === 0) {
    expanded = homeDir + text.slice(1)
  }
  if (expanded.length === 0 || expanded.charAt(0) !== "/") return { ok: false }
  var slash = expanded.lastIndexOf("/")
  var dir = expanded.slice(0, slash)
  var prefix = slash === expanded.length - 1 ? "" : expanded.slice(slash + 1)
  if (dir === "") dir = "/"
  dir = dir.replace(/\/{2,}/g, "/")
  if (dir.length > MAX_DIR) return { ok: false }
  if (base === "") {
    var typedSlash = text.lastIndexOf("/")
    base = typedSlash >= 0 ? text.slice(0, typedSlash + 1) : ""
  }
  if (base === "" || base.charAt(base.length - 1) !== "/") return { ok: false }
  return { ok: true, dir: dir, prefix: prefix, base: base }
}

function buildFolderListArgs(dir) {
  var clean = String(dir === undefined || dir === null ? "" : dir)
  if (clean === "" || clean.length > MAX_DIR) return null
  if (/[\u0000-\u001f\u007f]/.test(clean)) return null
  if (clean.charAt(0) !== "/") return null
  clean = clean.replace(/\/{2,}/g, "/")
  return ["ls", "-1p", "--", clean]
}

// Reads `ls -1p` output: only directory entries (ending in /) that share the
// typed prefix, capped and de-duplicated.
function folderSuggestions(output, query, limit) {
  if (!query || !query.ok) return []
  var text = String(output || "")
  if (text.length > MAX_FOLDER_OUTPUT) text = text.slice(0, MAX_FOLDER_OUTPUT)
  var lines = text.split(/\r?\n/)
  var max = Number(limit)
  if (!isFinite(max) || max <= 0 || max > MAX_SUGGESTIONS) max = MAX_SUGGESTIONS
  var seen = {}
  var out = []
  for (var i = 0; i < lines.length && out.length < max; i++) {
    var line = lines[i]
    if (line.length < 2 || line.charAt(line.length - 1) !== "/") continue
    var name = line.slice(0, -1)
    if (name === "." || name === ".." || name.length > 120) continue
    if (/[\u0000-\u001f\u007f]/.test(name)) continue
    if (query.prefix !== "" && name.indexOf(query.prefix) !== 0) continue
    if (seen[name]) continue
    seen[name] = true
    out.push({ name: name, completion: query.base + name + "/" })
  }
  return out
}

function validFormatId(id) {
  return typeof id === "string" && /^[A-Za-z0-9_.-]{1,64}$/.test(id)
}

function hasVideo(f) {
  if (!f) return false
  if (typeof f.vcodec !== "string" || f.vcodec === "none") return false
  var height = Number(f.height)
  return isFinite(height) && height > 0 && height <= 10000
}

function hasAudio(f) {
  return !!f && typeof f.acodec === "string" && f.acodec !== "none"
}

function isUsableVideo(f) {
  if (!hasVideo(f) || !validFormatId(f.format_id)) return false
  var note = String(f.format_note || "").toLowerCase()
  if (note.indexOf("storyboard") >= 0) return false
  if (String(f.ext || "").toLowerCase() === "mhtml") return false
  if (f.has_drm === true) return false
  return true
}

function codecLabel(vcodec) {
  var v = String(vcodec || "").toLowerCase()
  if (/^avc1|^h264/.test(v)) return "H.264"
  if (/^hev1|^hvc1|^h265/.test(v)) return "HEVC"
  if (/^vp0?9|^vp9/.test(v)) return "VP9"
  if (/^av01/.test(v)) return "AV1"
  if (/^mp4v/.test(v)) return "MPEG-4"
  return ""
}

function codecRank(vcodec) {
  var v = String(vcodec || "").toLowerCase()
  if (/^avc1|^h264/.test(v)) return 100
  if (/^hev1|^hvc1|^h265/.test(v)) return 70
  if (/^vp0?9|^vp9/.test(v)) return 50
  if (/^av01/.test(v)) return 40
  if (/^mp4v/.test(v)) return 30
  return 60
}

function formatScore(f) {
  var score = codecRank(f.vcodec)
  if (String(f.ext || "").toLowerCase() === "mp4") score += 20
  var tbr = Number(f.tbr)
  // Bitrate only breaks ties between the same codec and container.
  if (isFinite(tbr) && tbr > 0) score += Math.min(15, tbr / 1000)
  if (hasAudio(f)) score += 5
  if (Number(f.filesize) > 0) score += 1
  return score
}

function estimateSize(f) {
  var size = Number(f.filesize)
  if (isFinite(size) && size > 0) return size
  var approx = Number(f.filesize_approx)
  if (isFinite(approx) && approx > 0) return approx
  return 0
}

// One row per resolution + codec + container, best bitrate for each. Direct
// HTTP formats win over HLS/DASH manifests when a site offers both, since the
// manifests duplicate every resolution without a usable size. Keeping the
// codec/container families lets the user pick 4K AV1/VP9 or an alternative
// container when the compatibility-first H.264 pick tops out lower.
function videoChoices(rawFormats) {
  var formats = Array.isArray(rawFormats) ? rawFormats.slice(0, MAX_FORMATS) : []
  var usable = []
  for (var i = 0; i < formats.length; i++)
    if (isUsableVideo(formats[i])) usable.push(formats[i])
  var direct = []
  for (var j = 0; j < usable.length; j++)
    if (/^https?/i.test(String(usable[j].protocol || ""))) direct.push(usable[j])
  var pool = direct.length > 0 ? direct : usable

  var bestByFamily = {}
  for (var k = 0; k < pool.length; k++) {
    var f = pool[k]
    var height = Math.round(Number(f.height))
    var ext = cleanText(f.ext, 8).toLowerCase()
    var codec = codecLabel(f.vcodec)
    var family = height + "|" + ext + "|" + (codec || cleanText(f.vcodec, 16).toLowerCase())
    var previous = bestByFamily[family]
    if (!previous || formatScore(f) > formatScore(previous)) bestByFamily[family] = f
  }

  var picks = []
  for (var key in bestByFamily) picks.push(bestByFamily[key])
  picks.sort(function(a, b) {
    var heightDiff = Math.round(Number(b.height)) - Math.round(Number(a.height))
    if (heightDiff !== 0) return heightDiff
    var scoreDiff = formatScore(b) - formatScore(a)
    if (scoreDiff !== 0) return scoreDiff
    return String(a.format_id).localeCompare(String(b.format_id))
  })

  var choices = []
  for (var m = 0; m < picks.length && choices.length < MAX_CHOICES; m++) {
    var chosen = picks[m]
    var chosenHeight = Math.round(Number(chosen.height))
    var fps = Math.round(Number(chosen.fps) || 0)
    var chosenCodec = codecLabel(chosen.vcodec)
    choices.push({
      height: chosenHeight,
      label: chosenHeight + "p" + (chosenCodec !== "" ? " " + chosenCodec : ""),
      formatId: String(chosen.format_id),
      ext: cleanText(chosen.ext, 8),
      fps: fps > 0 && fps < 1000 ? fps : 0,
      codec: chosenCodec,
      needsAudio: !hasAudio(chosen),
      sizeBytes: estimateSize(chosen)
    })
  }
  return choices
}

function normalizeImageUrl(value) {
  var url = String(value === undefined || value === null ? "" : value).trim()
  if (url.length === 0 || url.length > 4096) return ""
  if (/[\s\u0000-\u001f\u007f]/.test(url)) return ""
  if (!/^https?:\/\/[^\/?#\s]+/i.test(url)) return ""
  return url
}

// yt-dlp exposes one chosen thumbnail plus a list of sized candidates. Use
// the chosen URL when it is a safe http(s) link; otherwise pick the listed
// size closest to 640px wide (a small preview should not fetch a 4K image).
function pickThumbnail(data) {
  if (!data || typeof data !== "object") return ""
  var direct = normalizeImageUrl(data.thumbnail)
  if (direct !== "") return direct
  var list = Array.isArray(data.thumbnails) ? data.thumbnails.slice(0, 100) : []
  var best = ""
  var bestDistance = Infinity
  for (var i = 0; i < list.length; i++) {
    var item = list[i]
    if (!item || typeof item !== "object") continue
    var url = normalizeImageUrl(item.url)
    if (url === "") continue
    var width = Number(item.width)
    if (!isFinite(width) || width <= 0) {
      var height = Number(item.height)
      width = isFinite(height) && height > 0 ? height * 16 / 9 : 0
    }
    var distance = width > 0 ? Math.abs(width - 640) : 10000
    if (best === "" || distance < bestDistance) {
      best = url
      bestDistance = distance
    }
  }
  return best
}

// Simple case-insensitive filter for the Quality list. Every whitespace-
// separated token must appear somewhere in the row's label, container,
// codec or frame rate, so "1080 mp4", "vp9" and "60fps" all work.
function filterChoices(choices, query) {
  var list = Array.isArray(choices) ? choices : []
  var text = String(query === undefined || query === null ? "" : query).trim().toLowerCase()
  if (text === "") return list.slice()
  var tokens = text.split(/\s+/)
  var out = []
  for (var i = 0; i < list.length; i++) {
    var c = list[i]
    if (!c) continue
    var height = Number(c.height)
    var haystack = [
      String(c.label || ""),
      String(c.ext || ""),
      String(c.codec || ""),
      height > 0 ? height + "p" : "",
      height === 2160 ? "4k" : "",
      height === 1440 ? "2k" : "",
      Number(c.fps) > 0 ? c.fps + "fps " + c.fps + " fps" : ""
    ].join(" ").toLowerCase()
    var match = true
    for (var j = 0; j < tokens.length; j++) {
      if (tokens[j] !== "" && haystack.indexOf(tokens[j]) < 0) {
        match = false
        break
      }
    }
    if (match) out.push(c)
  }
  return out
}

function playlistEntryUrl(entry) {
  if (!entry || typeof entry !== "object") return ""
  return normalizeUrl(entry.webpage_url) || normalizeUrl(entry.url) || normalizeUrl(entry.original_url)
}

function parsePlaylistEntries(rawEntries) {
  var entries = []
  if (!Array.isArray(rawEntries)) return entries
  for (var i = 0; i < rawEntries.length && entries.length < MAX_PLAYLIST_ENTRIES; i++) {
    var item = rawEntries[i]
    if (!item || typeof item !== "object") continue
    var title = cleanText(item.title, 160) || cleanText(item.id, 64) || "#" + (i + 1)
    var duration = Number(item.duration)
    if (!isFinite(duration) || duration <= 0) duration = 0
    entries.push({
      index: i + 1,
      title: title,
      uploader: cleanText(item.uploader || item.channel, 80),
      duration: duration,
      url: playlistEntryUrl(item),
      thumbnail: normalizeImageUrl(item.thumbnail)
    })
  }
  return entries
}

function parseInfo(raw) {
  var text = String(raw || "")
  if (text.length > MAX_INFO_CHARS) return { ok: false, code: "tooLarge" }
  var data
  try {
    data = JSON.parse(text)
  } catch (e) {
    return { ok: false, code: "badJson" }
  }
  if (!data || typeof data !== "object" || Array.isArray(data)) return { ok: false, code: "badJson" }

  if (data._type === "playlist" && Array.isArray(data.entries)) {
    var entries = parsePlaylistEntries(data.entries)
    if (entries.length === 0) return { ok: false, code: "emptyPlaylist" }

    // A playlist wrapper with a single entry is just that video. Its flat
    // entry may not carry formats, so choices can legitimately be empty.
    if (entries.length === 1) {
      var only = data.entries[0] && typeof data.entries[0] === "object" ? data.entries[0] : {}
      var one = entries[0]
      var oneTitle = one.title || cleanText(data.title, 160) || cleanText(data.id, 64)
      var oneDuration = one.duration > 0 ? one.duration : Number(only.duration)
      if (!isFinite(oneDuration) || oneDuration <= 0) oneDuration = 0
      return {
        ok: true,
        isPlaylist: false,
        title: oneTitle,
        uploader: one.uploader || cleanText(data.uploader || data.channel, 80),
        duration: oneDuration,
        thumbnail: one.thumbnail || pickThumbnail(data),
        choices: videoChoices(only.formats)
      }
    }

    var rawCount = Number(data.entries_total)
    var declared = Number(data.playlist_count)
    var total = Math.max(isFinite(rawCount) && rawCount > 0 ? Math.round(rawCount) : 0,
                         isFinite(declared) && declared > 0 ? Math.round(declared) : 0,
                         entries.length)
    var playlistTitle = cleanText(data.title, 160) || cleanText(data.id, 64) || entries[0].title
    var playlistUploader = cleanText(data.uploader || data.channel, 80) || entries[0].uploader
    return {
      ok: true,
      isPlaylist: true,
      title: playlistTitle,
      uploader: playlistUploader,
      duration: 0,
      thumbnail: pickThumbnail(data) || entries[0].thumbnail,
      choices: [],
      playlistCount: total,
      entriesTruncated: total > entries.length,
      entries: entries
    }
  }

  var title = cleanText(data.title, 160)
  if (!title) title = cleanText(data.id, 64)
  var duration = Number(data.duration)
  if (!isFinite(duration) || duration <= 0) duration = 0
  return {
    ok: true,
    isPlaylist: false,
    title: title,
    uploader: cleanText(data.uploader || data.channel, 80),
    duration: duration,
    thumbnail: pickThumbnail(data),
    choices: videoChoices(data.formats)
  }
}

function pad2(n) {
  return (n < 10 ? "0" : "") + n
}

function formatDuration(seconds) {
  var total = Math.round(Number(seconds) || 0)
  if (total < 0) total = 0
  var h = Math.floor(total / 3600)
  var m = Math.floor((total % 3600) / 60)
  var s = total % 60
  if (h > 0) return h + ":" + pad2(m) + ":" + pad2(s)
  return m + ":" + pad2(s)
}

// formatNumber is Commons.I18n.formatNumber, passed in so this file stays
// free of QML imports; tests can leave it out.
function formatSize(bytes, formatNumber) {
  var n = Number(bytes)
  if (!isFinite(n) || n <= 0) return ""
  var units = ["B", "KB", "MB", "GB", "TB"]
  var unit = 0
  while (n >= 1024 && unit < units.length - 1) {
    n /= 1024
    unit++
  }
  var decimals = unit === 0 ? 0 : (n >= 100 ? 0 : 1)
  var rounded = Number(n.toFixed(decimals))
  var shown = typeof formatNumber === "function" ? formatNumber(rounded, decimals) : n.toFixed(decimals)
  return shown + " " + units[unit]
}

// Accepts plain seconds ("90", "90.5"), mm:ss and hh:mm:ss. An empty field
// is valid and means "not given".
function parseTime(value) {
  var text = String(value === undefined || value === null ? "" : value).trim()
  if (text === "") return { ok: true, seconds: null }
  if (text.length > 16) return { ok: false }
  var parts = text.split(":")
  if (parts.length > 3) return { ok: false }
  for (var i = 0; i < parts.length - 1; i++)
    if (!/^\d{1,4}$/.test(parts[i])) return { ok: false }
  if (!/^\d{1,4}(\.\d{1,3})?$/.test(parts[parts.length - 1])) return { ok: false }
  if (Number(parts[parts.length - 1]) >= 60 && parts.length > 1) return { ok: false }
  if (parts.length === 3 && Number(parts[1]) >= 60) return { ok: false }
  var total = 0
  for (var j = 0; j < parts.length; j++) total = total * 60 + Number(parts[j])
  if (!isFinite(total) || total < 0 || total > 1000 * 3600) return { ok: false }
  return { ok: true, seconds: Math.round(total * 1000) / 1000 }
}

function hms(seconds) {
  var total = Math.max(0, Number(seconds) || 0)
  var whole = Math.floor(total)
  var millis = Math.round((total - whole) * 1000)
  if (millis === 1000) {
    whole += 1
    millis = 0
  }
  var out = pad2(Math.floor(whole / 3600)) + ":" + pad2(Math.floor((whole % 3600) / 60)) + ":" + pad2(whole % 60)
  if (millis > 0) out += "." + ("00" + millis).slice(-3)
  return out
}

function buildSection(startText, endText, duration) {
  var start = parseTime(startText)
  if (!start.ok) return { ok: false, code: "startTime" }
  var end = parseTime(endText)
  if (!end.ok) return { ok: false, code: "endTime" }
  var s = start.seconds
  var e = end.seconds
  if (s === null && e === null) return { ok: true, section: "" }
  if (s !== null && e !== null && e <= s) return { ok: false, code: "range" }

  var total = Number(duration)
  if (isFinite(total) && total > 0) {
    if (s !== null && s >= total) return { ok: false, code: "beyond" }
    if (e !== null && e > total) e = total
    if (s !== null && e !== null && e <= s) return { ok: false, code: "range" }
  }
  return { ok: true, section: "*" + (s !== null ? hms(s) : "") + "-" + (e !== null ? hms(e) : "") }
}

// Fixed shell helpers. User input is only ever passed as positional
// arguments after the script, never interpolated into the script text.
// The scan wrapper stops after a total deadline, runs yt-dlp's JSON through
// a fixed filter that drops bulk fields (like automatic captions) and keeps
// only what the panel uses, then passes at most MAX_INFO_CHARS + 1 bytes of
// stdout (plus a capped stderr) to QML. The helper's input is bounded too,
// so the QML process never buffers an unbounded response.
var MAX_SCAN_INPUT_BYTES = 32 * 1024 * 1024
var SCAN_FILTER = [
  "import json,sys",
  "MAX_INPUT=" + MAX_SCAN_INPUT_BYTES,
  "raw=sys.stdin.buffer.read(MAX_INPUT+1)",
  "if len(raw)>MAX_INPUT:",
  "  sys.stderr.write('metadata too large\\n')",
  "  sys.exit(2)",
  "top=('_type','id','title','uploader','channel','duration','thumbnail','thumbnails','formats','playlist_count','webpage_url','url','original_url')",
  "ef=('_type','ie_key','id','url','webpage_url','original_url','title','uploader','channel','duration','thumbnail')",
  "ft=('format_id','format_note','ext','vcodec','acodec','height','width','fps','protocol','has_drm','filesize','filesize_approx','tbr','abr','vbr','video_ext','audio_ext')",
  "def slim_entry(d):",
  "  if not isinstance(d,dict): return None",
  "  o={k:d[k] for k in ef if k in d}",
  "  if isinstance(o.get('thumbnail'),str): o['thumbnail']=o['thumbnail'][:4096]",
  "  else: o.pop('thumbnail',None)",
  "  return o",
  "def slim(d):",
  "  if not isinstance(d,dict): return None",
  "  o={k:d[k] for k in top if k in d}",
  "  if isinstance(o.get('thumbnail'),str): o['thumbnail']=o['thumbnail'][:4096]",
  "  else: o.pop('thumbnail',None)",
  "  ts=o.get('thumbnails')",
  "  o['thumbnails']=[{k:t.get(k) for k in ('url','width','height') if k in t} for t in ts[:100] if isinstance(t,dict)] if isinstance(ts,list) else []",
  "  fs=o.get('formats')",
  "  o['formats']=[{k:f.get(k) for k in ft if k in f} for f in fs[:500] if isinstance(f,dict)] if isinstance(fs,list) else []",
  "  es=d.get('entries')",
  "  if isinstance(es,list):",
  "    o['entries_total']=len(es)",
  "    o['entries']=[e for e in (slim_entry(x) for x in es[:" + MAX_PLAYLIST_ENTRIES + "]) if e is not None]",
  "  else: o.pop('entries',None)",
  "  return o",
  "try: out=slim(json.loads(raw))",
  "except Exception: sys.exit(2)",
  "if out is None: sys.exit(2)",
  "try: json.dump(out,sys.stdout,separators=(',',':'),ensure_ascii=False)",
  "except BrokenPipeError: sys.exit(0)"
].join("\n")
var SCAN_WRAPPER = [
  "exec 3>&2",
  "limit=$1",
  "deadline=$2",
  "errLimit=$3",
  "filter=$4",
  "shift 4",
  "timeout --kill-after=" + SCAN_KILL_AFTER_SECONDS + " \"$deadline\" \"$@\" 2> >(head -c \"$errLimit\" >&3) | python3 -c \"$filter\" 2> >(head -c \"$errLimit\" >&3) | head -c $((limit + 1))",
  "status=${PIPESTATUS[0]}",
  "exit $status"
].join("\n")

// The download supervisor runs yt-dlp in its own process group so a cancel
// reaches ffmpeg and any other children too. It forwards TERM, waits up to
// three seconds, then KILLs the group before exiting. Every job gets a private
// staging folder on the destination filesystem: yt-dlp writes temporary,
// intermediate and final files there, a watcher enforces the 8 GB on-disk
// budget and wall-clock deadline while it runs, and only a successful job
// whose complete output fits is moved into the destination.
var SUPERVISOR_WRAPPER = [
  "exec 3>&2",
  "deadline=$1",
  "maxBytes=$2",
  "errLimit=$3",
  "tmpBase=$4",
  "shift 4",
  "child=0",
  "watch=0",
  "tmp=\"\"",
  "stop_group() {",
  "  trap '' TERM INT HUP USR1 USR2",
  "  if [ \"$watch\" -gt 0 ]; then",
  "    kill \"$watch\" 2>/dev/null || true",
  "    wait \"$watch\" 2>/dev/null || true",
  "  fi",
  "  if [ \"$child\" -gt 0 ]; then",
  "    kill -TERM -- \"-$child\" 2>/dev/null || true",
  "    n=0",
  "    while kill -0 -- \"-$child\" 2>/dev/null && [ \"$n\" -lt 6 ]; do",
  "      sleep 0.5",
  "      n=$((n + 1))",
  "    done",
  "    kill -KILL -- \"-$child\" 2>/dev/null || true",
  "    wait \"$child\" 2>/dev/null || true",
  "  fi",
  "}",
  "on_stop() { stop_group; exit 143; }",
  "on_deadline() { stop_group; printf 'ERROR: download wall-clock limit exceeded\\n' >&3; exit " + DOWNLOAD_TIMEOUT_EXIT + "; }",
  "on_budget() { stop_group; printf 'ERROR: download exceeded the on-disk size limit\\n' >&3; exit " + DOWNLOAD_BUDGET_EXIT + "; }",
  "cleanup() {",
  "  if [ \"$watch\" -gt 0 ]; then kill \"$watch\" 2>/dev/null || true; fi",
  "  if [ -n \"$tmp\" ]; then rm -rf -- \"$tmp\" 2>/dev/null || true; fi",
  "}",
  "trap on_stop TERM INT HUP",
  "trap on_deadline USR1",
  "trap on_budget USR2",
  "trap cleanup EXIT",
  "mkdir -p -- \"$tmpBase\" 2>/dev/null || true",
  "tmp=$(mktemp -d -- \"$tmpBase/.grab-tmp-XXXXXX\") || { printf 'ERROR: cannot create a temporary download folder\\n' >&3; exit 1; }",
  "args=(\"$@\")",
  "for i in \"${!args[@]}\"; do",
  "  if [ \"${args[$i]}\" = \"" + DOWNLOAD_HOME_PLACEHOLDER + "\" ]; then args[$i]=\"$tmp\"; fi",
  "  if [ \"${args[$i]}\" = \"temp:" + DOWNLOAD_TMP_PLACEHOLDER + "\" ]; then args[$i]=\"temp:$tmp\"; fi",
  "done",
  "setsid \"${args[@]}\" 2> >(head -c \"$errLimit\" >&3) &",
  "child=$!",
  "parent=$$",
  "(",
  "  start=$(date +%s%N)",
  "  while kill -0 \"$parent\" 2>/dev/null; do",
  "    now=$(date +%s%N)",
  "    if [ $(((now - start) / 1000000)) -ge $((deadline * 1000)) ]; then",
  "      kill -USR1 \"$parent\" 2>/dev/null || true",
  "      break",
  "    fi",
  "    usage=$(du -sb -- \"$tmp\" 2>/dev/null | cut -f1)",
  "    if [ \"${usage:-0}\" -gt \"$maxBytes\" ]; then",
  "      kill -USR2 \"$parent\" 2>/dev/null || true",
  "      break",
  "    fi",
  "    sleep 0.2",
  "  done",
  ") >/dev/null 2>&1 &",
  "watch=$!",
  "wait \"$child\"",
  "status=$?",
  "if [ \"$watch\" -gt 0 ]; then",
  "  kill \"$watch\" 2>/dev/null || true",
  "  wait \"$watch\" 2>/dev/null || true",
  "fi",
  "if [ \"$status\" -eq 0 ]; then",
  "  usage=$(du -sb -- \"$tmp\" 2>/dev/null | cut -f1)",
  "  if [ \"${usage:-0}\" -gt \"$maxBytes\" ]; then",
  "    printf 'ERROR: download exceeded the on-disk size limit\\n' >&3",
  "    exit " + DOWNLOAD_BUDGET_EXIT,
  "  fi",
  "  publish() {",
  "    local src=\"$1\" name=\"${1##*/}\" stem=\"\" ext=\"\" n=0 candidate=\"\" dest=\"\"",
  "    stem=\"$name\"",
  "    case \"$name\" in ?*.*) stem=\"${name%.*}\"; ext=\".${name##*.}\" ;; esac",
  "    while :; do",
  "      if [ \"$n\" -eq 0 ]; then candidate=\"$name\"; else candidate=\"$stem ($n)$ext\"; fi",
  "      dest=\"$tmpBase/$candidate\"",
  "      if [ ! -e \"$dest\" ] && [ ! -L \"$dest\" ]; then",
  "        # -n is atomic no-clobber: never replace a file that appeared meanwhile.",
  "        mv -n -- \"$src\" \"$dest\" 2>/dev/null || true",
  "        if [ ! -e \"$src\" ] && [ ! -L \"$src\" ]; then",
  "          printf '%s' \"$dest\"",
  "          return 0",
  "        fi",
  "        if [ ! -e \"$dest\" ] && [ ! -L \"$dest\" ]; then",
  "          return 1",
  "        fi",
  "      fi",
  "      n=$((n + 1))",
  "    done",
  "  }",
  "  shopt -s nullglob",
  "  moved=0",
  "  largest=\"\"",
  "  largestSize=0",
  "  for f in \"$tmp\"/*; do",
  "    [ -f \"$f\" ] || continue",
  "    name=${f##*/}",
  "    case \"$name\" in *.part|*.ytdl) continue ;; esac",
  "    published=$(publish \"$f\") || { printf 'ERROR: could not save the downloaded file\\n' >&3; exit 1; }",
  "    size=$(stat -c %s -- \"$published\" 2>/dev/null || echo 0)",
  "    if [ \"$size\" -gt \"$largestSize\" ]; then largest=\"$published\"; largestSize=$size; fi",
  "    moved=$((moved + 1))",
  "  done",
  "  if [ \"$moved\" -gt 0 ] && [ -n \"$largest\" ]; then",
  "    printf '" + FILE_MARKER + "%s\\n' \"$largest\"",
  "  fi",
  "fi",
  "exit $status"
].join("\n")

function wrapScan(rawArgs) {
  return ["bash", "-c", SCAN_WRAPPER, "grab-scan",
          String(MAX_INFO_CHARS), String(SCAN_TIMEOUT_SECONDS), String(MAX_ERROR_CHARS), SCAN_FILTER].concat(rawArgs)
}

function wrapDownload(rawArgs, dir) {
  return ["bash", "-c", SUPERVISOR_WRAPPER, "grab-run",
          String(MAX_DOWNLOAD_SECONDS), String(MAX_DOWNLOAD_BYTES),
          String(MAX_ERROR_CHARS), dir].concat(rawArgs)
}

function isTimeoutExit(code) {
  return code === 124 || code === 137
}

// A watch link copied while watching a video inside a playlist
// (youtube.com/watch?v=…&list=… or youtu.be/…?list=…) still points at that
// one video. Treat it as a single video so the link keeps its old behavior;
// copying the playlist URL itself (playlist?list=…) scans the playlist.
function isVideoLink(url) {
  var text = String(url || "")
  var watch = text.match(/^https?:\/\/(?:[^\/?#]+\.)?youtube\.com\/watch\?([^#]*)/i)
  if (watch) {
    var query = watch[1]
    return /(?:^|&)v=[^&#]+/.test(query)
  }
  return /^https?:\/\/(?:[^\/?#]+\.)?youtu\.be\/[^\/?#]+/i.test(text)
}

function buildScanArgs(url) {
  var clean = normalizeUrl(url)
  if (!clean) return { ok: false, code: "url" }
  // --flat-playlist keeps a playlist to one lightweight JSON listing; a
  // single video URL still comes back with its full format list.
  var rawArgs = isVideoLink(clean)
    ? ["yt-dlp", "--no-playlist", "--playlist-items", "1", "--no-warnings", "--no-colors",
       "--socket-timeout", "15", "-J", "--", clean]
    : ["yt-dlp", "--flat-playlist", "--yes-playlist", "--no-warnings", "--no-colors",
       "--socket-timeout", "15", "-J", "--", clean]
  return { ok: true, args: wrapScan(rawArgs), rawArgs: rawArgs }
}

function buildDownloadArgs(opts) {
  var o = opts || {}
  var url = normalizeUrl(o.url)
  if (!url) return { ok: false, code: "url" }
  var dir = normalizeDir(o.dir, o.home)
  if (!dir) return { ok: false, code: "dir" }

  var section = buildSection(o.start, o.end, o.duration)
  if (!section.ok) return section

  var knownDuration = Number(o.duration)
  if (isFinite(knownDuration) && knownDuration > MAX_DURATION_SECONDS)
    return { ok: false, code: "tooLong" }

  var playlistItem = 0
  if (o.playlistItem !== undefined && o.playlistItem !== null && o.playlistItem !== "") {
    playlistItem = Number(o.playlistItem)
    if (!isFinite(playlistItem) || Math.floor(playlistItem) !== playlistItem
        || playlistItem < 1 || playlistItem > 100000)
      return { ok: false, code: "playlistItem" }
  }
  var usePlaylistItem = playlistItem > 0
  var mode = String(o.mode || "best")
  var args = ["yt-dlp", usePlaylistItem ? "--yes-playlist" : "--no-playlist",
              "--playlist-items", usePlaylistItem ? String(playlistItem) : "1",
              "--no-warnings", "--no-colors",
              "--no-quiet", "--newline", "--progress", "--no-simulate", "--socket-timeout", "15",
              "--max-filesize", MAX_DOWNLOAD_SIZE,
              "--match-filters", "!is_live & duration <=? " + MAX_DURATION_SECONDS,
              "--progress-template", PROGRESS_TEMPLATE,
              "--paths", "temp:" + DOWNLOAD_TMP_PLACEHOLDER,
              "-P", DOWNLOAD_HOME_PLACEHOLDER,
              "-o", "%(title)s [%(id)s].%(ext)s"]

  if (mode === "best") {
    // Prefer H.264 video with AAC audio (an MP4 every player decodes) over
    // yt-dlp's default pick, which is often AV1 and plays black in many
    // players. Higher-resolution VP9, then anything, are the fallbacks.
    args.push("-f", BEST_SELECTOR)
  } else if (mode === "audio") {
    args.push("-f", "bestaudio/best", "-x", "--audio-format", "mp3", "--audio-quality", "0")
  } else if (mode === "quality") {
    var id = String(o.formatId || "")
    if (!validFormatId(id)) return { ok: false, code: "format" }
    args.push("-f", o.needsAudio ? id + "+bestaudio[acodec^=mp4a]/" + id + "+bestaudio/" + id : id)
  } else {
    return { ok: false, code: "mode" }
  }

  if (o.subtitles === true && mode !== "audio") {
    // English subtitles: manual or auto-generated, converted to SRT and
    // embedded in the container; a sidecar is kept when embedding is not
    // possible.
    args.push("--write-subs", "--write-auto-subs", "--sub-langs", "en.*,en",
              "--convert-subs", "srt", "--embed-subs")
  }
  if (o.sponsorblock === true)
    args.push("--sponsorblock-remove", "sponsor")

  if (section.section !== "") args.push("--download-sections", section.section, "--force-keyframes-at-cuts")
  args.push("--", url)
  return { ok: true, args: wrapDownload(args, dir), rawArgs: args, section: section.section, dir: dir }
}

function parseProgress(line) {
  var text = String(line || "").trim()
  if (text.indexOf("GRAB|") !== 0) return null
  var parts = text.split("|")
  if (parts.length < 7) return null

  function numberOrNull(raw) {
    var value = String(raw === undefined ? "" : raw).replace(/%/g, "").trim()
    if (value === "") return null
    var n = Number(value)
    return isFinite(n) ? n : null
  }

  var percent = numberOrNull(parts[1])
  var downloaded = numberOrNull(parts[2])
  var total = numberOrNull(parts[3])
  var estimate = numberOrNull(parts[4])
  var speed = numberOrNull(parts[5])
  var eta = numberOrNull(parts[6])
  if (total === null) total = estimate
  if (percent === null && downloaded !== null && total !== null && total > 0)
    percent = downloaded / total * 100
  if (percent === null) percent = 0
  if (percent < 0) percent = 0
  if (percent > 100) percent = 100
  return { percent: percent, downloaded: downloaded, total: total, speed: speed, eta: eta }
}

function parseFile(line) {
  var text = String(line || "").trim()
  if (text.indexOf(FILE_MARKER) !== 0) return ""
  var path = text.slice(FILE_MARKER.length).trim()
  if (path.length === 0 || path.length > 4096) return ""
  if (/[\u0000-\u001f\u007f]/.test(path)) return ""
  return path
}

function isUnsupportedUrlError(detail) {
  return /^(?:ERROR:\s*)?unsupported url\b/i.test(String(detail || "").trim())
}

// Turns the most common yt-dlp failures into short, friendly codes so the
// panel can explain them instead of dumping raw stderr.
function classifyYtdlpError(detail) {
  var text = String(detail || "")
  if (isUnsupportedUrlError(text)) return "unsupported"
  if (/private video|this video is private/i.test(text)) return "private"
  if (/sign in to confirm|login required|requires authentication|use --cookies|cookies-from-browser|members-only|join this channel/i.test(text))
    return "signIn"
  if (/not available in your country|not available in your region|geo.?restrict/i.test(text))
    return "geo"
  if (/too many requests|http error 429|rate.?limit/i.test(text)) return "rateLimit"
  if (/requested format is not available|format .* is not available/i.test(text))
    return "formatUnavailable"
  if (/file is larger than max-filesize/i.test(text)) return "tooBig"
  if (/does not pass filter/i.test(text)) return "tooLong"
  if (/download exceeded the on-disk size limit/i.test(text)) return "tooBig"
  if (/download wall-clock limit exceeded/i.test(text)) return "downloadTimeout"
  if (/metadata too large/i.test(text)) return "tooLarge"
  if (/video unavailable|has been removed|does not exist|no longer available|this video is unavailable/i.test(text))
    return "unavailable"
  if (/unable to download webpage|failed to establish a new connection|timed out|network is unreachable|temporary failure in name resolution|connection refused/i.test(text))
    return "network"
  return ""
}

// Builds a file:// URL without going through a shell, encoding separators
// and special characters so paths with spaces, # or brackets open reliably.
function pathToFileUrl(path) {
  var text = String(path === undefined || path === null ? "" : path)
  if (text === "" || text.charAt(0) !== "/" || text.length > 4096) return ""
  if (/[\u0000-\u001f\u007f]/.test(text)) return ""
  var parts = text.split("/")
  for (var i = 0; i < parts.length; i++) parts[i] = encodeURIComponent(parts[i])
  return "file://" + parts.join("/")
}

function cleanError(stderr) {
  var text = String(stderr || "").replace(/\u001b\[[0-9;]*[A-Za-z]/g, "")
  var lines = text.split(/\r?\n/).map(function(line) { return line.trim() })
    .filter(function(line) { return line.length > 0 })
  if (lines.length === 0) return ""
  var message = ""
  for (var i = lines.length - 1; i >= 0; i--) {
    if (/^ERROR:/i.test(lines[i])) {
      message = lines[i].replace(/^ERROR:\s*/i, "")
      break
    }
  }
  if (!message) message = lines[lines.length - 1]
  return cleanText(message, 240)
}
