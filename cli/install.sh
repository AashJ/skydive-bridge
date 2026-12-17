#!/bin/sh
set -eu
cd "$(dirname "$0")"
node -e 'if (Number(process.versions.node.split(".")[0]) < 20) process.exit(1)' || {
    echo "Install Node.js 20 or later first." >&2
    exit 1
}
mkdir -p "$HOME/.local/bin"
for name in skybridge skydive; do
    dest="$HOME/.local/bin/$name"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        if [ ! "$dest" -ef "$PWD/skybridge" ]; then
            echo "Existing $dest left untouched." >&2
            if [ "$name" = skybridge ]; then exit 1; fi
        fi
    else
        ln -s "$PWD/skybridge" "$dest"
    fi
done
"$HOME/.local/bin/skybridge" --help
