"""Interactive + scriptable command line interface for TeraCompressor."""

from __future__ import annotations

import argparse
import dataclasses
import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Optional

from . import __version__
from .core import (
    DEFAULT_OUTDIR,
    EncodeError,
    Level,
    LEVELS,
    ToolNotFound,
    build_command,
    custom_level,
    encode,
    find_tool,
    probe_duration,
    resolve_output_path,
    validate_crf,
    validate_preset,
)

BANNER = r"""
████████╗███████╗██████╗  █████╗
╚══██╔══╝██╔════╝██╔══██╗██╔══██╗
   ██║   █████╗  ██████╔╝███████║
   ██║   ██╔══╝  ██╔══██╗██╔══██║
   ██║   ███████╗██║  ██║██║  ██║
   ╚══╝   ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝
"""


def _color_enabled(stream) -> bool:
    return hasattr(stream, "isatty") and stream.isatty() and "NO_COLOR" not in os.environ


def clear_terminal() -> None:
    if not sys.stdout.isatty():
        return

    command = "cls" if os.name == "nt" else "clear"
    executable = shutil.which(command)
    if executable:
        try:
            result = subprocess.run(
                [executable], stdout=sys.stdout, stderr=subprocess.DEVNULL, check=False
            )
            if result.returncode == 0:
                return
        except OSError:
            pass

    sys.stdout.write("\033[3J\033[2J\033[H")
    sys.stdout.flush()


class Ui:
    def __init__(self, stream=sys.stdout):
        self.stream = stream
        self.c = _color_enabled(stream)

    def _p(self, text: str, code: str) -> str:
        return f"\033[{code}m{text}\033[0m" if self.c else text

    def banner(self) -> None:
        print(self._p(BANNER, "37;1"))
        print(self._p(f"  HEVC video compressor, powered by ffmpeg  (v{__version__})", "2"))
        print()

    def ok(self, msg: str) -> None:
        print(f"{self._p('[+]', '32')} {msg}")

    def info(self, msg: str) -> None:
        print(f"{self._p('[*]', '36')} {msg}")

    def warn(self, msg: str) -> None:
        print(f"{self._p('[!]', '33')} {msg}", file=sys.stderr)

    def err(self, msg: str) -> None:
        print(f"{self._p('[x]', '31')} {msg}", file=sys.stderr)

    def heading(self, msg: str) -> None:
        print(self._p(msg, "1"))


class CliError(Exception):
    """User-facing error, printed without a traceback."""


# ----------------------------------------------------------------- prompts

def clean_path(raw: str) -> str:
    raw = raw.strip()
    if len(raw) >= 2 and raw[0] == raw[-1] and raw[0] in "\"'":
        raw = raw[1:-1]
    return os.path.expanduser(os.path.expandvars(raw))


def prompt_input_path(ui: Ui, initial: Optional[str] = None) -> Path:
    while True:
        raw = initial if initial is not None else input("Video path: ")
        initial = None
        if not raw.strip():
            ui.warn("Please enter a path.")
            continue
        path = Path(clean_path(raw))
        if not path.is_file():
            ui.warn(f"File not found: {path}")
            continue
        return path


def prompt_output_dir(ui: Ui, initial: Optional[str] = None) -> Path:
    raw = initial if initial is not None else input(
        f"Hit Enter to continue with ({DEFAULT_OUTDIR}/) or paste a Out Dir: "
    )
    raw = raw.strip()
    if not raw:
        return DEFAULT_OUTDIR
    return Path(clean_path(raw))


def prompt_level(ui: Ui, initial: Optional[str] = None, movie: bool = False) -> Level:
    print()
    ui.heading("Compression Level:")
    shown = {k: as_movie(v) if movie else v for k, v in LEVELS.items()}
    print(f"  1. Recommended        ({shown['1'].describe()})")
    print(f"  2. Minimal Compression ({shown['2'].describe()})")
    print(f"  3. Max Compression    ({shown['3'].describe()})")
    print("  4. Custom")
    while True:
        choice = initial if initial is not None else input("Choice [1-4]: ")
        initial = None
        choice = choice.strip()
        if choice in LEVELS:
            return shown[choice]
        if choice == "4":
            return prompt_custom_level(ui, movie)
        ui.warn("Enter 1, 2, 3 or 4.")


