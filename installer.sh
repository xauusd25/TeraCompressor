#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────────────────────
#  TeraCompressor installer  ·  Termux · Linux · macOS
#
#  Install:    curl -fsSL https://raw.githubusercontent.com/xauusd25/TeraCompressor/main/installer.sh | bash
#  Update:     run the same command again
#  Uninstall:  curl -fsSL https://raw.githubusercontent.com/xauusd25/TeraCompressor/main/installer.sh | bash -s -- --uninstall
#
#  Options:
#    --no-ffmpeg   skip installing ffmpeg (assume it's already on PATH)
#    --uninstall   remove TeraCompressor
#    -h, --help    show this help
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

REPO="xauusd25/TeraCompressor"
BRANCH="${TERA_BRANCH:-main}"
TARBALL_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"

ACTION="install"
SKIP_FFMPEG=0

# ── colors ────────────────────────────────────────────────────────────────────
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'
  CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; DIM=$'\033[2m'; RST=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; CYAN=""; BOLD=""; DIM=""; RST=""
fi

COLS="$(tput cols 2>/dev/null || echo 80)"
case "$COLS" in ''|*[!0-9]*) COLS=80 ;; esac

LOG="$(mktemp)"
cleanup() {
  [ -t 1 ] && printf '\033[?25h'
  rm -f "$LOG"
}
trap cleanup EXIT
[ -t 1 ] && printf '\033[?25l'

# ── ui helpers ────────────────────────────────────────────────────────────────
# Bash's ${#string} counts bytes, not characters, under a non-UTF-8 locale
# (common on minimal/Termux/POSIX-locale shells) - that would miscenter any
# line with multi-byte box-drawing glyphs. Measure with python3 instead,
# which we require anyway, so centering is correct regardless of locale.
strwidth() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys; print(len(sys.argv[1]))' "$1"
  else
    printf '%s' "$1" | wc -m
  fi
}

center() { # center "plain text" ["colored text"]
  local plain="$1" colored="${2:-$1}" pad width
  width="$(strwidth "$plain")"
  case "$width" in ''|*[!0-9]*) width=${#plain} ;; esac
  pad=$(( (COLS - width) / 2 ))
  if [ "$pad" -lt 0 ]; then pad=0; fi
  printf '%*s%s\n' "$pad" "" "$colored"
}

banner() {
  echo
  if [ "$COLS" -ge 40 ]; then
    local line
    while IFS= read -r line; do
      center "$line" "${CYAN}${BOLD}${line}${RST}"
    done <<'LOGO'
████████╗███████╗██████╗  █████╗
╚══██╔══╝██╔════╝██╔══██╗██╔══██╗
   ██║   █████╗  ██████╔╝███████║
   ██║   ██╔══╝  ██╔══██╗██╔══██║
   ██║   ███████╗██║  ██║██║  ██║
   ╚═╝   ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝
LOGO
  else
    center "══ TERA ══" "${CYAN}${BOLD}══ TERA ══${RST}"
  fi
  echo
  center "COMPRESSOR" "${BOLD}COMPRESSOR${RST}"
  echo
  center "HEVC video compressor, powered by ffmpeg" "${DIM}HEVC video compressor, powered by ffmpeg${RST}"
  center "github.com/${REPO}" "${DIM}github.com/${REPO}${RST}"
  echo
}

TOTAL=5
STEP=0
step() {
  STEP=$((STEP + 1))
  local width=20 filled=$((STEP * 20 / TOTAL)) bar="" i
  for ((i = 0; i < width; i++)); do
    if [ "$i" -lt "$filled" ]; then bar+="█"; else bar+="░"; fi
  done
  printf '\n%s[%s]%s %d/%d  %s%s%s\n' "$CYAN" "$bar" "$RST" "$STEP" "$TOTAL" "$BOLD" "$1" "$RST"
}

