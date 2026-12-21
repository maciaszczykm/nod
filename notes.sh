#!/bin/bash
# A release's notes are its section of CHANGELOG.md.
#
#   ./notes.sh <version>   prints that version's notes (or Unreleased's); fails if there are none
#   ./notes.sh --check     fails if a version tag has no notes in the changelog, or if a
#                          published GitHub release has none; the second half runs in CI with `gh`
#                          and a read-only token
set -euo pipefail
cd "$(dirname "$0")"

# The lines under "## <version>", without the blank ones around them.
notes() {
  awk -v v="$1" '
    /^## / { on = ($2 == v); next }
    !on { next }
    /^[[:space:]]*$/ { blank = blank $0 "\n"; next }
    { if (found) printf "%s", blank; blank = ""; found = 1; print }
    END { exit !found }
  ' CHANGELOG.md
}

if [[ $# -ne 1 ]]; then
  echo "usage: ./notes.sh <version> | --check" >&2
  exit 2
fi

if [[ "$1" != --check ]]; then
  notes "$1" || { echo "CHANGELOG.md has nothing for $1" >&2; exit 1; }
  exit 0
fi

failed=0
tags=$(git tag --list 'v*')
if [[ -z "$tags" ]]; then
  echo "No tagged versions yet."
  notes Unreleased >/dev/null || { echo "Missing unreleased notes" >&2; exit 1; }
  exit 0
fi
for tag in $tags; do
  notes "${tag#v}" >/dev/null || { echo "CHANGELOG.md has nothing for ${tag#v}, tagged $tag" >&2; failed=1; }
done

if [[ -z "${GITHUB_ACTIONS:-}" ]]; then
  echo "Local check covers Git tags only."
elif releases=$(gh release list --limit 1000 --json tagName --jq '.[].tagName' 2>/dev/null); then
  for tag in $releases; do
    body=$(gh release view "$tag" --json body --jq .body)
    [[ -n "${body//[[:space:]]/}" ]] || { echo "The GitHub release $tag has no notes" >&2; failed=1; }
  done
else
  echo "Could not list published releases" >&2
  exit 1
fi

[[ $failed -eq 0 ]] && echo "Every version has notes."
exit $failed
