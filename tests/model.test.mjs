// Run with: node tests/model.test.mjs
import assert from "node:assert/strict"
import { readFileSync, writeFileSync, mkdtempSync, readdirSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { spawnSync } from "node:child_process"

const source = readFileSync(new URL("../Model.js", import.meta.url), "utf8")
// Evaluate in this realm so the returned objects and arrays compare directly.
const Model = new Function(source.replace(/^\.pragma library\s*$/m, "") + "\n;return ({normalizeUrl, looksLikeUrl, normalizeDir, parseFolderQuery, buildFolderListArgs, folderSuggestions, parseInfo, pickThumbnail, videoChoices, filterChoices, formatDuration, formatSize, parseTime, buildSection, buildScanArgs, buildDownloadArgs, parseProgress, parseFile, cleanError, isUnsupportedUrlError, classifyYtdlpError, pathToFileUrl, validFormatId, isTimeoutExit, PROGRESS_TEMPLATE, BEST_SELECTOR, MAX_INFO_CHARS, MAX_ERROR_CHARS, MAX_PLAYLIST_ENTRIES, SCAN_TIMEOUT_SECONDS, MAX_DOWNLOAD_BYTES, MAX_DOWNLOAD_SIZE, MAX_DURATION_SECONDS, MAX_DOWNLOAD_SECONDS, DOWNLOAD_HOME_PLACEHOLDER, DOWNLOAD_TMP_PLACEHOLDER, DOWNLOAD_TIMEOUT_EXIT, DOWNLOAD_BUDGET_EXIT, MAX_SCAN_INPUT_BYTES, SCAN_FILTER, SCAN_WRAPPER, SUPERVISOR_WRAPPER})")()

let passed = 0
function test(name, fn) {
  try {
    fn()
    passed++
  } catch (error) {
    console.error("FAIL: " + name)
    throw error
  }
}

test("normalizeUrl accepts http(s) and rejects anything that is not one", () => {
  assert.equal(Model.normalizeUrl("  https://example.com/watch?v=abc  "), "https://example.com/watch?v=abc")
  assert.equal(Model.normalizeUrl("http://example.com/a"), "http://example.com/a")
  assert.equal(Model.normalizeUrl(""), "")
  assert.equal(Model.normalizeUrl("--dump-config"), "")
  assert.equal(Model.normalizeUrl("file:///etc/passwd"), "")
  assert.equal(Model.normalizeUrl("javascript:alert(1)"), "")
  assert.equal(Model.normalizeUrl("https://example.com/a b"), "")
  assert.equal(Model.normalizeUrl("https://"), "")
  assert.equal(Model.normalizeUrl("https://example.com/" + "a".repeat(2100)), "")
  assert.equal(Model.looksLikeUrl("https://example.com/x"), true)
  assert.equal(Model.looksLikeUrl("not a link"), false)
})

test("normalizeDir expands the home shortcut and rejects relative paths", () => {
  assert.equal(Model.normalizeDir("~/Videos/", "/home/u"), "/home/u/Videos")
  assert.equal(Model.normalizeDir("~", "/home/u"), "/home/u")
  assert.equal(Model.normalizeDir("/tmp//a/", "/home/u"), "/tmp/a")
  assert.equal(Model.normalizeDir("", "/home/u"), "")
  assert.equal(Model.normalizeDir("Videos", "/home/u"), "")
  assert.equal(Model.normalizeDir("/tmp/a\nb", "/home/u"), "")
  assert.equal(Model.normalizeDir("/" + "a".repeat(2000), "/home/u"), "")
})

test("parseInfo reads title, duration and one choice per resolution", () => {
  const info = {
    title: "  A <b>video</b>\nwith   spaces  ",
    uploader: "Someone",
    duration: 213.4,
    thumbnail: "https://example.com/thumb.jpg",
    formats: [
      { format_id: "sb0", ext: "mhtml", vcodec: "none", acodec: "none", height: 180, format_note: "storyboard" },
      { format_id: "140", ext: "m4a", vcodec: "none", acodec: "mp4a.40.2", resolution: "audio only" },
      // 1080p: an AV1 mp4 and an H.264 mp4; H.264 should win for compatibility.
      { format_id: "399", ext: "mp4", vcodec: "av01.0.08M.08", acodec: "none", height: 1080, fps: 30, tbr: 1142, filesize: 30415996, protocol: "https" },
      { format_id: "137", ext: "mp4", vcodec: "avc1.640028", acodec: "none", height: 1080, fps: 30, tbr: 3038, filesize: 80911999, protocol: "https" },
      // The same 1080p as an HLS manifest without a size must not replace the direct one.
      { format_id: "270", ext: "mp4", vcodec: "avc1.640028", acodec: "none", height: 1080, fps: 30, tbr: 4688, protocol: "m3u8_native" },
      // 720p: webm VP9 and mp4 H.264.
      { format_id: "247", ext: "webm", vcodec: "vp9", acodec: "none", height: 720, fps: 30, tbr: 664, filesize: 17686717, protocol: "https" },
      { format_id: "136", ext: "mp4", vcodec: "avc1.4D401F", acodec: "none", height: 720, fps: 30, tbr: 993, filesize: 26455880, protocol: "https" },
      // 360p with audio included.
      { format_id: "18", ext: "mp4", vcodec: "avc1.42001E", acodec: "mp4a.40.2", height: 360, fps: 30, tbr: 444, filesize: 11832459, protocol: "https" },
      // DRM and malformed ids are ignored.
      { format_id: "drm", ext: "mp4", vcodec: "avc1", acodec: "none", height: 4320, has_drm: true },
      { format_id: "bad id", ext: "mp4", vcodec: "avc1", acodec: "none", height: 144 }
    ]
  }
  const parsed = Model.parseInfo(JSON.stringify(info))
  assert.equal(parsed.ok, true)
  assert.equal(parsed.title, "A <b>video</b> with spaces")
  assert.equal(parsed.uploader, "Someone")
  assert.equal(parsed.duration, 213.4)
  assert.equal(parsed.thumbnail, "https://example.com/thumb.jpg")
  assert.deepEqual(parsed.choices.map(c => c.label), ["1080p H.264", "1080p AV1", "720p H.264", "720p VP9", "360p H.264"])
  assert.deepEqual(parsed.choices.map(c => c.formatId), ["137", "399", "136", "247", "18"])
  assert.equal(parsed.choices[0].needsAudio, true)
  assert.equal(parsed.choices[4].needsAudio, false)
  assert.equal(parsed.choices[0].sizeBytes, 80911999)
  assert.equal(parsed.choices[0].codec, "H.264")
  assert.equal(parsed.choices[3].codec, "VP9")
  assert.equal(parsed.choices[0].fps, 30)
})

test("parseInfo falls back to plain HTTP formats when there is no direct stream", () => {
  const choices = Model.videoChoices([
    { format_id: "a", ext: "mp4", vcodec: "avc1", acodec: "none", height: 720, tbr: 1000, protocol: "m3u8_native" },
    { format_id: "b", ext: "mp4", vcodec: "avc1", acodec: "none", height: 720, tbr: 2000, protocol: "m3u8_native" }
  ])
  assert.equal(choices.length, 1)
  assert.equal(choices[0].formatId, "b")
})

test("parseInfo unwraps a one-entry playlist and rejects bad input", () => {
  const info = { _type: "playlist", entries: [{ _type: "video", title: "One", duration: 10, formats: [] }] }
  const one = Model.parseInfo(JSON.stringify(info))
  assert.equal(one.title, "One")
  assert.equal(one.isPlaylist, false)
  assert.equal(one.duration, 10)
  assert.equal(Model.parseInfo("null").ok, false)
  assert.equal(Model.parseInfo("[]").ok, false)
  assert.equal(Model.parseInfo("not json").ok, false)
  assert.equal(Model.parseInfo("{" + " ".repeat(9 * 1024 * 1024) + "}").code, "tooLarge")
  assert.equal(Model.parseInfo(JSON.stringify({ id: "abc" })).title, "abc")
  assert.equal(Model.parseInfo(JSON.stringify({ title: "Long", formats: [] })).choices.length, 0)
  assert.deepEqual(Model.parseInfo(JSON.stringify({ _type: "playlist", entries: [] })), { ok: false, code: "emptyPlaylist" })
})

test("parseInfo reads playlist metadata and entries", () => {
  const raw = {
    _type: "playlist",
    id: "PL123",
    title: "Focus music",
    uploader: "Loops",
    thumbnail: "https://example.com/playlist.jpg",
    playlist_count: 4,
    entries: [
      { _type: "url", title: "One", duration: 61, url: "https://example.com/watch?v=1" },
      { _type: "url", id: "abc", title: "Two", duration: 120.5, webpage_url: "https://example.com/watch?v=2" },
      // A thumbnail-only entry should not break parsing; bad URLs are ignored.
      { _type: "url", title: "Three", url: "javascript:alert(1)", thumbnail: "https://example.com/t3.jpg" },
      null,
      { _type: "url", title: "  ", duration: -4, original_url: "https://example.com/watch?v=4" }
    ]
  }
  const parsed = Model.parseInfo(JSON.stringify(raw))
  assert.equal(parsed.ok, true)
  assert.equal(parsed.isPlaylist, true)
  assert.equal(parsed.title, "Focus music")
  assert.equal(parsed.uploader, "Loops")
  assert.equal(parsed.thumbnail, "https://example.com/playlist.jpg")
  assert.equal(parsed.playlistCount, 4)
  assert.equal(parsed.entriesTruncated, false)
  assert.equal(parsed.entries.length, 4)
  assert.deepEqual(parsed.entries.map(e => e.index), [1, 2, 3, 5])
  assert.deepEqual(parsed.entries.map(e => e.title), ["One", "Two", "Three", "#5"])
  assert.equal(parsed.entries[1].url, "https://example.com/watch?v=2")
  assert.equal(parsed.entries[2].url, "")
  assert.equal(parsed.entries[2].thumbnail, "https://example.com/t3.jpg")
  assert.equal(parsed.entries[3].url, "https://example.com/watch?v=4")
  assert.equal(parsed.entries[1].duration, 120.5)
  assert.equal(parsed.entries[3].duration, 0)

  const huge = {
    _type: "playlist",
    title: "Big",
    entries_total: Model.MAX_PLAYLIST_ENTRIES + 25,
    playlist_count: Model.MAX_PLAYLIST_ENTRIES + 25,
    entries: Array.from({ length: Model.MAX_PLAYLIST_ENTRIES + 25 }, (_, i) => ({
      title: "Item " + (i + 1), url: "https://example.com/v/" + (i + 1)
    }))
  }
  const capped = Model.parseInfo(JSON.stringify(huge))
  assert.equal(capped.entries.length, Model.MAX_PLAYLIST_ENTRIES)
  assert.equal(capped.playlistCount, Model.MAX_PLAYLIST_ENTRIES + 25)
  assert.equal(capped.entriesTruncated, true)
})

test("filterChoices matches resolution, codec, container and fps tokens", () => {
  const choices = [
    { height: 2160, label: "2160p AV1", ext: "mp4", codec: "AV1", fps: 60 },
    { height: 1080, label: "1080p H.264", ext: "mp4", codec: "H.264", fps: 60 },
    { height: 1080, label: "1080p VP9", ext: "webm", codec: "VP9", fps: 30 },
    { height: 480, label: "480p H.264", ext: "mp4", codec: "H.264", fps: 30 }
  ]
  assert.equal(Model.filterChoices(choices, "").length, 4)
  assert.equal(Model.filterChoices(choices, "  ").length, 4)
  assert.deepEqual(Model.filterChoices(choices, "1080").map(c => c.label), ["1080p H.264", "1080p VP9"])
  assert.deepEqual(Model.filterChoices(choices, "vp9").map(c => c.label), ["1080p VP9"])
  assert.deepEqual(Model.filterChoices(choices, "webm").map(c => c.label), ["1080p VP9"])
  assert.deepEqual(Model.filterChoices(choices, "1080 mp4").map(c => c.label), ["1080p H.264"])
  assert.deepEqual(Model.filterChoices(choices, "4k").map(c => c.label), ["2160p AV1"])
  assert.deepEqual(Model.filterChoices(choices, "60fps").map(c => c.label), ["2160p AV1", "1080p H.264"])
  assert.equal(Model.filterChoices(choices, "nope").length, 0)
  assert.equal(Model.filterChoices(null, "1080").length, 0)
})

test("pickThumbnail picks a safe http(s) preview from metadata", () => {
  assert.equal(Model.pickThumbnail({ thumbnail: "https://example.com/t.jpg" }), "https://example.com/t.jpg")
  assert.equal(Model.pickThumbnail({
    thumbnails: [
      { url: "https://example.com/120.jpg", width: 120 },
      { url: "https://example.com/640.jpg", width: 640 },
      { url: "https://example.com/1280.jpg", width: 1280 }
    ]
  }), "https://example.com/640.jpg")
  assert.equal(Model.pickThumbnail({
    thumbnail: "javascript:alert(1)",
    thumbnails: [{ url: "file:///etc/passwd" }, { url: "https://example.com/ok.jpg" }]
  }), "https://example.com/ok.jpg")
  assert.equal(Model.pickThumbnail({ thumbnail: "https://example.com/a b.jpg" }), "")
  assert.equal(Model.pickThumbnail({}), "")
})

test("formatDuration and formatSize", () => {
  assert.equal(Model.formatDuration(0), "0:00")
  assert.equal(Model.formatDuration(65), "1:05")
  assert.equal(Model.formatDuration(3661), "1:01:01")
  assert.equal(Model.formatDuration(-5), "0:00")
  assert.equal(Model.formatSize(0), "")
  assert.equal(Model.formatSize(900), "900 B")
  assert.equal(Model.formatSize(1536), "1.5 KB")
  assert.equal(Model.formatSize(80911999), "77.2 MB")
  assert.equal(Model.formatSize(80911999, (n, d) => n.toFixed(d).replace(".", ",")), "77,2 MB")
})

test("parseTime understands seconds, mm:ss and hh:mm:ss", () => {
  assert.deepEqual(Model.parseTime(""), { ok: true, seconds: null })
  assert.deepEqual(Model.parseTime("   "), { ok: true, seconds: null })
  assert.deepEqual(Model.parseTime("90"), { ok: true, seconds: 90 })
  assert.deepEqual(Model.parseTime("90.5"), { ok: true, seconds: 90.5 })
  assert.deepEqual(Model.parseTime("1:05"), { ok: true, seconds: 65 })
  assert.deepEqual(Model.parseTime("1:02:03"), { ok: true, seconds: 3723 })
  assert.deepEqual(Model.parseTime("1:02:03.5"), { ok: true, seconds: 3723.5 })
  assert.equal(Model.parseTime("1:60").ok, false)
  assert.equal(Model.parseTime("1:60:00").ok, false)
  assert.equal(Model.parseTime("1:2:3:4").ok, false)
  assert.equal(Model.parseTime("-5").ok, false)
  assert.equal(Model.parseTime("abc").ok, false)
  assert.equal(Model.parseTime("1.2:03").ok, false)
  assert.equal(Model.parseTime("1:2.3456").ok, false)
})

test("buildSection validates and formats a trim range", () => {
  assert.deepEqual(Model.buildSection("", "", 100), { ok: true, section: "" })
  assert.deepEqual(Model.buildSection("10", "", 100), { ok: true, section: "*00:00:10-" })
  assert.deepEqual(Model.buildSection("", "20", 100), { ok: true, section: "*-00:00:20" })
  assert.deepEqual(Model.buildSection("0:10", "1:00", 100), { ok: true, section: "*00:00:10-00:01:00" })
  assert.deepEqual(Model.buildSection("1:00", "0:10", 100), { ok: false, code: "range" })
  assert.deepEqual(Model.buildSection("100", "101", 100), { ok: false, code: "beyond" })
  assert.deepEqual(Model.buildSection("90", "200", 100), { ok: true, section: "*00:01:30-00:01:40" })
  assert.deepEqual(Model.buildSection("x", "", 100), { ok: false, code: "startTime" })
  assert.deepEqual(Model.buildSection("", "x", 100), { ok: false, code: "endTime" })
  // Without a known duration, only the order of the two ends is checked.
  assert.deepEqual(Model.buildSection("50", "500", 0), { ok: true, section: "*00:00:50-00:08:20" })
  assert.deepEqual(Model.buildSection("5.5", "6", 0), { ok: true, section: "*00:00:05.500-00:00:06" })
})

test("buildScanArgs keeps the URL behind -- and bounds time and output", () => {
  const result = Model.buildScanArgs("https://example.com/watch?v=a&list=b")
  assert.equal(result.ok, true)
  assert.equal(result.args[0], "bash")
  assert.equal(result.args[1], "-c")
  assert.equal(result.args[2], Model.SCAN_WRAPPER)
  assert.equal(result.args[3], "grab-scan")
  assert.equal(result.args[4], String(Model.MAX_INFO_CHARS))
  assert.equal(result.args[5], String(Model.SCAN_TIMEOUT_SECONDS))
  assert.equal(result.args[6], String(Model.MAX_ERROR_CHARS))
  assert.equal(result.args[7], Model.SCAN_FILTER)
  assert.deepEqual(result.args.slice(8), result.rawArgs)
  assert.deepEqual(result.rawArgs, [
    "yt-dlp", "--flat-playlist", "--yes-playlist", "--no-warnings", "--no-colors",
    "--socket-timeout", "15", "-J", "--", "https://example.com/watch?v=a&list=b"
  ])
  assert.ok(Model.SCAN_WRAPPER.includes("timeout --kill-after=2"))
  assert.ok(Model.SCAN_WRAPPER.includes("head -c $((limit + 1))"))
  assert.ok(Model.SCAN_FILTER.includes("MAX_INPUT=" + Model.MAX_SCAN_INPUT_BYTES))
  assert.equal(Model.isTimeoutExit(124), true)
  assert.equal(Model.isTimeoutExit(137), true)
  assert.equal(Model.isTimeoutExit(0), false)
  assert.equal(Model.isTimeoutExit(143), false)
  assert.deepEqual(Model.buildScanArgs("--version"), { ok: false, code: "url" })
})

test("buildScanArgs keeps YouTube video links single and playlist links flat", () => {
  for (const url of [
    "https://www.youtube.com/watch?v=abc&list=PL123",
    "https://m.youtube.com/watch?v=abc&list=PL123",
    "https://music.youtube.com/watch?v=abc&list=PL123",
    "https://youtu.be/abc?list=PL123"
  ]) {
    const single = Model.buildScanArgs(url)
    assert.equal(single.ok, true, url)
    assert.ok(single.rawArgs.includes("--no-playlist"), url)
    assert.deepEqual(single.rawArgs.slice(single.rawArgs.indexOf("--playlist-items"), single.rawArgs.indexOf("--playlist-items") + 2),
                     ["--playlist-items", "1"], url)
  }
  for (const url of [
    "https://www.youtube.com/playlist?list=PL123",
    "https://www.youtube.com/watch?list=PL123",
    "https://soundcloud.com/artist/sets/mix"
  ]) {
    const playlist = Model.buildScanArgs(url)
    assert.equal(playlist.ok, true, url)
    assert.ok(playlist.rawArgs.includes("--flat-playlist"), url)
    assert.ok(playlist.rawArgs.includes("--yes-playlist"), url)
    assert.ok(!playlist.rawArgs.includes("--no-playlist"), url)
  }
})

test("buildDownloadArgs builds best, audio and quality downloads", () => {
  const base = { url: "https://example.com/v", dir: "~/Videos", home: "/home/u", start: "", end: "", duration: 100 }

  const best = Model.buildDownloadArgs({ ...base, mode: "best" })
  assert.equal(best.ok, true)
  assert.equal(best.args[0], "bash")
  assert.equal(best.args[1], "-c")
  assert.equal(best.args[2], Model.SUPERVISOR_WRAPPER)
  assert.equal(best.args[3], "grab-run")
  assert.equal(best.args[4], String(Model.MAX_DOWNLOAD_SECONDS))
  assert.equal(best.args[5], String(Model.MAX_DOWNLOAD_BYTES))
  assert.equal(best.args[6], String(Model.MAX_ERROR_CHARS))
  assert.equal(best.args[7], "/home/u/Videos")
  assert.deepEqual(best.args.slice(8), best.rawArgs)
  assert.equal(best.rawArgs[0], "yt-dlp")
  assert.ok(best.rawArgs.includes("--no-playlist"))
  assert.equal(best.rawArgs[best.rawArgs.indexOf("--playlist-items") + 1], "1")
  assert.equal(best.rawArgs[best.rawArgs.length - 1], "https://example.com/v")
  assert.equal(best.rawArgs[best.rawArgs.length - 2], "--")
  assert.ok(best.rawArgs.includes("-P"))
  assert.equal(best.rawArgs[best.rawArgs.indexOf("-P") + 1], Model.DOWNLOAD_HOME_PLACEHOLDER)
  assert.ok(!best.rawArgs.includes("--print"))
  assert.equal(best.rawArgs[best.rawArgs.indexOf("-f") + 1], Model.BEST_SELECTOR)
  assert.ok(best.rawArgs.includes("--no-simulate"))
  assert.ok(best.rawArgs.includes("--no-quiet"))
  assert.ok(best.rawArgs.includes("--progress"))
  assert.ok(!best.rawArgs.includes("--download-sections"))
  assert.equal(best.rawArgs[best.rawArgs.indexOf("--paths") + 1], "temp:" + Model.DOWNLOAD_TMP_PLACEHOLDER)
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("setsid \"${args[@]}\""))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("kill -KILL -- \"-$child\""))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("mktemp -d"))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("du -sb"))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("kill -USR1"))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("kill -USR2"))
  assert.ok(Model.SUPERVISOR_WRAPPER.includes("GRABFILE|%s"))

  const audio = Model.buildDownloadArgs({ ...base, mode: "audio" })
  assert.equal(audio.ok, true)
  assert.equal(audio.rawArgs[audio.rawArgs.indexOf("-f") + 1], "bestaudio/best")
  assert.ok(audio.rawArgs.includes("-x"))
  assert.equal(audio.rawArgs[audio.rawArgs.indexOf("--audio-format") + 1], "mp3")
  assert.equal(audio.rawArgs[audio.rawArgs.indexOf("--audio-quality") + 1], "0")

  const quality = Model.buildDownloadArgs({ ...base, mode: "quality", formatId: "137", needsAudio: true })
  assert.equal(quality.ok, true)
  assert.equal(quality.rawArgs[quality.rawArgs.indexOf("-f") + 1], "137+bestaudio[acodec^=mp4a]/137+bestaudio/137")
  const progressive = Model.buildDownloadArgs({ ...base, mode: "quality", formatId: "18", needsAudio: false })
  assert.equal(progressive.rawArgs[progressive.rawArgs.indexOf("-f") + 1], "18")
  assert.equal(Model.buildDownloadArgs({ ...base, mode: "quality", formatId: "137; rm -rf /", needsAudio: true }).code, "format")
  assert.equal(Model.buildDownloadArgs({ ...base, mode: "quality", formatId: "", needsAudio: true }).code, "format")
})