info() { printf '  %s•%s %s\n' "$CYAN" "$RST" "$1"; }
warn() { printf '  %s!%s %s\n' "$YELLOW" "$RST" "$1"; }
fail() { printf '\n  %s✘%s %s\n\n' "$RED" "$RST" "$1" >&2; exit 1; }

SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
run_step() { # run_step "message" command args...
  local msg="$1" pid i=0 rc=0
  shift
  "$@" >>"$LOG" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r  %s%s%s %s' "$CYAN" "${SPIN[i % 10]}" "$RST" "$msg"
    i=$((i + 1))
    sleep 0.08
  done
  wait "$pid" || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '\r\033[K  %s✔%s %s\n' "$GREEN" "$RST" "$msg"
  else
    printf '\r\033[K  %s✘%s %s\n' "$RED" "$RST" "$msg"
    echo "${DIM}── last log lines ──${RST}" >&2
    tail -n 15 "$LOG" >&2 || true
    exit 1
  fi
}

usage() {
  sed -n '2,12p' "${BASH_SOURCE[0]:-$0}" 2>/dev/null | sed 's/^# \{0,1\}//' || true
}

# ── platform ──────────────────────────────────────────────────────────────────
PLATFORM=""; PM=""; SUDO=""; INSTALL_DIR=""; BIN_DIR=""; SCRIPT_DIR=""

detect_platform() {
  local uname_s
  uname_s="$(uname -s)"
  if [ -n "${PREFIX:-}" ] && [[ "$PREFIX" == *com.termux* ]]; then
    PLATFORM="termux"; PM="pkg"
    BIN_DIR="$PREFIX/bin"
  elif [ "$uname_s" = "Darwin" ]; then
    PLATFORM="macos"; PM="brew"
    BIN_DIR="$HOME/.local/bin"
  elif [ "$uname_s" = "Linux" ]; then
    PLATFORM="linux"
    BIN_DIR="$HOME/.local/bin"
    local p
    for p in apt-get dnf pacman zypper apk; do
      if command -v "$p" >/dev/null 2>&1; then PM="$p"; break; fi
    done
  else
    fail "Unsupported OS: $uname_s (Windows users: see install.ps1 in the repo)"
  fi
  INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/tera-compressor"

  if [ "$PLATFORM" != "termux" ] && [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  fi

  if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  fi
}

pkg_name() { # generic name -> package name for $PM
  case "$1:$PM" in
    python3:pkg | python3:pacman | python3:brew) echo "python" ;;
    *) echo "$1" ;;
  esac
}

pm_install() {
  # shellcheck disable=SC2086  # $SUDO is intentionally unquoted (may be empty)
  case "$PM" in
    pkg)     pkg install -y "$@" ;;
    apt-get) $SUDO apt-get update -y && $SUDO apt-get install -y "$@" ;;
    dnf)     $SUDO dnf install -y "$@" ;;
    pacman)  $SUDO pacman -S --noconfirm --needed "$@" ;;
    zypper)  $SUDO zypper --non-interactive install "$@" ;;
    apk)     $SUDO apk add "$@" ;;
    brew)    brew install "$@" ;;
    *)       return 1 ;;
  esac
}

# ── steps ─────────────────────────────────────────────────────────────────────
check_system() {
  detect_platform
  info "platform      : ${BOLD}${PLATFORM}${RST}${PM:+ (${PM})}"
  info "install dir   : ${INSTALL_DIR}"
  info "launcher dir  : ${BIN_DIR}"
}

ensure_deps() {
  local missing=() need
  for need in python3 curl tar; do
    command -v "$need" >/dev/null 2>&1 || missing+=("$(pkg_name "$need")")
  done
  if [ "$SKIP_FFMPEG" -eq 0 ] && ! command -v ffmpeg >/dev/null 2>&1; then
    missing+=("ffmpeg")
  fi

  if [ "${#missing[@]}" -eq 0 ]; then
    printf '  %s✔%s python3, curl, tar, ffmpeg present\n' "$GREEN" "$RST"
    return
  fi

  [ -n "$PM" ] || fail "No supported package manager found. Install manually: ${missing[*]}"

  if [ -n "$SUDO" ]; then
    info "sudo is needed to install packages"
    sudo -v || fail "sudo authentication failed"
  elif [ "$PLATFORM" = "linux" ] && [ "$(id -u)" -ne 0 ]; then
    fail "Need root or sudo to install: ${missing[*]}"
  fi

  run_step "Installing ${missing[*]}" pm_install "${missing[@]}"
}

