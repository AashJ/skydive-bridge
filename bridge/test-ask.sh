#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Build the current sources without replacing the user's approved app.
cp ask deliver.sh build-relay.sh Relay.swift RelayCore.swift RelayTests.swift \
    Conversation.swift Delivery.swift Reply.swift TaskTitles.swift TitleReplies.swift TitleTests.swift \
    Overlay.swift OverlayTests.swift Reader.swift "$work/"
cd "$work"
roundtrip() {
    printf %s "$1" > "$work/request"
    ./ask --dry-run "$1" > "$work/result"
    cmp "$work/request" "$work/result"
    ./ask --dry-run < "$work/request" > "$work/result"
    cmp "$work/request" "$work/result"
}
roundtrip 'Open Calculator and enter 72631.'
./build-relay.sh --chat
./build-relay.sh --reader
codesign --verify --strict '.build/Skydive Relay.app'
test -x .build/SkydiveChat
test ! -e '.build/Bridge Reply.app'
if otool -L .build/SkydiveChat | grep -q 'AppKit.framework'; then exit 1; fi
# Invalid input must never attempt delivery or open the user's database.
printf '%s\n' 'bad json' '{"id":"stale","replyTo":"old","text":"invalid"}' |
    ./ask --jsonl > title-errors
grep -q '"invalid_request"' title-errors
grep -q '"wrong_turn"' title-errors
./ask --chat </dev/null
./ask --jsonl --title </dev/null
if ./ask --read unexpected > result 2>&1; then exit 1; fi
grep -q -- '--read without a prompt' result
if printf '   ' | ./ask --wait > result 2>&1; then exit 1; fi
grep -q 'nonblank' result
# Ordinary CLI calls must reuse an existing build even when sources change.
printf '#!/bin/sh\nexit 1\n' > build-relay.sh
roundtrip '日本語 🗺️
 $USER $(exit 1) "quotes" * ; %s
'
roundtrip "$(printf '%04096d' 1)"
for bad in '' '   ' "$(printf '%04097d' 1)"; do
    if ./ask --dry-run "$bad" > "$work/result"; then exit 1; fi
done
if printf '\377' | ./ask --dry-run > "$work/result"; then exit 1; fi
if printf 'a\000b' | ./ask --dry-run > "$work/result"; then exit 1; fi
./ask --dry-run --check | grep -qx -- '--check'
swiftc RelayCore.swift Conversation.swift RelayTests.swift -o relay-tests
./relay-tests
swiftc RelayCore.swift Conversation.swift Delivery.swift TaskTitles.swift TitleReplies.swift \
    TitleTests.swift -o title-tests
./title-tests
swiftc -O Overlay.swift OverlayTests.swift -o overlay-tests
./overlay-tests

# Test the wrapper with a fake launcher, without touching the desktop.
(
    mkdir mock
    cp ask deliver.sh mock/
    cd mock
    printf '#!/bin/sh\nexit 0\n' > build-relay.sh
    printf '#!/bin/sh\necho "$PWD/"\n' > getconf
    cat > open <<'SH'
#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
    case "$1" in
        --stdin) input=$2; shift ;;
        --stdout) output=$2; shift ;;
        --args) shift; break ;;
    esac
    shift
done
test "$#" -eq 1
cmp request "$input"
echo "$1" >> calls
exec > "$output"
case "$scenario:$1" in
    missing:--prepare) exit 1 ;;
    changed:--prepare) echo 'STOP  Existing Skydive draft left untouched.' ;;
    cold:--prepare|blocked:--prepare|attempted:--prepare)
        if [ "$scenario" = attempted ]; then echo 'ATTEMPTED  Unexpected send.'; fi
        echo 'STOP  Could not release the backdrop.' ;;
    blocked:--resume-focus) echo 'STOP  Unexpected edit during activation.' ;;
    *:--prepare|*:--draft|*:--resume-focus) echo 'DRAFT  Verified your text.' ;;
    unfocused:--submit) echo 'DRAFT  No Return sent.' ;;
    timeout:--submit) echo 'ATTEMPTED  Sending Return.'; echo 'STOP  Return sent.' ;;
    *:--submit) echo 'ATTEMPTED  Sending Return.'; echo 'SUBMITTED  Editor cleared.' ;;
    *) exit 1 ;;
esac
SH
    chmod +x build-relay.sh getconf open
    export PATH="$PWD:$PATH"
    printf '%s\n' '--setup' '🪂 "$USER" $(exit 1)' > request
    check_calls() {
        scenario=$1
        export scenario
        expected=$2
        steps=$3
        shift 3
        : > calls
        status=0
        ./ask "$@" < request > result 2>&1 || status=$?
        if [ "$status" -ne "$expected" ] || [ "$(paste -sd, calls)" != "$steps" ]; then
            echo "Unexpected result for $scenario $* (exit $status)." >&2
            cat calls result >&2
            exit 1
        fi
    }
    check_calls warm 1 '' --unknown
    check_calls warm 1 '' --check unexpected
    check_calls warm 1 '' --jsonl unexpected
    check_calls warm 1 '' --jsonl --title unexpected
    check_calls warm 1 '' --check --title unexpected
    check_calls warm 0 --prepare,--submit --
    check_calls cold 0 --prepare,--resume-focus,--submit
    check_calls cold 1 '' --prepare
    check_calls warm 0 --draft --draft
    check_calls changed 1 --prepare
    check_calls missing 1 --prepare
    check_calls blocked 1 --prepare,--resume-focus
    check_calls attempted 1 --prepare
    check_calls timeout 1 --prepare,--submit
    check_calls unfocused 2 --prepare,--submit
    exec 8>skydive-relay-cli.lock
    lockf -s -t 0 8
    check_calls busy 1 ''
    grep -q 'already in use' result
    echo 'PASS  Focus handoff, draft protection, serialization and no retry after Return'
)
echo 'PASS  Prompt forwarding and validation (offline)'