test("buildDownloadArgs enforces size and duration limits", () => {
  const base = { url: "https://example.com/v", dir: "/tmp", mode: "best", duration: 100 }
  const result = Model.buildDownloadArgs(base)
  assert.equal(result.ok, true)
  assert.equal(result.rawArgs[result.rawArgs.indexOf("--max-filesize") + 1], Model.MAX_DOWNLOAD_SIZE)
  assert.equal(Model.MAX_DOWNLOAD_SIZE, "8G")
  assert.equal(result.rawArgs[result.rawArgs.indexOf("--match-filters") + 1], "!is_live & duration <=? " + Model.MAX_DURATION_SECONDS)
  assert.deepEqual(Model.buildDownloadArgs({ ...base, duration: Model.MAX_DURATION_SECONDS + 1 }), { ok: false, code: "tooLong" })
  // Unknown duration is left for yt-dlp's filter, which still rejects live streams.
  assert.equal(Model.buildDownloadArgs({ ...base, duration: 0 }).ok, true)
  assert.equal(Model.buildDownloadArgs({ ...base, duration: undefined }).ok, true)
})

test("buildDownloadArgs applies the trim section", () => {
  const result = Model.buildDownloadArgs({ url: "https://example.com/v", dir: "/tmp", mode: "best", start: "0:10", end: "0:20", duration: 100 })
  assert.equal(result.ok, true)
  assert.equal(result.rawArgs[result.rawArgs.indexOf("--download-sections") + 1], "*00:00:10-00:00:20")
  assert.ok(result.rawArgs.includes("--force-keyframes-at-cuts"))
})

