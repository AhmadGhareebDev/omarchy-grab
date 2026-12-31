# Grab

An Omarchy shell plugin (bar widget + popup panel) that wraps [`yt-dlp`](https://github.com/yt-dlp/yt-dlp) so you can scan a video's formats and download it without opening a terminal.

To be upfront: Grab is a small front-end around `yt-dlp`. It does not download anything by itself, and support for a site is whatever `yt-dlp` supports.

## Features

- Paste a link (a copied URL is offered automatically when the panel opens) and scan it with `yt-dlp`.
- Shows the title, uploader and duration.
- **Best** — best video + audio, preferring H.264 + AAC in an MP4 so it plays everywhere.
- **Audio** — best audio only, converted to MP3 with `ffmpeg`.
- **Quality** — one row per resolution with codec, frame rate and approximate size, ranked to prefer compatible formats (H.264 MP4 first), plus audio when the stream has none.
- **Trim** — optional start/end range (seconds, `mm:ss` or `hh:mm:ss`).
- **Save to** — output folder, remembered as the widget's `downloadDir` setting.
- Progress with percent, size, speed and ETA in the panel, and a live percentage on the bar icon while downloading — even after closing the panel.
- Keyboard-first; all text is rendered as plain text and user input never goes through a shell.

## Requirements

- Omarchy with shell plugin support.
- `yt-dlp` and `ffmpeg` on `PATH` (`ffmpeg` is needed to merge streams, extract audio, or trim). The panel tells you if either is missing.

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
3. Pick **Best**, **Audio** or **Quality**.
4. Optionally fill **Start** / **End** and change **Save to**.
5. Press **Enter** (or click **Download**).

| Key | Action |
| --- | --- |
| `B` / `A` / `Q` | Best / Audio / Quality |
| `←` `→` or `H` `L` | switch download type |
| `↑` `↓` or `K` `J` | move in the quality list |
| `Tab` / `Shift+Tab` | between fields (URL, start, end, folder) |
| `Enter` | scan, then download |
| `C` | cancel the running download |
| `Esc` | close the panel (downloads keep running) |

## Remove

```sh
omarchy plugin remove ahmad.grab
```

This removes the plugin folder and takes the widget off the bar. Nothing else is written by Grab except the downloaded files you asked for.

### Settings

Set the default output folder with the bar setting:

```sh
omarchy bar set ahmad.grab downloadDir ~/Videos
```

Leave it empty to use your `xdg-user-dir DOWNLOAD` folder (usually `~/Downloads`).

## A note on codecs and "black screen" playback

YouTube only offers H.264 up to 1080p; 1440p and above are VP9 or AV1. `yt-dlp`'s own "best" pick is often AV1, which some players show as a black picture with audio. Grab therefore makes **Best** and **Quality** prefer H.264 + AAC MP4 (up to 1080p on YouTube), falling back to other codecs only when no H.264 stream exists. The quality list always shows the codec so you can choose deliberately.

## Limitations

- Single video only: playlist links use the first entry; `--no-playlist` is always passed.
- No login, cookies or browser-cookie import — age-restricted, private or members-only videos fail with `yt-dlp`'s error message shown in the panel.
- Trimming uses `--download-sections` with `--force-keyframes-at-cuts`.
- Downloading and scanning depend on `yt-dlp` being up to date with the site.

## Development

```sh
node tests/model.test.mjs              # Model.js unit tests
omarchy plugin validate .
omarchy agent look plugin . --out shot.png
```

`Model.js` holds all parsing and argument building (pure JS, no QML imports); `Panel.qml` owns processes and UI; `BarWidget.qml` is the bar icon and forwards panel state to the bar.

## License

MIT — see [LICENSE](LICENSE).
