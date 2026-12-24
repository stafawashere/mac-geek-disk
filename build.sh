#!/bin/zsh
# Builds Mac Geek Disk.app into ~/Applications and the mac-geek-disk command into ~/.local/bin.
# Usage: ./build.sh [--open]
set -euo pipefail
here=${0:A:h}
scratch="$HOME/Library/Developer/mac-geek-disk/build"
app="$HOME/Applications/Mac Geek Disk.app"

swift build -c release --package-path "$here" --scratch-path "$scratch"
identity=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development: [^"]*"' | tr -d '"' || true)

staged=$(mktemp -d)/"Mac Geek Disk.app"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources"
cp "$scratch/release/MacGeekDiskApp" "$staged/Contents/MacOS/MacGeekDiskApp"
cp "$here/Info.plist" "$staged/Contents/Info.plist"
cp "$here/Resources/Assets.car" "$here/Resources/AppIcon.icns" "$staged/Contents/Resources/"
xattr -cr "$staged"
codesign --force --sign "${identity:--}" "$staged"

mkdir -p "$HOME/Applications" "$HOME/.local/bin"
rm -rf "$app"
mv "$staged" "$app"
install -m 755 "$scratch/release/mac-geek-disk" "$HOME/.local/bin/mac-geek-disk"
echo "installed $app and $HOME/.local/bin/mac-geek-disk"

if [[ " $* " == *" --open "* ]]; then open "$app"; fi