test("buildDownloadArgs selects one item when falling back to a playlist URL", () => {
  const base = { url: "https://example.com/playlist?list=abc", dir: "/tmp", mode: "best", playlistItem: 3 }
  const item = Model.buildDownloadArgs(base)
  assert.equal(item.ok, true)
  assert.ok(item.rawArgs.includes("--yes-playlist"))
  assert.ok(!item.rawArgs.includes("--no-playlist"))
  assert.equal(item.rawArgs[item.rawArgs.indexOf("--playlist-items") + 1], "3")
  assert.equal(item.rawArgs[item.rawArgs.length - 1], "https://example.com/playlist?list=abc")
  assert.equal(Model.buildDownloadArgs({ ...base, playlistItem: 0 }).code, "playlistItem")
  assert.equal(Model.buildDownloadArgs({ ...base, playlistItem: -1 }).code, "playlistItem")
  assert.equal(Model.buildDownloadArgs({ ...base, playlistItem: 1.5 }).code, "playlistItem")
  assert.equal(Model.buildDownloadArgs({ ...base, playlistItem: 100001 }).code, "playlistItem")
  assert.equal(Model.buildDownloadArgs({ ...base, playlistItem: "2" }).rawArgs[item.rawArgs.indexOf("--playlist-items") + 1], "2")
})

