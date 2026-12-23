#!/bin/bash
set -euo pipefail

if command -v ffmpeg >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1; then
  echo "ffmpeg already available: $(ffmpeg -version | head -1)"
  exit 0
fi

install_dir="${FFMPEG_INSTALL_DIR:-$HOME/.local/bin}"
mkdir -p "$install_dir"

if [ "$(uname -m)" = "x86_64" ]; then
  # Homebrew no longer publishes current Intel bottles for the CI image quickly
  # enough to be useful. Use the widely used static Evermeet macOS binaries,
  # pinned by archive SHA-256, solely as test tooling.
  ffmpeg_version="9.1"
  ffmpeg_sha="9962f7b3c01af9ac89673c91df9ef998343a280ac0857c295e2d2a301820598a"
  ffprobe_sha="fe81b028c213d6387a5c6b315692b3ceddcd31eb6dae55bbcae257a862573918"
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' EXIT
  cd "$workdir"
  curl -fL --connect-timeout 20 --max-time 180 --retry 3 -o "ffmpeg-${ffmpeg_version}.zip" "https://evermeet.cx/ffmpeg/ffmpeg-${ffmpeg_version}.zip"
  curl -fL --connect-timeout 20 --max-time 180 --retry 3 -o "ffprobe-${ffmpeg_version}.zip" "https://evermeet.cx/ffmpeg/ffprobe-${ffmpeg_version}.zip"
  printf '%s  %s\n' "$ffmpeg_sha" "ffmpeg-${ffmpeg_version}.zip" | shasum -a 256 -c -
  printf '%s  %s\n' "$ffprobe_sha" "ffprobe-${ffmpeg_version}.zip" | shasum -a 256 -c -
  unzip -q -o "ffmpeg-${ffmpeg_version}.zip"
  unzip -q -o "ffprobe-${ffmpeg_version}.zip"
  cp ffmpeg ffprobe "$install_dir/"
else
  export HOMEBREW_NO_AUTO_UPDATE=1
  export HOMEBREW_NO_INSTALL_UPGRADE=1
  export HOMEBREW_NO_INSTALL_CLEANUP=1
  brew install ffmpeg
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$install_dir" >> "$GITHUB_PATH"
fi
export PATH="$install_dir:$PATH"
command -v ffmpeg
command -v ffprobe
ffmpeg -version | head -1
ffprobe -version | head -1
