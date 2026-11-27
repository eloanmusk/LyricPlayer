#!/bin/bash
# Builds "Lyric Player.app" into ./dist  — native Swift, no Xcode project needed.
# Requirements: Xcode Command Line Tools  (xcode-select --install)
set -e
cd "$(dirname "$0")"

APP="dist/Lyric Player.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Command Line Tools first:  xcode-select --install"
  exit 1
fi

ARCH="$(uname -m)"                       # x86_64 on your Intel Mac, arm64 on Apple Silicon
SDK="$(xcrun --sdk macosx --show-sdk-path)"

echo "→ Compiling (${ARCH}, optimised)…"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -suppress-warnings \
  -target "${ARCH}-apple-macos11.0" -sdk "$SDK" \
  -framework AppKit -framework AVFoundation -framework MediaPlayer \
  -framework CoreImage -framework QuartzCore -framework MediaToolbox -framework AudioToolbox \
  Sources/*.swift \
  -o "$APP/Contents/MacOS/LyricPlayer"

cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc sign so macOS is happy launching it locally
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "(codesign skipped)"
touch "$APP"

echo
echo "✓ Built:  $APP"
echo "  Drag it into /Applications, or run:  open \"$APP\""
if ! command -v yt-dlp >/dev/null 2>&1; then
  echo
  echo "Note: YouTube streaming needs yt-dlp →  brew install yt-dlp"
fi