test("buildDownloadArgs adds subtitles and SponsorBlock options", () => {
  const base = { url: "https://example.com/v", dir: "/tmp", mode: "best" }
  const plain = Model.buildDownloadArgs(base)
  assert.ok(!plain.rawArgs.includes("--write-subs"))
  assert.ok(!plain.rawArgs.includes("--sponsorblock-remove"))

  const extras = Model.buildDownloadArgs({ ...base, subtitles: true, sponsorblock: true })
  assert.ok(extras.rawArgs.includes("--write-subs"))
  assert.ok(extras.rawArgs.includes("--write-auto-subs"))
  assert.equal(extras.rawArgs[extras.rawArgs.indexOf("--sub-langs") + 1], "en.*,en")
  assert.ok(extras.rawArgs.includes("--embed-subs"))
  assert.equal(extras.rawArgs[extras.rawArgs.indexOf("--convert-subs") + 1], "srt")
  assert.equal(extras.rawArgs[extras.rawArgs.indexOf("--sponsorblock-remove") + 1], "sponsor")

  const audio = Model.buildDownloadArgs({ ...base, mode: "audio", subtitles: true, sponsorblock: true })
  assert.ok(!audio.rawArgs.includes("--write-subs"))
  assert.ok(!audio.rawArgs.includes("--embed-subs"))
  assert.ok(audio.rawArgs.includes("--sponsorblock-remove"))
})

