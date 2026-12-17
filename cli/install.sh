#!/bin/sh
set -eu
CDPATH='' cd "$(dirname "$0")/.."
root=$(pwd -P)

usage() {
    echo 'Usage: ./cli/install.sh [--skill [all|claude|codex|gemini]]'
    echo 'Installs skybridge and the skydive alias in ~/.local/bin.'
    echo 'Use --skill for all three agents or name one agent after --skill.'
    echo 'Claude Code uses ~/.claude/skills. Codex and Gemini CLI share ~/.agents/skills.'
}

target=none
case "$#:${1-}" in
    0:) ;;
    1:--help|1:-h) usage; exit 0 ;;
    1:--skill) target=all ;;
    2:--skill)
        case "$2" in
            all|claude|codex|gemini) target=$2 ;;
            *) usage >&2; exit 1 ;;
        esac ;;
    *) usage >&2; exit 1 ;;
esac

node -e 'if (Number(process.versions.node.split(".")[0]) < 20) process.exit(1)' || {
    echo "Install Node.js 20 or later first." >&2
    exit 1
}
bin="$HOME/.local/bin"
skill="$root/.agents/skills/skydive"
set --
case "$target" in
    all|claude) set -- "$@" "$HOME/.claude/skills/skydive" ;;
esac
case "$target" in
    all|codex|gemini) set -- "$@" "$HOME/.agents/skills/skydive" ;;
esac
if [ "$#" -gt 0 ] && [ ! -r "$skill/SKILL.md" ]; then
    echo "Missing $skill/SKILL.md. Use a complete checkout." >&2
    exit 1
fi

# Check required destinations before changing anything. Also protect broken links.
available() {
    if [ -e "$2" ] || [ -L "$2" ]; then
        if [ ! "$2" -ef "$1" ]; then
            echo "Existing $2 left untouched." >&2
            return 1
        fi
    fi
}
link_once() {
    if [ ! "$2" -ef "$1" ]; then
        mkdir -p "$(dirname "$2")"
        ln -s "$1" "$2"
    fi
    echo "Ready: $2"
}

available "$root/cli/skybridge" "$bin/skybridge"
for dest in "$@"; do
    available "$skill" "$dest"
done
link_once "$root/cli/skybridge" "$bin/skybridge"
if available "$root/cli/skybridge" "$bin/skydive"; then
    link_once "$root/cli/skybridge" "$bin/skydive"
else
    echo 'Use skybridge instead of skydive.' >&2
fi
for dest in "$@"; do
    link_once "$skill" "$dest"
done
"$bin/skybridge" --help >/dev/null
echo 'If needed, add ~/.local/bin to PATH.'
echo 'From the checkout, run ./bridge/ask --setup for Accessibility access, then skybridge check.'
