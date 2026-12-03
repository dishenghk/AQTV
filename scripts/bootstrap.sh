#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/Vendor"

KSPLAYER_REPO="https://github.com/kingslay/KSPlayer.git"
KSPLAYER_COMMIT="bdfa2da39bb18865b317c4ffd08cdef5f8efc043"

FFMPEGKIT_REPO="https://github.com/kingslay/FFmpegKit.git"
FFMPEGKIT_COMMIT="b80cde8f476bbc374310e9a34e2cf17104705030"

mkdir -p "$VENDOR_DIR"

clone_pinned() {
  local name="$1"
  local repo="$2"
  local commit="$3"
  local dest="$VENDOR_DIR/$name"

  if [ -d "$dest/.git" ]; then
    echo "==> [$name] already exists, checking out pinned commit $commit..."
    git -C "$dest" fetch --depth 1 origin "$commit" || true
    git -C "$dest" checkout "$commit"
  else
    echo "==> Cloning $name @ $commit..."
    git clone "$repo" "$dest"
    git -C "$dest" checkout "$commit"
  fi
}

clone_pinned "FFmpegKit" "$FFMPEGKIT_REPO" "$FFMPEGKIT_COMMIT"
clone_pinned "KSPlayer" "$KSPLAYER_REPO" "$KSPLAYER_COMMIT"

SECRETS_FILE="$ROOT_DIR/AQTV/Resources/QuarkSecrets.plist"
EXAMPLE_FILE="$ROOT_DIR/AQTV/Resources/QuarkSecrets.example.plist"
if [ ! -f "$SECRETS_FILE" ] && [ -f "$EXAMPLE_FILE" ]; then
  echo "==> Note: $SECRETS_FILE not found."
  echo "    You can build & test Demo Mode immediately, or copy:"
  echo "    cp AQTV/Resources/QuarkSecrets.example.plist AQTV/Resources/QuarkSecrets.plist"
fi

if command -v xcodegen >/dev/null 2>&1; then
  echo "==> Running xcodegen generate..."
  (cd "$ROOT_DIR" && xcodegen generate)
else
  echo "==> xcodegen not found. Install it with: brew install xcodegen"
fi

echo "==> Bootstrap complete."