test("buildDownloadArgs reports invalid fields as codes", () => {
  const base = { url: "https://example.com/v", dir: "/tmp", mode: "best" }
  assert.equal(Model.buildDownloadArgs({ ...base, url: "no" }).code, "url")
  assert.equal(Model.buildDownloadArgs({ ...base, dir: "relative" }).code, "dir")
  assert.equal(Model.buildDownloadArgs({ ...base, mode: "other" }).code, "mode")
  assert.equal(Model.buildDownloadArgs({ ...base, start: "9", end: "2", duration: 100 }).code, "range")
})

test("parseProgress reads the template line and ignores everything else", () => {
  const line = "GRAB|  42.5%|42500000|100000000|NA|2500000.5|23"
  assert.deepEqual(Model.parseProgress(line), { percent: 42.5, downloaded: 42500000, total: 100000000, speed: 2500000.5, eta: 23 })
  const estimate = Model.parseProgress("GRAB|NA|500|NA|1000|NA|NA")
  assert.equal(estimate.percent, 50)
  assert.equal(estimate.total, 1000)
  assert.equal(estimate.speed, null)
  assert.equal(Model.parseProgress("GRAB|150%|1|1|NA|1|1").percent, 100)
  assert.equal(Model.parseProgress("GRAB|NA|1|NA|NA|NA|NA").percent, 0)
  assert.equal(Model.parseProgress("[download] 42%"), null)
  assert.equal(Model.parseProgress("GRAB|1|2"), null)
})

test("parseFile reads the saved path", () => {
  assert.equal(Model.parseFile("GRABFILE|/home/u/Videos/Title [id].mp4"), "/home/u/Videos/Title [id].mp4")
  assert.equal(Model.parseFile("GRABFILE|"), "")
  assert.equal(Model.parseFile("GRABFILE|bad\npath"), "")
  assert.equal(Model.parseFile("other|/x"), "")
})

test("cleanError strips colors and picks the error line", () => {
  assert.equal(Model.cleanError("\u001b[0;31mERROR:\u001b[0m [youtube] Video unavailable\nmore noise"), "[youtube] Video unavailable")
  assert.equal(Model.cleanError("WARNING: something"), "WARNING: something")
  assert.equal(Model.cleanError(""), "")
  assert.equal(Model.cleanError("ERROR: " + "x".repeat(400)).length, 240)
})

