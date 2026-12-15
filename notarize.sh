#!/bin/zsh
# Only "submit" sends the app. "resume" uses the receipt for this exact ZIP.
set -euo pipefail
set +x
umask 077
cd "${0:A:h}"
fail() { print -u2 -r -- "$*"; exit 1; }
mode="${1:-check}"
case "$mode" in check|submit|resume) ;; *) fail 'Use ./notarize.sh check|submit|resume';; esac
version=$(plutil -extract CFBundleShortVersionString raw "dist/Chika Mastering Lab.app/Contents/Info.plist")
archive="ChikaMasteringLab-$version-macOS-arm64.zip"
sources="ChikaMasteringLab-$version-CodecSources.zip"
dir="$PWD/dist/release"
(cd "$dir" && shasum -a 256 -c SHA256SUMS)
zip="$dir/$archive"
digest=$(shasum -a 256 "$zip" | cut -d' ' -f1)
records="$PWD/.build/notary/$digest"
mkdir -p "$records"
work=$(mktemp -d "$PWD/.build/notary/stage.XXXXXXXX")
trap 'find "$work" -depth -delete' EXIT
app="$work/unpacked/Chika Mastering Lab.app"
ditto -x -k "$zip" "$work/unpacked"
[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == dev.hazakura.ChikaMasteringLab ]] || fail "Unexpected bundle ID"
codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
cmp "$app/Contents/_CodeSignature/CodeResources" "dist/Chika Mastering Lab.app/Contents/_CodeSignature/CodeResources"
cmp LICENSE "$app/Contents/Resources/LICENSE.txt"
.venv/bin/python tests/standalone.py "$app"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    auth=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${APPLE_API_KEY_PATH:-}" && -r "$APPLE_API_KEY_PATH" ]]; then
    kid="${APPLE_API_KEY_PATH:t:r}"
    auth=(--key "$APPLE_API_KEY_PATH" --key-id "${APPLE_API_KEY:-${kid#AuthKey_}}")
    if [[ -n "${APPLE_API_ISSUER:-}" ]]; then auth+=(--issuer "$APPLE_API_ISSUER"); fi
else
    fail 'Set NOTARY_PROFILE or APPLE_API_KEY_PATH. Team keys also require APPLE_API_ISSUER.'
fi
xcrun notarytool history "${auth[@]}" --output-format json >/dev/null
if [[ "$mode" == check ]]; then
    print 'Preflight passed. No application submitted.'
    exit 0
fi
receipt="$records/submission.json"
if [[ "$mode" == submit ]]; then
    [[ ! -s "$receipt" ]] || fail 'This ZIP has a submission record. Use resume.'
    xcrun notarytool submit "$zip" "${auth[@]}" --no-wait --output-format json > "$receipt"
fi
[[ -s "$receipt" ]] || fail 'No receipt for this ZIP'
submission=$(plutil -extract id raw "$receipt")
[[ "$submission" =~ '^[0-9a-fA-F-]{36}$' ]] || fail 'Invalid submission ID'
print 'Apple received the app. Waiting for a decision.'
xcrun notarytool wait "$submission" "${auth[@]}" --timeout 20m --output-format json > "$records/result.json" || {
    print -u2 'Check the private receipt and retry using resume.'
    exit 1
}
xcrun notarytool log "$submission" "${auth[@]}" "$records/log.json"
for result in "$records/result.json" "$records/log.json"; do
    [[ "$(plutil -extract status raw "$result")" == Accepted ]] || fail "Not accepted. See $result"
done
[[ "$(plutil -extract sha256 raw "$records/log.json")" == "$digest" ]] || fail 'Submitted digest differs'
print 'Accepted. Stapling ticket to the verified application.'
xcrun stapler staple "$app"
# The ticket must be readable when another user launches the app.
chmod 644 "$app/Contents/CodeResources"
verify_app() {
    codesign --verify --deep --strict "$1"
    xcrun stapler validate "$1"
    syspolicy_check distribution "$1"
    spctl --assess --type execute -vv "$1"
}
verify_app "$app"
mkdir "$work/files"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$work/files/$archive"
cp "$dir/$sources" "$work/files/"
unzip -q "$work/files/$archive" -d "$work/final"
[[ -z "$(find "$work/final" -name '._*' -print -quit)" ]] || fail "Unexpected AppleDouble metadata"
verify_app "$work/final/Chika Mastering Lab.app"
.venv/bin/python tests/standalone.py "$work/final/Chika Mastering Lab.app"
(cd "$work/files" && shasum -a 256 *.zip > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
mkdir -p dist/notarized
cp "$work/files"/* dist/notarized/
print 'Verified notarized candidate in dist/notarized/. No GitHub publication performed.'
