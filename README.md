<h1 align="center">TeraCompressor</h1>

<p align="center">
  Compress video to <b>HEVC (H.265)</b> with <code>ffmpeg</code> - one interactive prompt, no flags to memorize.<br>
  Tiny, dependency-free Python CLI for Linux, macOS, Termux and Windows.
</p>

<p align="center">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-blue">
  <img alt="python" src="https://img.shields.io/badge/python-3.8%2B-green">
  <img alt="platform" src="https://img.shields.io/badge/platform-Linux%20%7C%20macOS%20%7C%20Termux%20%7C%20Windows-lightgrey">
</p>

---

## Why

`ffmpeg -c:v libx265 -crf 28 ...` works great, but typing it out (and remembering which CRF/preset
you used last time) gets old. `tera` asks three short questions and runs it for you, with a
progress bar and a before/after size report.

## Install

**Linux / macOS / Termux (one line):**

```bash
curl -fsSL https://raw.githubusercontent.com/xauusd25/TeraCompressor/main/installer.sh | bash
```

On Termux, videos are saved to `~/storage/downloads/TeraVideo/` (your phone's Download folder).
If storage access isn't set up yet, run `termux-setup-storage` and tap Allow.

**Windows (PowerShell):**

```powershell
irm https://raw.githubusercontent.com/xauusd25/TeraCompressor/main/install.ps1 | iex
```

**From a clone (any OS):**

```bash
git clone https://github.com/xauusd25/TeraCompressor.git
cd TeraCompressor
bash installer.sh          # Linux / macOS / Termux
# or
./install.ps1              # Windows (PowerShell)
# or, everywhere, no install at all:
python3 -m tera_compressor
```

Both installers also install `ffmpeg` for you if it's missing (via `apt`/`dnf`/`pacman`/`zypper`/`apk`/
`pkg`/`brew` on Linux/macOS/Termux, `winget`/`choco` on Windows), and set up the `tera` command on
your PATH. Re-run the installer any time to update; `installer.sh --uninstall` or
`install.ps1 -Uninstall` removes it again.

## Usage

Just run `tera` and answer the prompts:

```text
$ tera
Video path: ~/Movies/clip.mkv
Hit Enter to continue with (~/Downloads/TeraVideo/) or paste a Out Dir:

Compression Level:
  1. Recommended        (CRF 28, preset medium, audio aac @ 128k)
  2. Minimal Compression (CRF 22, preset fast, audio aac @ 128k)
  3. Max Compression    (CRF 33, preset slow, audio aac @ 128k)
  4. Custom
Choice [1-4]: 1

Ready to compress
  input   : /home/you/Movies/clip.mkv
  output  : /home/you/Downloads/TeraVideo/clip_HEVC.mp4
  level   : Recommended (CRF 28, preset medium, audio aac @ 128k)
  command : ffmpeg -n -i ... -c:v libx265 -crf 28 -preset medium -tag:v hvc1 -c:a aac -b:a 128k ...

Start compressing? [Y/n]
  [##########--------------------]  34%
```

Choosing **4. Custom** asks three more questions:

```text
CRF Level: 24
Preset Level (slow, medium, fast, faster): fast
Audio(c:a): copy
```

If `Audio(c:a)` is `copy`, encoding starts right away (`-c:a copy`, no re-encode, no bitrate asked).
Anything else (`aac`, `libopus`, ...) asks one more question:

```text
AudioBit(b:a): 128k
```

### Scripting (no prompts)

Every prompt has a matching flag, for automation or batch scripts:

```bash
tera -i clip.mp4 -l 1 -y                                   # Recommended
tera -i clip.mp4 -o ~/out -l 2 -y                           # Minimal Compression, chosen out dir
tera -i clip.mp4 -l 4 --crf 24 --preset fast --audio copy -y
tera -i clip.mp4 -l 4 --crf 24 --preset fast --audio aac --audio-bitrate 96k -y
```

| Flag | Meaning |
| --- | --- |
| `-i, --input FILE` | video to compress |
| `-o, --outdir DIR` | output directory (default `~/Downloads/TeraVideo/`) |
| `-l, --level 1-4` | 1 Recommended, 2 Minimal Compression, 3 Max Compression, 4 Custom |
| `--crf N` | custom: CRF value, 0-51 (lower = larger file, better quality) |
| `--preset NAME` | custom: x265 preset (`ultrafast` … `veryslow`) |
| `--audio CODEC` | custom: audio codec, or `copy` to leave audio untouched |
| `--audio-bitrate RATE` | custom: audio bitrate, e.g. `128k` (ignored if `--audio copy`) |
| `-y, --yes` | skip the confirmation prompt |

Omit `-l`/`--input` and `tera` falls back to the interactive prompts for whatever's missing.

## Movie Mode

For `.mkv` input, `tera` asks whether it is a movie or multi-audio file. Answer `y` to
re-encode only the video and copy all audio tracks, subtitles and fonts into an MKV.
Answer `n` for a normal MP4. When scripting, use `--movie`.

## Compression levels

| # | Name | Command it runs |
| --- | --- | --- |
| 1 | Recommended | `ffmpeg -i in -c:v libx265 -crf 28 -preset medium -tag:v hvc1 -c:a aac -b:a 128k out.mp4` |
| 2 | Minimal Compression | `ffmpeg -i in -c:v libx265 -crf 22 -preset fast -tag:v hvc1 -c:a aac -b:a 128k out.mp4` |
| 3 | Max Compression | `ffmpeg -i in -c:v libx265 -crf 33 -preset slow -tag:v hvc1 -c:a aac -b:a 128k out.mp4` |
| 4 | Custom | `ffmpeg -i in -c:v libx265 -crf <N> -preset <name> -c:a <codec> [-b:a <rate>] out.mp4` |

Lower CRF = bigger file, closer to the source. Higher CRF = smaller file, more visible quality
loss. Slower presets squeeze out a better size-for-quality ratio at the cost of encode time.

## Output

Video is tagged `hvc1`, so HEVC output also plays on iPhone, Mac and QuickTime.

Files are written as `<name>_HEVC.mp4` in the chosen output directory (a `_2`, `_3`, ... suffix is
added instead of overwriting an existing file of the same name). The original file is never
touched.

## Requirements

- Python 3.8+
- `ffmpeg` and `ffprobe` on `PATH` (both installers can install these for you)

No pip packages are required - `tera` only uses the Python standard library.

## Development

```bash
python3 -m unittest discover -s tests -v
```

Tests that actually encode video generate their own tiny clips with
`ffmpeg -f lavfi -i testsrc` - no sample media is checked into the repo.

```text
tera_compressor/
  core.py      ffmpeg/ffprobe discovery, command building, encode + progress
  cli.py       prompts, argument parsing, progress bar, output formatting
tests/         unittest suite (skips the encode tests if ffmpeg is absent)
installer.sh   Linux / macOS / Termux installer
install.ps1    Windows installer
```

## 🙏 Credits

- [ffmpeg](https://ffmpeg.org/) — Bro, the whole Tool Based on this Package. So you can consider a Donation to [ffmpeg](https://ffmpeg.org/donations.html)

## License

[MIT](LICENSE) © 2026 xauusd25
