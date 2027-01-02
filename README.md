# omarchy-grab

An Omarchy shell plugin (bar widget + popup panel) that wraps [`yt-dlp`](https://github.com/yt-dlp/yt-dlp) so you can scan a video's formats and download it without opening a terminal.

To be upfront: omarchy-grab is a small front-end around `yt-dlp`. It does not download anything by itself, and support for a site is whatever `yt-dlp` supports.

![omarchy-grab thumbnail showing the panel scanning a YouTube link in Best mode and a SoundCloud track in MP3 mode](preview.png)

## Screenshots

- [YouTube — Best](screenshots/youtube-best.png)
- [YouTube — Quality filter](screenshots/youtube-quality.png)
- [SoundCloud — MP3](screenshots/soundcloud-mp3.png)

## Features

- Paste a link (a copied URL is offered automatically when the panel opens) and scan it with `yt-dlp`.
- Shows the video thumbnail (when the site provides one), title, uploader and duration.
- **Best** — best compatible video + audio, preferring H.264 + AAC in an MP4 so it plays everywhere (on YouTube that often means 1080p max). Use **Quality** if you want 1440p/4K or another codec; `ffmpeg` merges the chosen stream with the best audio.
- **MP3** — best audio only, converted to MP3 with `ffmpeg`.
- **Quality** — shows every available resolution and format family (H.264 MP4, VP9 WebM, AV1 MP4, etc.), with frame rate and approximate size, plus a simple filter box (try `1080p`, `mp4`, `vp9`, `4k`, `60fps`). Picking one downloads that exact format (e.g. 480p really is 480p), merging the best audio with `ffmpeg` when the video stream has none.
- **Extras** (collapsed by default) — optional **Subtitles (EN)** (manual or auto-generated, converted to SRT and embedded in video modes) and **Skip sponsors** (removes SponsorBlock-labelled sponsor segments).
- **Trim** — a two-handle range slider over the video duration. Drag the handles or move the active one with `←`/`→` (`Shift` = 10 s, `Ctrl` = 60 s), `↑`/`↓` switches handles, and Reset returns to the full video. If the duration is unknown, manual Start/End fields are shown instead.
- **Save to** — output folder with path autocomplete: type `/` or `~/` to list matching folders, use `↑`/`↓` to pick one and `Tab`/`Enter` to accept it. Remembered as the widget's `downloadDir` setting.
- **Downloads queue** — queue as many links as you like. Two downloads run at the same time and the rest wait their turn while the panel stays usable. Each job shows its own progress, saved path or error, with per-job Cancel, Cancel all and Clear finished. Cancelling stops the whole `yt-dlp`/`ffmpeg` process group, with a forced-kill deadline if a child ignores the first signal.
- Progress with percent, size, speed and ETA in the panel, and a live percentage on the bar icon while downloading — even after closing the panel.
- Finished jobs offer **Open file** / **Open folder**; failed or cancelled jobs can be **Retry**'d. Common yt-dlp errors get short, friendly explanations.
- Keyboard-first; all text is rendered as plain text and user input never goes through a shell.

## Requirements

- Omarchy with shell plugin support.
- `yt-dlp` and `ffmpeg` on `PATH` (`ffmpeg` is needed to merge streams, extract audio, or trim). The panel tells you if either is missing.

## Supported sites

omarchy-grab downloads whatever `yt-dlp` can handle. `yt-dlp` supports thousands of sites, but not every link is downloadable — if a site is unsupported, scanning shows a clear error.

- Browse the generated list: [yt-dlp supported sites](https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md)
- Or list the extractors installed on your machine: `yt-dlp --list-extractors`

The panel also links to the supported-sites list directly.

## Install

Omarchy installs shell plugins straight from git; the repo root is the plugin folder:

```sh
omarchy plugin add https://github.com/AhmadGhareebDev/omarchy-grab.git --enable
```

That clones the repo to `~/.config/omarchy/plugins/ahmad.grab`, validates it and enables it on the bar. To update later:

```sh
omarchy plugin update ahmad.grab
```

Then click the download icon on the bar (or summon it from your keyboard, e.g. `omarchy-shell shell summon ahmad.grab '{}'`).

## Usage

1. Open the panel. If the clipboard holds an `http(s)` link it is filled in for you.
2. Press **Enter** to scan the link.
3. Pick **Best**, **MP3** or **Quality**.
4. Optionally open **Extras** to toggle **Subtitles (EN)** or **Skip sponsors**, adjust the **Trim** slider and change **Save to**.
5. Press **Enter** (or click **Download**).
6. The link clears so you can scan and queue the next one while downloads run.

| Key | Action |
| --- | --- |
| `B` / `A` / `Q` | Best / MP3 / Quality |
| `T` | toggle English subtitles (opens Extras) |
| `P` | toggle Skip sponsors (opens Extras) |
| `←` `→` or `H` `L` | switch download type |
| `↑` `↓` or `K` `J` | move in the quality list |
| `Tab` / `Shift+Tab` | between fields (URL, trim, folder) |
| `←` `→` on the trim slider | move the active handle (`Shift` 10 s, `Ctrl` 60 s) |
| `↑` `↓` on the trim slider | switch between start and end handle |
| `↑` `↓` in folder suggestions | pick a folder; `Tab` / `Enter` accepts, `Esc` dismisses |
| `Enter` | scan, then download |
| `C` | cancel all running and queued downloads |
| `Esc` | close the panel (downloads keep running) |

## Remove

```sh
omarchy plugin remove ahmad.grab
```

This removes the plugin folder and takes the widget off the bar. Nothing else is written by omarchy-grab except the downloaded files you asked for.

### Settings

Set the default output folder with the bar setting:

```sh
omarchy bar set ahmad.grab downloadDir ~/Videos
```

Leave it empty to use your `xdg-user-dir DOWNLOAD` folder (usually `~/Downloads`).

## A note on codecs and "black screen" playback

YouTube only offers H.264 up to 1080p; 1440p and above are VP9 or AV1. `yt-dlp`'s own "best" pick is often AV1, which some players show as a black picture with audio. omarchy-grab therefore makes **Best** prefer H.264 + AAC MP4 (up to 1080p on YouTube), falling back to other codecs only when no H.264 stream exists. In **Quality**, every codec family is listed (H.264 first) so you can deliberately pick 1440p/4K VP9 or AV1.

## Limitations

- Single video only: playlist links use the first entry; `--no-playlist` is always passed.
- Up to two downloads run at once; additional jobs wait in the queue.
- Metadata scans are capped at 8 MB of output and 60 seconds total.
- Downloads are capped at 8 GB on disk (temporary, intermediate and final files), 6 hours of media and 6 hours total elapsed time; live streams are not supported. The size limit is checked on disk while downloading and post-processing, not only from yt-dlp's progress counters. The limits live at the top of `Model.js`.
- Existing files are never overwritten. If the destination filename is already taken, the new download is saved with a ` (1)`, ` (2)`, … suffix before the extension.
- No login, cookies or browser-cookie import — age-restricted, private or members-only videos fail with `yt-dlp`'s error message shown in the panel.
- Trimming uses `--download-sections` with `--force-keyframes-at-cuts`.
- Subtitles are English only (`en`, `en-*`); video modes only (`Best` / `Quality`), not MP3.
- Sponsor skipping removes only the `sponsor` category and needs SponsorBlock data for the video.
- Downloading and scanning depend on `yt-dlp` being up to date with the site.

## Development

```sh
node tests/model.test.mjs              # Model.js unit tests
omarchy plugin validate .
omarchy agent look plugin . --out shot.png
```

`Model.js` holds all parsing and argument building (pure JS, no QML imports); `Panel.qml` owns processes, the queue and UI; `DownloadJob.qml` is one queued yt-dlp process; `TrimRange.qml` is the trim slider; `BarWidget.qml` is the bar icon and forwards panel state to the bar.

## License

MIT — see [LICENSE](LICENSE).
