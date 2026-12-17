#!/bin/bash
# Exercise the workflow's own shell with a local stand-in for GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Both steps are literal shell blocks. Stop at the next YAML key.
for step in check release; do
    awk -v step="$step" '
        $1 == "id:" { selected = ($2 == step) }
        selected && $1 == "run:" && $2 == "|" { body = 1; next }
        body && /^[^ ]|^ {1,9}[^ ]/ { exit }
        body { sub(/^          /, ""); print }
    ' .github/workflows/release.yml > "$tmp/$step"
    test -s "$tmp/$step"
done
cd "$tmp"
export GITHUB_REF=refs/heads/main GITHUB_SHA=abc EXPECTED=abc GITHUB_OUTPUT="$tmp/out"
for bad in '' 0 0123 ' 123' $'123\n' '1.2' '1;echo'; do
    if TESTED_BUILD="$bad" bash -e check 2>/dev/null; then
        echo "Accepted invalid tested build '$bad'" >&2
        exit 1
    fi
done
TESTED_BUILD=123 bash -e check
test "$(cat out)" = tested_build=123

gh() {
    case "$*" in
        'api repos/test --jq .private') echo true ;;
        'api repos/test/git/ref/heads/main --jq .object.sha') echo abc ;;
        'api -X POST repos/test/git/refs '*|'release create '*) ;;
        *) return 1 ;;
    esac
}
export GITHUB_REPOSITORY=test TAG=v1.2.3 DMG=PoE2-Gamepad-v1.2.3-macOS-arm64.dmg
export PRIVATE=true ATTEST=false TESTED_BUILD=123
source ./release
grep -Fxq '**Tested with the native PoE 2 Mac client from GGG, build 123.**' notes.md
echo "release-workflow: all tests passed"