def prompt_custom_level(ui: Ui, movie: bool = False) -> Level:
    while True:
        try:
            crf = validate_crf(input("CRF Level: "))
            break
        except ValueError as exc:
            ui.warn(str(exc))
    while True:
        try:
            preset = validate_preset(input("Preset Level (slow, medium, fast, faster): "))
            break
        except ValueError as exc:
            ui.warn(str(exc))
    if movie:
        return as_movie(custom_level(crf, preset, "copy", None))
    audio_codec = input("Audio(c:a): ").strip() or "copy"
    audio_bitrate = None
    if audio_codec.lower() != "copy":
        audio_bitrate = input("AudioBit(b:a): ").strip() or "128k"
    return custom_level(crf, preset, audio_codec, audio_bitrate)


def confirm(ui: Ui, prompt: str, default_yes: bool = True) -> bool:
    suffix = "[Y/n]" if default_yes else "[y/N]"
    answer = input(f"{prompt} {suffix} ").strip().lower()
    if not answer:
        return default_yes
    return answer in ("y", "yes")


def prompt_movie_mode(ui: Ui) -> bool:
    while True:
        answer = input("Is this a Movie or a Multi-Audio Video File? (y/n): ").strip().lower()
        if answer in ("y", "yes"):
            ui.ok("Entered in Movie Mode...")
            return True
        if answer in ("n", "no"):
            ui.info("Skipped Movie Mode...")
            return False
        ui.warn("Enter y or n.")


def as_movie(level: Level) -> Level:
    return dataclasses.replace(level, audio_codec="copy", audio_bitrate=None, movie=True)


# ------------------------------------------------------------------ progress

class ProgressBar:
    def __init__(self, ui: Ui, width: int = 30):
        self.ui = ui
        self.width = width
        self.last_pct = -1
        self.spinner = "|/-\\"
        self.spin_i = 0

    def update(self, fraction: float, _line: str) -> None:
        if not self.ui.stream.isatty():
            return
        if fraction < 0:
            self.spin_i = (self.spin_i + 1) % len(self.spinner)
            sys.stdout.write(f"\r  encoding... {self.spinner[self.spin_i]}  ")
            sys.stdout.flush()
            return
        pct = int(fraction * 100)
        if pct == self.last_pct:
            return
        self.last_pct = pct
        filled = int(self.width * fraction)
        bar = "#" * filled + "-" * (self.width - filled)
        sys.stdout.write(f"\r  [{bar}] {pct:3d}%  ")
        sys.stdout.flush()

    def finish(self) -> None:
        if self.ui.stream.isatty():
            sys.stdout.write("\r" + " " * (self.width + 20) + "\r")
            sys.stdout.flush()


def human_size(n: int) -> str:
    size = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if size < 1024 or unit == "TB":
            return f"{size:.1f} {unit}" if unit != "B" else f"{int(size)} B"
        size /= 1024
    return f"{size:.1f} TB"


# ---------------------------------------------------------------------- run

def run_interactive(args: argparse.Namespace, ui: Ui) -> int:
    if sys.stdout.isatty():
        clear_terminal()
        ui.banner()

    input_path = prompt_input_path(ui, args.input)
    out_dir = prompt_output_dir(ui, args.outdir)
    movie = args.movie
    if (not movie and input_path.suffix.lower() == ".mkv"
            and not args.yes and sys.stdin.isatty()):
        movie = prompt_movie_mode(ui)
    level = prompt_level(ui, args.level, movie)
    if movie:
        level = as_movie(level)

    try:
        ffmpeg = find_tool("ffmpeg", "TERA_FFMPEG")
        ffprobe = find_tool("ffprobe", "TERA_FFPROBE")
    except ToolNotFound as exc:
        raise CliError(str(exc)) from exc

    output_path = resolve_output_path(input_path, out_dir, ".mkv" if level.movie else ".mp4")
    cmd = build_command(ffmpeg, input_path, output_path, level)

    print()
    ui.heading("Ready to compress")
    print(f"  input   : {input_path}")
    print(f"  output  : {output_path}")
    print(f"  level   : {level.label} ({level.describe()})")
    print(f"  command : {' '.join(shlex.quote(c) for c in cmd)}")
    print()

    if not args.yes and sys.stdin.isatty():
        if not confirm(ui, "Start compressing?"):
            ui.info("cancelled, nothing was encoded")
            return 1

    duration = probe_duration(ffprobe, input_path)
    bar = ProgressBar(ui)
    print()
    ui.info(f"Compressing with {level.label}...")
    try:
        result = encode(ffmpeg, input_path, output_path, level,
                        duration=duration, on_progress=bar.update)
    except EncodeError as exc:
        bar.finish()
        raise CliError(str(exc)) from exc
    finally:
        bar.finish()

    print()
    ui.ok(f"saved: {result.output_path}")
    saved_pct = result.ratio_saved * 100
    print(f"  {human_size(result.input_size)} -> {human_size(result.output_size)}"
          f"  ({saved_pct:+.1f}% size change)" if saved_pct < 0 else
          f"  {human_size(result.input_size)} -> {human_size(result.output_size)}"
          f"  ({saved_pct:.1f}% smaller)")
    return 0


