#!/bin/zsh
# Builds Murmur and updates ~/Applications/Murmur.app in place, then restarts it.
# Every build is signed with the same certificate, so macOS sees the same app each time:
# Accessibility, Microphone, Open at login and your settings all carry over.
# First time on a Mac: scripts/make-signing-cert.sh
set -euo pipefail
cd "${0:A:h}"
# SwiftUI needs full Xcode's toolchain; the Command Line Tools one lacks its macro plugins.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

identity="Murmur Local Signing"
app=~/Applications/Murmur.app
security find-identity -p codesigning | grep -q "$identity" \
    || { echo "No '$identity' certificate: run scripts/make-signing-cert.sh first."; exit 1; }

# Never restart Murmur in the middle of recording a meeting.
if grep -lq '"stage" : "recording"' ~/Library/Application\ Support/Murmur/Meetings/*/meeting.json 2>/dev/null \
    && pgrep -x Murmur >/dev/null && [[ -z "${FORCE:-}" ]]; then
    echo "A meeting is being recorded. Stop it first (or run FORCE=1 ./update.sh)."
    exit 1
fi

swift build -c release --product Murmur
bin=$(swift build -c release --show-bin-path)

pkill -x Murmur 2>/dev/null && sleep 0.5 || true # never overwrite a running binary
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp Murmur.icns "$app/Contents/Resources/"
# The accent colour (Color.brandFill), for the parts macOS draws itself, like the sidebar's selection.
xcrun actool Assets.xcassets --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 15.0 \
    --accent-color AccentColor --output-partial-info-plist /dev/null >/dev/null
cp "$bin/Murmur" "$app/Contents/MacOS/"
codesign --force --sign "$identity" --identifier local.murmur "$app"

open "$app" --args --quiet # --quiet: restart without opening the window
echo "Murmur updated and restarted."