fetch_source() {
  local tmp
  tmp="$(mktemp -d)"
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/tera_compressor/__init__.py" ]; then
    cp -R "$SCRIPT_DIR/tera_compressor" "$tmp/"
  else
    curl -fsSL "$TARBALL_URL" | tar -xz -C "$tmp" --strip-components=1
  fi
  [ -f "$tmp/tera_compressor/__init__.py" ] || { echo "downloaded archive has an unexpected layout"; return 1; }
  rm -rf "$INSTALL_DIR"
  mkdir -p "$INSTALL_DIR"
  cp -R "$tmp/tera_compressor" "$INSTALL_DIR/"
  find "$INSTALL_DIR" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
  rm -rf "$tmp"
}

write_launcher() {
  mkdir -p "$BIN_DIR"
  cat >"$BIN_DIR/tera" <<LAUNCHER
#!/usr/bin/env sh
# tera launcher (generated by installer.sh)
PYTHONPATH="$INSTALL_DIR\${PYTHONPATH:+:\$PYTHONPATH}"
export PYTHONPATH
exec python3 -m tera_compressor "\$@"
LAUNCHER
  chmod +x "$BIN_DIR/tera"
}

verify() {
  "$BIN_DIR/tera" --version
}

path_hint() {
  case ":$PATH:" in
    *":$BIN_DIR:"*) return ;;
  esac
  echo
  warn "${BIN_DIR} is not in your PATH. Add it with:"
  printf '      %sexport PATH="%s:$PATH"%s\n' "$BOLD" "$BIN_DIR" "$RST"
  printf '    (put that line in ~/.bashrc or ~/.zshrc to make it permanent)\n'
}

do_install() {
  banner
  step "Checking system";       check_system
  step "Checking dependencies"; ensure_deps
  step "Downloading TeraCompressor"; run_step "Fetching source (${BRANCH})" fetch_source
  step "Installing launcher";   run_step "Creating the tera command" write_launcher
  step "Verifying";             run_step "Running tera --version" verify

  echo
  printf '  %s✔ TeraCompressor installed%s  (%s)\n' "$GREEN$BOLD" "$RST" "$("$BIN_DIR/tera" --version)"
  path_hint
  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo
    warn "ffmpeg still not found on PATH - tera will tell you this each run until it is."
  fi
  echo
  printf '  %sUsage%s\n' "$BOLD" "$RST"
  printf '    tera                          %s# interactive: asks for path, out dir, level%s\n' "$DIM" "$RST"
  printf '    tera -i clip.mp4 -l 1 -y      %s# Recommended, no prompts%s\n' "$DIM" "$RST"
  printf '    tera -i clip.mp4 -l 4 --crf 26 --preset fast --audio copy -y\n'
  printf '    tera --help\n\n'
}

do_uninstall() {
  banner
  detect_platform
  rm -rf "$INSTALL_DIR"
  rm -f "$BIN_DIR/tera"
  printf '  %s✔ TeraCompressor removed%s\n\n' "$GREEN$BOLD" "$RST"
}

# ── main ──────────────────────────────────────────────────────────────────────
for arg in "$@"; do
  case "$arg" in
    --uninstall)  ACTION="uninstall" ;;
    --no-ffmpeg)  SKIP_FFMPEG=1 ;;
    -h | --help)  usage; exit 0 ;;
    *)            fail "Unknown option: $arg (try --help)" ;;
  esac
done

if [ "$ACTION" = "uninstall" ]; then do_uninstall; else do_install; fi