test("validFormatId only allows the characters yt-dlp ids use", () => {
  assert.equal(Model.validFormatId("137"), true)
  assert.equal(Model.validFormatId("hls-1080p.v1"), true)
  assert.equal(Model.validFormatId("137+140"), false)
  assert.equal(Model.validFormatId(""), false)
  assert.equal(Model.validFormatId("a b"), false)
})

test("parseFolderQuery splits typed paths, expands ~ and ignores plain names", () => {
  assert.deepEqual(Model.parseFolderQuery("/tmp/op", "/home/u"), { ok: true, dir: "/tmp", prefix: "op", base: "/tmp/" })
  assert.deepEqual(Model.parseFolderQuery("/tmp/op/", "/home/u"), { ok: true, dir: "/tmp/op", prefix: "", base: "/tmp/op/" })
  assert.deepEqual(Model.parseFolderQuery("/", "/home/u"), { ok: true, dir: "/", prefix: "", base: "/" })
  assert.deepEqual(Model.parseFolderQuery("~/Do", "/home/u"), { ok: true, dir: "/home/u", prefix: "Do", base: "~/" })
  assert.deepEqual(Model.parseFolderQuery("~", "/home/u"), { ok: true, dir: "/home/u", prefix: "", base: "~/" })
  assert.equal(Model.parseFolderQuery("Videos", "/home/u").ok, false)
  assert.equal(Model.parseFolderQuery("", "/home/u").ok, false)
  assert.equal(Model.parseFolderQuery("/tmp/a\nb", "/home/u").ok, false)
  assert.equal(Model.parseFolderQuery("~", "").ok, false)
  assert.equal(Model.parseFolderQuery("/" + "a".repeat(2000), "/home/u").ok, false)
})

test("buildFolderListArgs only passes absolute directories as arguments", () => {
  assert.deepEqual(Model.buildFolderListArgs("/tmp/a"), ["ls", "-1p", "--", "/tmp/a"])
  assert.deepEqual(Model.buildFolderListArgs("/tmp//a"), ["ls", "-1p", "--", "/tmp/a"])
  assert.equal(Model.buildFolderListArgs(""), null)
  assert.equal(Model.buildFolderListArgs("relative"), null)
  assert.equal(Model.buildFolderListArgs("--help"), null)
  assert.equal(Model.buildFolderListArgs("/tmp/a\nb"), null)
  assert.equal(Model.buildFolderListArgs("/" + "a".repeat(2000)), null)
})

test("folderSuggestions keeps only matching directories and builds completions", () => {
  const q = Model.parseFolderQuery("/home/u/Do", "/home/u")
  const out = "Desktop/\nDocuments/\nDownloads/\nnotes.txt\nDown\n..\n./\n"
  assert.deepEqual(Model.folderSuggestions(out, q), [
    { name: "Documents", completion: "/home/u/Documents/" },
    { name: "Downloads", completion: "/home/u/Downloads/" }
  ])
  const tilde = Model.parseFolderQuery("~/Vo", "/home/u")
  assert.deepEqual(Model.folderSuggestions("Videos/\nVod/\n", tilde), [
    { name: "Vod", completion: "~/Vod/" }
  ])
  assert.equal(Model.folderSuggestions("Downloads/\n", { ok: false }).length, 0)
  assert.equal(Model.folderSuggestions("Downloads/\n", Model.parseFolderQuery("/", "/home/u"), 1).length, 1)
  assert.deepEqual(Model.folderSuggestions("bad\u0001/\n", Model.parseFolderQuery("/", "/home/u")), [])
})

test("isUnsupportedUrlError spots yt-dlp's unsupported site error", () => {
  assert.equal(Model.isUnsupportedUrlError("Unsupported URL: https://example.com/page"), true)
  assert.equal(Model.isUnsupportedUrlError("ERROR: unsupported url"), true)
  assert.equal(Model.isUnsupportedUrlError("[youtube] Video unavailable"), false)
  assert.equal(Model.isUnsupportedUrlError(""), false)
})

test("classifyYtdlpError maps common failures to friendly codes", () => {
  assert.equal(Model.classifyYtdlpError("ERROR: Unsupported URL: https://example.com"), "unsupported")
  assert.equal(Model.classifyYtdlpError("ERROR: Private video. Sign in if you've been granted access"), "private")
  assert.equal(Model.classifyYtdlpError("ERROR: Sign in to confirm your age"), "signIn")
  assert.equal(Model.classifyYtdlpError("ERROR: This video is not available in your country"), "geo")
  assert.equal(Model.classifyYtdlpError("ERROR: HTTP Error 429: Too Many Requests"), "rateLimit")
  assert.equal(Model.classifyYtdlpError("ERROR: Requested format is not available"), "formatUnavailable")
  assert.equal(Model.classifyYtdlpError("ERROR: [youtube] abc: Video unavailable"), "unavailable")
  assert.equal(Model.classifyYtdlpError("[download] File is larger than max-filesize (24854 bytes > 1024 bytes). Aborting."), "tooBig")
  assert.equal(Model.classifyYtdlpError("Video does not pass filter (duration <=? 21600), skipping .."), "tooLong")
  assert.equal(Model.classifyYtdlpError("ERROR: download exceeded the on-disk size limit"), "tooBig")
  assert.equal(Model.classifyYtdlpError("ERROR: download wall-clock limit exceeded"), "downloadTimeout")
  assert.equal(Model.classifyYtdlpError("metadata too large"), "tooLarge")
  assert.equal(Model.classifyYtdlpError("ERROR: Unable to download webpage: timed out"), "network")
  assert.equal(Model.classifyYtdlpError("ERROR: something odd"), "")
  assert.equal(Model.classifyYtdlpError(""), "")
})

