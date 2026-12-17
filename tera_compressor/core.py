"""Core logic: ffmpeg/ffprobe discovery, command building, encoding.

No third-party dependencies - only the stdlib and the ffmpeg/ffprobe
binaries on PATH (or pointed to by the TERA_FFMPEG / TERA_FFPROBE env
vars, which the Windows installer uses for a bundled copy).
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, List, Optional

PRESETS = ("ultrafast", "superfast", "veryfast", "faster", "fast",
           "medium", "slow", "slower", "veryslow")

VIDEO_EXTENSIONS = {
    ".mp4", ".mkv", ".mov", ".avi", ".webm", ".m4v", ".ts", ".wmv",
    ".flv", ".3gp", ".mpg", ".mpeg",
}

IS_TERMUX = "com.termux" in os.environ.get("PREFIX", "")
# Termux: ~/storage/downloads is the phone's shared Download folder.
DOWNLOADS = Path.home() / ("storage/downloads" if IS_TERMUX else "Downloads")
DEFAULT_OUTDIR = DOWNLOADS / "TeraVideo"

TIME_RE = re.compile(r"time=(\d+):(\d\d):(\d\d)\.(\d+)")


class ToolNotFound(RuntimeError):
    """ffmpeg or ffprobe could not be located."""


class EncodeError(RuntimeError):
    """ffmpeg exited non-zero while encoding."""


def find_tool(name: str, env_var: str) -> str:
    """Locate an ffmpeg-family binary: env override first, then PATH."""
    override = os.environ.get(env_var)
    if override and Path(override).is_file():
        return override
    found = shutil.which(name) or shutil.which(f"{name}.exe")
    if found:
        return found
    raise ToolNotFound(
        f"'{name}' was not found on PATH. Install ffmpeg (it provides "
        f"both ffmpeg and ffprobe) or set {env_var} to its full path."
    )


@dataclass(frozen=True)
class Level:
    """One compression preset: crf + x265 preset + audio handling."""

    key: str
    label: str
    crf: int
    preset: str
    audio_codec: str = "aac"
    audio_bitrate: Optional[str] = "128k"
    movie: bool = False  # keep every track, output MKV

    def describe(self) -> str:
        audio = self.audio_codec if self.audio_codec == "copy" else (
            f"{self.audio_codec} @ {self.audio_bitrate}"
        )
        return f"CRF {self.crf}, preset {self.preset}, audio {audio}"


LEVELS = {
    "1": Level("1", "Recommended", crf=28, preset="medium"),
    "2": Level("2", "Minimal Compression", crf=22, preset="fast"),
    "3": Level("3", "Max Compression", crf=33, preset="slow"),
}


def validate_crf(value: str) -> int:
    try:
        crf = int(value)
    except ValueError as exc:
        raise ValueError("CRF must be a whole number (0-51)") from exc
    if not 0 <= crf <= 51:
        raise ValueError("CRF must be between 0 and 51 (lower = larger/better)")
    return crf


def validate_preset(value: str) -> str:
    v = value.strip().lower()
    if v not in PRESETS:
        raise ValueError(f"preset must be one of: {', '.join(PRESETS)}")
    return v


def custom_level(crf: int, preset: str, audio_codec: str,
                  audio_bitrate: Optional[str]) -> Level:
    codec = audio_codec.strip().lower() or "copy"
    bitrate = None if codec == "copy" else (audio_bitrate or "128k")
    return Level("4", "Custom", crf=crf, preset=preset,
                 audio_codec=codec, audio_bitrate=bitrate)


def resolve_output_path(input_path: Path, out_dir: Path, ext: str = ".mp4") -> Path:
    if IS_TERMUX and out_dir == DEFAULT_OUTDIR and not DOWNLOADS.is_dir():
        raise FileNotFoundError(
            "Storage access is not set up. Run 'termux-setup-storage', "
            "tap Allow, then try again.")
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = input_path.stem
    candidate = out_dir / f"{stem}_HEVC{ext}"
    i = 2
    while candidate.exists():
        candidate = out_dir / f"{stem}_HEVC_{i}{ext}"
        i += 1
    return candidate


def build_command(ffmpeg: str, input_path: Path, output_path: Path,
                   level: Level, overwrite: bool = False) -> List[str]:
    if level.movie:
        # Copy all streams, then re-encode only the main video.
        return [ffmpeg, "-y" if overwrite else "-n", "-i", str(input_path),
                "-map", "0", "-c", "copy", "-c:v:0", "libx265",
                "-crf", str(level.crf), "-preset", level.preset, str(output_path)]
    cmd = [ffmpeg, "-y" if overwrite else "-n", "-i", str(input_path),
           "-c:v", "libx265", "-crf", str(level.crf), "-preset", level.preset,
           "-tag:v", "hvc1"]
    if level.audio_codec == "copy":
        cmd += ["-c:a", "copy"]
    else:
        cmd += ["-c:a", level.audio_codec]
        if level.audio_bitrate:
            cmd += ["-b:a", level.audio_bitrate]
    cmd.append(str(output_path))
    return cmd


def probe_duration(ffprobe: str, input_path: Path) -> Optional[float]:
    try:
        out = subprocess.run(
            [ffprobe, "-v", "error", "-show_entries", "format=duration",
             "-of", "default=noprint_wrappers=1:nokey=1", str(input_path)],
            capture_output=True, text=True, timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    try:
        return float(out.stdout.strip())
    except ValueError:
        return None


@dataclass
class EncodeResult:
    output_path: Path
    input_size: int
    output_size: int
    returncode: int
    log_tail: List[str] = field(default_factory=list)

    @property
    def ratio_saved(self) -> float:
        if self.input_size == 0:
            return 0.0
        return 1 - (self.output_size / self.input_size)


def run_encode(
    cmd: List[str],
    duration: Optional[float],
    on_progress: Optional[Callable[[float, str], None]] = None,
) -> int:
    """Run ffmpeg, calling on_progress(fraction_0_to_1_or_-1, raw_line) per line."""
    proc = subprocess.Popen(
        cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        text=True, bufsize=1, universal_newlines=True,
    )
    tail: List[str] = []
    assert proc.stderr is not None
    for line in proc.stderr:
        line = line.rstrip("\n")
        if line:
            tail.append(line)
            if len(tail) > 40:
                tail.pop(0)
        if on_progress:
            match = TIME_RE.search(line)
            if match and duration:
                h, m, s, frac = match.groups()
                elapsed = int(h) * 3600 + int(m) * 60 + int(s) + float(f"0.{frac}")
                on_progress(min(elapsed / duration, 1.0), line)
            elif on_progress:
                on_progress(-1.0, line)
    proc.stderr.close()
    proc.wait()
    run_encode.last_log_tail = tail  # type: ignore[attr-defined]
    return proc.returncode


run_encode.last_log_tail = []  # type: ignore[attr-defined]


def encode(
    ffmpeg: str, input_path: Path, output_path: Path, level: Level,
    duration: Optional[float] = None, overwrite: bool = False,
    on_progress: Optional[Callable[[float, str], None]] = None,
) -> EncodeResult:
    cmd = build_command(ffmpeg, input_path, output_path, level, overwrite=overwrite)
    rc = run_encode(cmd, duration, on_progress)
    tail = list(getattr(run_encode, "last_log_tail", []))
    if rc != 0:
        raise EncodeError(
            f"ffmpeg exited with code {rc}:\n" + "\n".join(tail[-10:])
        )
    out_size = output_path.stat().st_size if output_path.exists() else 0
    return EncodeResult(
        output_path=output_path,
        input_size=input_path.stat().st_size,
        output_size=out_size,
        returncode=rc,
        log_tail=tail,
    )
