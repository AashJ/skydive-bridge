#!/bin/sh
# Internal transport. The caller holds the CLI lock for the whole conversation.
set -eu
umask 077
mode=$1
shift
app="$PWD/.build/Skydive Relay.app"
bin="$app/Contents/MacOS/SkydiveRelay"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$mode" in
    --check|--setup)
        [ "$#" -eq 0 ] || { echo "$mode takes no prompt." >&2; exit 1; }
        : > "$work/input" ;;
    *)
        if [ "$#" -gt 0 ]; then printf %s "$*" > "$work/input"
        elif [ ! -t 0 ]; then cat > "$work/input"
        else echo 'Supply a prompt or pipe one to ./bridge/ask.' >&2; exit 1
        fi ;;
esac

if [ "$mode" = --dry-run ]; then
    "$bin" --dry-run < "$work/input"
    exit 0
fi

launch_relay() {
    : > "$work/output"
    open -W -n -g --stdin "$work/input" --stdout "$work/output" "$app" --args "$1" 2>"$work/launch" || {
        # Short checks can exit before open attaches to the PID.
        if [ ! -s "$work/output" ]; then
            cat "$work/launch" >&2
            echo 'Could not confirm launch. Check Skydive before retrying.' >&2
            exit 1
        fi
    }
}

if [ "$mode" = --submit ]; then
    # Both preparation modes stop before Return. If the helper lost activation
    # during the handoff, a fresh instance checks focus and text.
    launch_relay --prepare
    if grep -qxF 'STOP  Could not release the backdrop.' "$work/output" &&
        ! grep -Eq '^(ATTEMPTED|SUBMITTED) ' "$work/output"; then
        echo 'Restoring Skydive keyboard focus.'
        launch_relay --resume-focus
    fi
    if ! grep -q '^DRAFT ' "$work/output" ||
        grep -Eq '^(STOP|ATTEMPTED|SUBMITTED) ' "$work/output"; then
        cat "$work/output" >&2
        exit 1
    fi
fi

# Only this call may send Return. Never retry it.
launch_relay "$mode"
cat "$work/output"
case "$mode" in
    --submit)
        if grep -q '^DRAFT ' "$work/output"; then exit 2; fi
        grep -q '^SUBMITTED ' "$work/output" ;;
    --draft) grep -q '^DRAFT ' "$work/output" ;;
    --check) grep -q '^READY ' "$work/output" ;;
    --setup) grep -q '^SETUP ' "$work/output" ;;
esac
