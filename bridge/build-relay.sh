#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077

case "${1:-}" in
    '') name='Skydive Relay'
        set -- RelayCore.swift Relay.swift ;;
    --chat) name='SkydiveChat'
        set -- RelayCore.swift Conversation.swift Delivery.swift TaskTitles.swift TitleReplies.swift Reply.swift ;;
    --reader) name='SkydiveReader'
        set -- RelayCore.swift Delivery.swift Overlay.swift Reader.swift ;;
    *) echo 'Usage: ./build-relay.sh [--chat | --reader]' >&2; exit 1 ;;
esac
app=".build/$name.app"
executable=$(printf %s "$name" | tr -d ' ')
bin="Contents/MacOS/$executable"
target="$app/$bin"
if [ "$name" != 'Skydive Relay' ]; then target=".build/$name"; fi

# Avoid signing an unchanged app again. macOS ties Accessibility to its signature.
if [ -x "$target" ]; then
    current=true
    for source in "$@" build-relay.sh; do
        if [ ! "$target" -nt "$source" ]; then current=false; break; fi
    done
    if [ "$current" = true ]; then exit 0; fi
fi

mkdir -p .build
work=$(mktemp -d .build/relay.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
if [ "$name" != 'Skydive Relay' ]; then
    swiftc -O "$@" -o "$work/$name"
    mv "$work/$name" "$target"
    exit 0
fi
stage="$work/$name.app"
mkdir -p "$stage/Contents/MacOS"
cat > "$stage/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.skydivebridge.relay</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$executable</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc "$@" -o "$stage/$bin"
codesign --force --sign - "$stage"
codesign --verify --strict "$stage"
if [ -e "$app" ]; then mv "$app" "$work/old.app"; fi
if ! mv "$stage" "$app"; then
    if [ -d "$work/old.app" ]; then mv "$work/old.app" "$app"; fi
    exit 1
fi
