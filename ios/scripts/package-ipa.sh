#!/bin/bash
set -euo pipefail

archive=${1:?Pass the device .xcarchive path}
output=${2:?Pass the output .ipa path}
app="$archive/Products/Applications/Workbench.app"
binary="$app/Workbench"
plist="$app/Info.plist"

test -x "$binary"
test ! -e "$output"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundlePackageType' "$plist")" = APPL
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")" = Workbench
for key in UIFileSharingEnabled LSSupportsOpeningDocumentsInPlace; do
    test "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist")" = true
done
xcrun lipo "$binary" -verify_arch arm64
xcrun vtool -show-build "$binary" | awk '$1 == "platform" && $2 == "IOS" { device=1 } END { exit !device }'

# A strong dependency on the Swift WebKit overlay caused a dyld launch abort.
load_commands=$(xcrun otool -l "$binary")
if awk '/cmd LC_/ { cmd=$2 } /name .*libswiftWebKit[.]dylib/ && cmd=="LC_LOAD_DYLIB" { strong=1 } END { exit !strong }' <<< "$load_commands"; then
    echo 'Device binary requires the optional Swift WebKit overlay' >&2
    exit 1
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/"
ditto -c -k --keepParent "$stage/Payload" "$output"
unzip -tq "$output"
unzip -Z1 "$output" | awk '
    $0 == "Payload/Workbench.app/Info.plist" { plist=1 }
    $0 == "Payload/Workbench.app/Workbench" { binary=1 }
    END { exit !(plist && binary) }
'
shasum -a 256 "$output"
