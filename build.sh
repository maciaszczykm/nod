#!/bin/bash
# Build the app in the requested directory, without installing it.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || -z "$1" || ( $# -eq 2 && $2 != --universal ) ]]; then
  echo "Usage: ./build.sh <folder> [--universal]" >&2
  exit 2
fi
root=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
cd "$root"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/modules"
opts=(-c release --disable-sandbox)
if [[ $# -eq 2 ]]; then opts+=(--arch arm64 --arch x86_64); fi
swift build "${opts[@]}" --product NodApp
products=$(swift build "${opts[@]}" --show-bin-path)
# Replace files individually so a running app keeps its existing executable.
app=$out/Nod.app
if [[ -e "$app" || -L "$app" ]]; then
  [[ -d "$app" && ! -L "$app" && -z "$(find "$app" -type l -print -quit)" ]] || exit 1
  identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
  [[ "$identifier" == io.github.maciaszczykm.nod || "$identifier" == com.maciaszczykm.Nod ]] || exit 1
  # Refuse to include foreign content in a signed bundle.
  while IFS= read -r -d '' item; do
    case "${item#"$app/"}" in
      Contents/Info.plist|Contents/MacOS/Nod|Contents/_CodeSignature/CodeResources) ;;
      Contents/Resources/Nod.icns|Contents/Resources/AppIcon.icns|Contents/Resources/NodTemplate.svg|Contents/Resources/LICENSE|Contents/Resources/nod) ;;
      *) echo "Unexpected bundle contents. Choose a clean output folder." >&2; exit 1 ;;
    esac
  done < <(find "$app" ! -type d -print0)
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 Info.plist "$app/Contents/"
install -m 644 assets/{AppIcon.icns,NodTemplate.svg} LICENSE "$app/Contents/Resources/"
install -m 755 bin/nod "$app/Contents/Resources/nod"
rm -f "$app/Contents/Resources/Nod.icns"
exe=$(mktemp "$app/Contents/MacOS/.nod.XXXXXXXX")
trap 'rm -f "$exe"' EXIT
install -m 755 "$products/NodApp" "$exe"
strip -S "$exe"
mv -f "$exe" "$app/Contents/MacOS/Nod"
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
echo "Built $app"
