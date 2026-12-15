# Changelog

## 1.0.0 - 2026-12-15

- Initial release.
- Interactive flow: video path -> output dir -> compression level.
- Levels: Recommended (CRF 28, medium), Minimal Compression (CRF 22, fast),
  Max Compression (CRF 33, slow), Custom (CRF/preset/audio codec/bitrate).
- Non-interactive flags for scripting (`-i`, `-o`, `-l`, `--crf`, `--preset`,
  `--audio`, `--audio-bitrate`, `-y`).
- `installer.sh` for Linux, macOS and Termux; `install.ps1` for Windows.
