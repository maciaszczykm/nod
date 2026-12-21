#!/bin/bash
# Prepare a local zip and cask. Publishing is a separate operation.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 2 || ! "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Usage: scripts/package.sh 1.2.3 output-directory' >&2
  exit 2
fi
version=$1
out=$2
[[ "$version" == "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)" ]] || {
  echo "The version must match Info.plist." >&2
  exit 1
}
mkdir -p "$out"
./notes.sh "$version" > "$out/notes.md"
./build.sh "$out" --universal
app="$out/Nod.app"
archs=$(lipo -archs "$app/Contents/MacOS/Nod")
grep -qw arm64 <<< "$archs"
grep -qw x86_64 <<< "$archs"
[[ "$("$app/Contents/Resources/nod" --version)" == "nod $version" ]]
zip="$out/Nod-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" scripts/nod.rb.in > "$out/nod.rb"
echo "Prepared $zip and $out/nod.rb"
