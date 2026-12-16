#!/bin/bash
# Release tag selection and RELEASE_TAG rejection; touches only a temporary copy.
set -u
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

ok() { # ok expected requested existing...
    want=$1 req=$2; shift 2
    got=$(printf '%s\n' "$@" | tools/release-tag "$req" 2>/dev/null) && [ "$got" = "$want" ] ||
        { echo "FAIL: '$req' after [$*]: got '$got', want '$want'" >&2; fail=1; }
}
no() { # no requested existing...
    req=$1; shift
    if got=$(printf '%s\n' "$@" | tools/release-tag "$req" 2>/dev/null); then
        echo "FAIL: '$req' after [$*] accepted as '$got'" >&2; fail=1
    fi
}

ok v0.1.0 ''
ok v0.1.0 '' latest v1.0.0-rc1 v01.2.3 nightly
ok v1.10.1 '' v1.9.9 v1.10.0 v1.2.30 v1.10.0
ok v2.0.1 '' v1.9.9 v2.0.0 v10.0.0-beta
ok v10.0.1 '' v9.99.99 v10.0.0
ok v0.0.1 '' v0.0.0
ok v1.0.0 v1.0.0 v0.9.9
ok v0.2.0 v0.2.0
ok v9999.9999.9999 v9999.9999.9999 v1.0.0
ok v0.1.0 '' $'v0.9.9\r' v0.9.9.1 ' v0.9.9' 'v0.9.9 ' x-v0.9.9 # whole lines only
ok v0.1.0 '' 'a[$(touch '"$tmp"'/pwned)]' 'v1.0.$(id)' # inert input
no v0.1.0 v0.1.0
no v1.0.0 v1.0.0 v0.1.0
no v0.9.0 v1.0.0
no v0.0.0
no v1.2 ; no 1.2.3 ; no V1.2.3 ; no v1.2.3.4 ; no v01.2.3 ; no v1.02.3 ; no v1.2.03
no v10000.0.0 ; no v1.10000.0 ; no v1.2.3-rc1 ; no 'v1.2.3 ' ; no $'v1.2.3\n' ; no ' v1.2.3'
no 'v1.2.$(touch '"$tmp"'/pwned)' ; no '-v1.2.3' ; no v１.2.3
no '' v1.2.9999
if tools/release-tag v1.0.0 v1.0.1 </dev/null >/dev/null 2>&1; then echo "FAIL: two arguments" >&2; fail=1; fi
[ ! -e "$tmp/pwned" ] || { echo "FAIL: input executed" >&2; fail=1; }

# Standalone packaging rejects a bad RELEASE_TAG before staging anything.
mkdir "$tmp/repo" && cp -R tools "$tmp/repo/"
for tag in '' v1.2 v01.2.3 'v1.2.3;id' v0.0.0; do
    if RELEASE_TAG=$tag "$tmp/repo/tools/package-launcher" >/dev/null 2>&1 || [ -e "$tmp/repo/dist" ]; then
        echo "FAIL: package-launcher accepted RELEASE_TAG='$tag'" >&2; fail=1
    fi
done

[ $fail -eq 0 ] && echo "release-tag: all tests passed"
exit $fail