test("scan wrapper filters bulk metadata, caps output/stderr and enforces its deadline", () => {
  const meta = {
    id: "abc",
    title: "Test video",
    duration: 120,
    thumbnail: "https://example.com/t.jpg",
    automatic_captions: { en: [{ url: "https://example.com/captions", ext: "json3" }] },
    formats: [{
      format_id: "137",
      vcodec: "avc1.640028",
      acodec: "none",
      height: 1080,
      fps: 30,
      ext: "mp4",
      protocol: "https",
      url: "https://example.com/video",
      http_headers: { "User-Agent": "secret" }
    }]
  }
  const filtered = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "4096", "5", "1024", Model.SCAN_FILTER,
    "bash", "-c", "printf %s \"$META\""
  ], { encoding: "utf8", timeout: 10000, env: { ...process.env, META: JSON.stringify(meta) } })
  assert.equal(filtered.status, 0)
  assert.equal(filtered.stderr, "")
  const slim = JSON.parse(filtered.stdout)
  assert.equal(slim.automatic_captions, undefined)
  assert.equal(slim.formats[0].url, undefined)
  assert.equal(slim.formats[0].http_headers, undefined)
  assert.equal(slim.formats[0].format_id, "137")
  assert.equal(slim.formats[0].height, 1080)
  const parsed = Model.parseInfo(filtered.stdout)
  assert.equal(parsed.ok, true)
  assert.equal(parsed.title, "Test video")
  assert.equal(parsed.thumbnail, "https://example.com/t.jpg")
  assert.equal(parsed.choices[0].formatId, "137")

  const playlistMeta = {
    _type: "playlist",
    title: "A playlist",
    playlist_count: 3,
    entries: [
      { _type: "url", id: "a", title: "One", duration: 12, url: "https://example.com/v/a", formats: [], http_headers: { "User-Agent": "secret" } },
      { _type: "url", id: "b", title: "Two", url: "https://example.com/v/b" },
      { _type: "url", id: "c", title: "Three", url: "https://example.com/v/c" }
    ]
  }
  const playlistFiltered = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "65536", "5", "1024", Model.SCAN_FILTER,
    "bash", "-c", "printf %s \"$META\""
  ], { encoding: "utf8", timeout: 10000, env: { ...process.env, META: JSON.stringify(playlistMeta) } })
  assert.equal(playlistFiltered.status, 0)
  const slimPlaylist = JSON.parse(playlistFiltered.stdout)
  assert.equal(slimPlaylist.entries.length, 3)
  assert.equal(slimPlaylist.entries_total, 3)
  assert.equal(slimPlaylist.entries[0].http_headers, undefined)
  assert.equal(slimPlaylist.entries[0].formats, undefined)
  const parsedPlaylist = Model.parseInfo(playlistFiltered.stdout)
  assert.equal(parsedPlaylist.isPlaylist, true)
  assert.equal(parsedPlaylist.entries.length, 3)
  assert.equal(parsedPlaylist.entries[1].title, "Two")
  assert.equal(parsedPlaylist.entries[1].url, "https://example.com/v/b")
  assert.equal(parsedPlaylist.entries[0].duration, 12)

  const many = Array.from({ length: Model.MAX_PLAYLIST_ENTRIES + 7 }, (_, i) => ({
    _type: "url", title: "V" + i, url: "https://example.com/" + i
  }))
  const manyFiltered = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "1048576", "5", "1024", Model.SCAN_FILTER,
    "bash", "-c", "printf %s \"$META\""
  ], { encoding: "utf8", timeout: 10000, env: { ...process.env, META: JSON.stringify({ _type: "playlist", entries: many }) } })
  assert.equal(manyFiltered.status, 0)
  const slimMany = JSON.parse(manyFiltered.stdout)
  assert.equal(slimMany.entries.length, Model.MAX_PLAYLIST_ENTRIES)
  assert.equal(slimMany.entries_total, Model.MAX_PLAYLIST_ENTRIES + 7)

  const capped = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "50", "5", "1024", Model.SCAN_FILTER,
    "bash", "-c", "printf %s \"$META\""
  ], { encoding: "utf8", timeout: 10000, env: { ...process.env, META: JSON.stringify({ title: "a".repeat(1000) }) } })
  // MAX + 1 bytes tells the panel the reply was too large.
  assert.equal(capped.stdout.length, 51)
  assert.equal(Model.isTimeoutExit(capped.status), false)

  const timedOut = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "100", "1", "1024", Model.SCAN_FILTER,
    "sleep", "10"
  ], { encoding: "utf8", timeout: 10000 })
  assert.equal(Model.isTimeoutExit(timedOut.status), true)

  const noisyErr = spawnSync("bash", [
    "-c", Model.SCAN_WRAPPER, "grab-scan", "100", "5", "16", Model.SCAN_FILTER,
    "bash", "-c", "yes err | head -c 1000 >&2; printf '{\"title\":\"x\"}'"
  ], { encoding: "utf8", timeout: 10000 })
  assert.equal(noisyErr.stderr.length, 16)
})

