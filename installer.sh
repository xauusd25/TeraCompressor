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
#    --update      update TeraCompressor
#    --uninstall   remove TeraCompressor
#    -h, --help    show this help
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

REPO="xauusd25/TeraCompressor"
BRANCH="${TERA_BRANCH:-main}"
TARBALL_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"

ACTION="install"
SKIP_FFMPEG=0

# ── plain output ──────────────────────────────────────────────────────────────
TOTAL=5
STEP=0

banner() {
  cat <<'LOGO'
████████╗███████╗██████╗  █████╗
╚══██╔══╝██╔════╝██╔══██╗██╔══██╗
   ██║   █████╗  ██████╔╝███████║
   ██║   ██╔══╝  ██╔══██╗██╔══██║
   ██║   ███████╗██║  ██║██║  ██║
   ╚═╝   ╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝
LOGO
  printf 'TeraCompressor installer\n\n'
}

clear_terminal() {
  [ -t 1 ] || return 0
  if command -v clear >/dev/null 2>&1 && clear; then
    return 0
  fi
  printf '\033[3J\033[2J\033[H'
}

info() { printf '%s\n' "$1"; }
warn() { printf 'Warning: %s\n' "$1" >&2; }
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }

render_progress() {
  local percent="$1" msg="$2" width=20 filled bar='' i
  filled=$((percent * width / 100))
  for ((i = 0; i < width; i++)); do
    if [ "$i" -lt "$filled" ]; then bar+='#'; else bar+='-'; fi
  done
  printf '\r\033[K[%s] %3d%%  %s' "$bar" "$percent" "$msg"
}

run_step() { # run_step "message" command args...
  local msg="$1" rc=0
  shift
  if [ -t 1 ]; then
    render_progress "$((STEP * 100 / TOTAL))" "$msg"
  else
    printf '%s... ' "$msg"
  fi

  if "$@" >/dev/null; then
    STEP=$((STEP + 1))
    if [ -t 1 ]; then
      render_progress "$((STEP * 100 / TOTAL))" "$msg"
    else
      printf 'done\n'
    fi
  else
    rc=$?
    if [ -t 1 ]; then printf '\n' >&2; fi
    printf '%s (failed)\n' "$msg" >&2
    return "$rc"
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

ask_action() {
  [ "$ACTION" = "install" ] || return 0
  detect_platform
  [ -x "$BIN_DIR/tera" ] || return 0

  if [ -t 1 ] && [ -r /dev/tty ]; then
    printf 'TeraCompressor is already installed.\n'
    printf 'Choose an action: [1] Update  [2] Uninstall  [3] Exit: '
    local choice="1"
    read -r choice < /dev/tty || choice="1"
    case "$choice" in
      2) ACTION="uninstall" ;;
      3) exit 0 ;;
      *) ACTION="update" ;;
    esac
  else
    ACTION="update"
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
}

setup_storage() {
  if [ "$PLATFORM" = "termux" ] && [ ! -d "$HOME/storage/downloads" ]; then
    termux-setup-storage || warn "run 'termux-setup-storage' manually"
  fi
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
    return
  fi

  [ -n "$PM" ] || fail "No supported package manager found. Install manually: ${missing[*]}"

  if [ -n "$SUDO" ]; then
    info "sudo is needed to install packages"
    sudo -v || fail "sudo authentication failed"
  elif [ "$PLATFORM" = "linux" ] && [ "$(id -u)" -ne 0 ]; then
    fail "Need root or sudo to install: ${missing[*]}"
  fi

  pm_install "${missing[@]}" >/dev/null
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
  warn "${BIN_DIR} is not in your PATH. Add this line to ~/.bashrc or ~/.zshrc:"
  printf '  export PATH="%s:$PATH"\n' "$BIN_DIR"
}

do_install() {
  clear_terminal
  banner
  run_step "Checking system" check_system
  setup_storage
  run_step "Checking dependencies" ensure_deps
  run_step "Downloading source" fetch_source
  run_step "Creating the tera command" write_launcher
  run_step "Verifying installation" verify
  if [ -t 1 ]; then printf '\n'; fi

  printf 'Platform: %s%s\n' "$PLATFORM" "${PM:+ ($PM)}"
  printf 'Install directory: %s\n' "$INSTALL_DIR"
  printf 'Command directory: %s\n\n' "$BIN_DIR"
  printf 'TeraCompressor installed (%s)\n' "$("$BIN_DIR/tera" --version)"
  path_hint
  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo
    warn "ffmpeg still not found on PATH - tera will tell you this each run until it is."
  fi
  echo
  printf 'Usage:\n'
  printf '  tera                          # interactive\n'
  printf '  tera -i clip.mp4 -l 1 -y      # recommended settings\n'
  printf '  tera -i clip.mp4 -l 4 --crf 26 --preset fast --audio copy -y\n'
  printf '  tera --help\n\n'
}

do_uninstall() {
  clear_terminal
  banner
  detect_platform
  printf 'Removing TeraCompressor...\n'
  rm -rf "$INSTALL_DIR"
  rm -f "$BIN_DIR/tera"
  printf 'TeraCompressor removed.\n'
}

# ── main ──────────────────────────────────────────────────────────────────────
for arg in "$@"; do
  case "$arg" in
    --update)     ACTION="update" ;;
    --uninstall)  ACTION="uninstall" ;;
    --no-ffmpeg)  SKIP_FFMPEG=1 ;;
    -h | --help)  usage; exit 0 ;;
    *)            fail "Unknown option: $arg (try --help)" ;;
  esac
done

ask_action
if [ "$ACTION" = "uninstall" ]; then do_uninstall; else do_install; fi