# --------------------------------------------------------------------- argv

def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="tera",
        description="Compress a video to HEVC (H.265) with ffmpeg, interactively or via flags.",
    )
    p.add_argument("-V", "--version", action="version", version=f"TeraCompressor {__version__}")
    p.add_argument("-i", "--input", metavar="FILE", help="video to compress")
    p.add_argument("-o", "--outdir", metavar="DIR",
                   help=f"output directory (default: {DEFAULT_OUTDIR})")
    p.add_argument("-l", "--level", metavar="1-4", choices=("1", "2", "3", "4"),
                   help="compression level; 4 = custom (needs --crf/--preset/--audio)")
    p.add_argument("--crf", type=int, metavar="N", help="custom: CRF value (0-51)")
    p.add_argument("--preset", metavar="NAME", help="custom: x265 preset")
    p.add_argument("--audio", metavar="CODEC", help="custom: audio codec, or 'copy'")
    p.add_argument("--audio-bitrate", metavar="RATE", help="custom: audio bitrate (e.g. 128k)")
    p.add_argument("--movie", action="store_true",
                   help="keep all audio/subtitle tracks, output MKV")
    p.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    return p


def resolve_noninteractive_level(args: argparse.Namespace) -> Optional[Level]:
    if args.level in (None,):
        return None
    if args.level != "4":
        return LEVELS[args.level]
    if args.crf is None or not args.preset:
        raise CliError("--level 4 (custom) needs --crf and --preset "
                       "(and --audio, --audio-bitrate if not 'copy')")
    crf = validate_crf(str(args.crf))
    preset = validate_preset(args.preset)
    return custom_level(crf, preset, args.audio or "copy", args.audio_bitrate)


def main(argv: Optional[list] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(sys.argv[1:] if argv is None else argv)
    ui = Ui()

    try:
        # Fully non-interactive only once every needed value is already given.
        if args.input and args.level and (args.yes or not sys.stdin.isatty()):
            level = resolve_noninteractive_level(args) or LEVELS[args.level]
            input_path = Path(clean_path(args.input))
            if not input_path.is_file():
                raise CliError(f"File not found: {input_path}")
            out_dir = Path(clean_path(args.outdir)) if args.outdir else DEFAULT_OUTDIR
            ffmpeg = find_tool("ffmpeg", "TERA_FFMPEG")
            ffprobe = find_tool("ffprobe", "TERA_FFPROBE")
            if args.movie:
                level = as_movie(level)
            output_path = resolve_output_path(input_path, out_dir, ".mkv" if level.movie else ".mp4")
            duration = probe_duration(ffprobe, input_path)
            bar = ProgressBar(ui)
            ui.info(f"Compressing with {level.label}...")
            try:
                result = encode(ffmpeg, input_path, output_path, level,
                                duration=duration, on_progress=bar.update)
            finally:
                bar.finish()
            ui.ok(f"saved: {result.output_path}")
            return 0

        return run_interactive(args, ui)
    except CliError as exc:
        ui.err(str(exc))
        return 1
    except ToolNotFound as exc:
        ui.err(str(exc))
        return 1
    except (KeyboardInterrupt, EOFError):
        print()
        return 130
    except OSError as exc:
        ui.err(f"{exc.__class__.__name__}: {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())