test("download supervisor preserves exit codes and cleans its temp folder", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-supervisor-"))
  try {
    const normal = spawnSync("bash", [
      "-c", Model.SUPERVISOR_WRAPPER, "grab-run",
      String(Model.MAX_DOWNLOAD_SECONDS), String(Model.MAX_DOWNLOAD_BYTES), "1024", base,
      "bash", "-c", "printf ok; exit 3"
    ], { encoding: "utf8", timeout: 10000 })
    assert.equal(normal.status, 3)
    assert.equal(normal.stdout, "ok")
    assert.deepEqual(readdirSync(base), [])
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("download supervisor kills the whole group on cancel with a deadline", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-cancel-"))
  try {
    const marker = "grab_test_group_" + process.pid
    const inner = "trap '' TERM INT HUP; (trap '' TERM INT HUP; while :; do sleep 1; done) & while :; do sleep 1; done"
    const driver = [
      "start=$(date +%s%N)",
      "bash -c \"$GRAB_SUPERVISOR\" grab-run 60 1000000000 1024 \"$GRAB_TMP\" bash -c \"$GRAB_INNER\" \"$GRAB_MARKER\" >/dev/null 2>&1 &",
      "sup=$!",
      "sleep 0.4",
      "kill -TERM \"$sup\"",
      "wait \"$sup\"; rc=$?",
      "end=$(date +%s%N)",
      "sleep 0.2",
      "left=$(pgrep -f \"$GRAB_MARKER\" | wc -l)",
      "echo \"$rc $(( (end-start)/1000000 )) $left\""
    ].join("\n")
    const cancelled = spawnSync("bash", ["-c", driver], {
      encoding: "utf8",
      timeout: 15000,
      env: { ...process.env, GRAB_SUPERVISOR: Model.SUPERVISOR_WRAPPER, GRAB_INNER: inner, GRAB_MARKER: marker, GRAB_TMP: base }
    })
    assert.equal(cancelled.status, 0)
    const [rc, elapsed, left] = cancelled.stdout.trim().split(" ").map(Number)
    assert.equal(rc, 143)
    assert.ok(elapsed >= 2500 && elapsed < 7000, "cancel deadline took " + elapsed + "ms")
    assert.equal(left, 0)
    assert.deepEqual(readdirSync(base), [])
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("download supervisor enforces the wall-clock deadline", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-deadline-"))
  try {
    const started = Date.now()
    const timedOut = spawnSync("bash", [
      "-c", Model.SUPERVISOR_WRAPPER, "grab-run", "1", String(Model.MAX_DOWNLOAD_BYTES), "1024", base,
      "bash", "-c", "while :; do sleep 1; done"
    ], { encoding: "utf8", timeout: 5000 })
    const elapsed = Date.now() - started
    assert.equal(timedOut.status, Model.DOWNLOAD_TIMEOUT_EXIT)
    assert.match(timedOut.stderr, /wall-clock limit exceeded/)
    assert.ok(elapsed >= 800 && elapsed < 3500, "deadline took " + elapsed + "ms")
    assert.deepEqual(readdirSync(base), [])
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("download supervisor moves finished output and prints its final path", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-stage-"))
  try {
    const script = [
      'tmp=""',
      'prev=""',
      'for a in "$@"; do if [ "$prev" = "-P" ]; then tmp="$a"; fi; prev="$a"; done',
      '[ -n "$tmp" ] || exit 9',
      'printf data > "$tmp/My Video [id].mp4"'
    ].join("; ")
    const done = spawnSync("bash", [
      "-c", Model.SUPERVISOR_WRAPPER, "grab-run", "60", "100000", "1024", base,
      "bash", "-c", script, "fake", "--paths", "temp:" + Model.DOWNLOAD_TMP_PLACEHOLDER,
      "-P", Model.DOWNLOAD_HOME_PLACEHOLDER
    ], { encoding: "utf8", timeout: 6000 })
    assert.equal(done.status, 0)
    assert.equal(done.stderr, "")
    assert.deepEqual(readdirSync(base), ["My Video [id].mp4"])
    assert.ok(done.stdout.trim().endsWith("GRABFILE|" + join(base, "My Video [id].mp4")))
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("download supervisor never overwrites existing destination files", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-collision-"))
  try {
    writeFileSync(join(base, "My Video [id].mp4"), "original")
    writeFileSync(join(base, "My Video [id] (1).mp4"), "older repeat")
    const script = [
      'tmp=""',
      'prev=""',
      'for a in "$@"; do if [ "$prev" = "-P" ]; then tmp="$a"; fi; prev="$a"; done',
      '[ -n "$tmp" ] || exit 9',
      'printf new > "$tmp/My Video [id].mp4"'
    ].join("; ")
    const done = spawnSync("bash", [
      "-c", Model.SUPERVISOR_WRAPPER, "grab-run", "60", "100000", "1024", base,
      "bash", "-c", script, "fake", "--paths", "temp:" + Model.DOWNLOAD_TMP_PLACEHOLDER,
      "-P", Model.DOWNLOAD_HOME_PLACEHOLDER
    ], { encoding: "utf8", timeout: 6000 })
    assert.equal(done.status, 0)
    assert.equal(done.stderr, "")
    assert.equal(readFileSync(join(base, "My Video [id].mp4"), "utf8"), "original")
    assert.equal(readFileSync(join(base, "My Video [id] (1).mp4"), "utf8"), "older repeat")
    assert.equal(readFileSync(join(base, "My Video [id] (2).mp4"), "utf8"), "new")
    assert.ok(done.stdout.trim().endsWith("GRABFILE|" + join(base, "My Video [id] (2).mp4")))
    assert.equal(readdirSync(base).filter(name => name.startsWith(".grab-tmp-")).length, 0)
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("download supervisor enforces the on-disk budget including fast post-processing", () => {
  const base = mkdtempSync(join(tmpdir(), "grab-budget-"))
  try {
    const script = [
      'tmp=""',
      'prev=""',
      'for a in "$@"; do if [ "$prev" = "-P" ]; then tmp="$a"; fi; prev="$a"; done',
      '[ -n "$tmp" ] || exit 9',
      'head -c 200000 /dev/zero > "$tmp/blob.mp4"'
    ].join("; ")
    const over = spawnSync("bash", [
      "-c", Model.SUPERVISOR_WRAPPER, "grab-run", "60", "100000", "1024", base,
      "bash", "-c", script, "fake", "--paths", "temp:" + Model.DOWNLOAD_TMP_PLACEHOLDER,
      "-P", Model.DOWNLOAD_HOME_PLACEHOLDER
    ], { encoding: "utf8", timeout: 6000 })
    assert.equal(over.status, Model.DOWNLOAD_BUDGET_EXIT)
    assert.match(over.stderr, /on-disk size limit/)
    // The oversized output was never moved into the destination.
    assert.deepEqual(readdirSync(base), [])
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test("pathToFileUrl encodes paths for external opening", () => {
  assert.equal(Model.pathToFileUrl("/home/u/Videos"), "file:///home/u/Videos")
  assert.equal(Model.pathToFileUrl("/home/u/My Video #1 [id].mp4"), "file:///home/u/My%20Video%20%231%20%5Bid%5D.mp4")
  assert.equal(Model.pathToFileUrl("relative/path"), "")
  assert.equal(Model.pathToFileUrl(""), "")
  assert.equal(Model.pathToFileUrl("/tmp/a\nb"), "")
})

console.log(`Model: ${passed} tests passed`)
