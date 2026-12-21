#!/bin/bash
# Checks for security mistakes: `just security`, and the Security workflow.
#
#   scripts/security.sh [--strict]
#
# The first checks need only git and grep. gitleaks, actionlint and zizmor run where they are
# installed; --strict, as in CI, fails where one is missing instead of skipping it. Nothing here
# reads outside this repository.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

strict=0
if [[ $# -eq 1 && $1 == --strict ]]; then
  strict=1
elif [[ $# -ne 0 ]]; then
  echo "usage: scripts/security.sh [--strict]" >&2
  exit 2
fi

failed=0
skipped=()

pass() { echo "ok    $1"; }
bad() {
  echo "FAIL  $1" >&2
  failed=1
}

# Fails if a line of the app's code or package matches, other than the lines allowed.
forbid() { # <what is checked> <pattern> [<allowed pattern>]
  local found status
  found=$(git grep --untracked -nIE "$2" -- Sources bin Package.swift)
  status=$?
  if [[ $status -gt 1 ]]; then
    bad "$1: git grep failed"
    return
  fi
  [[ -n ${3:-} ]] && found=$(printf '%s\n' "$found" | grep -vE "$3")
  if [[ -n $found ]]; then
    bad "$1"
    printf '%s\n' "$found" >&2
  else
    pass "$1"
  fi
}

# Only the broker launches SSH. The CLI must never open a transport or read keys.
forbid "no network client libraries" 'URLSession|NSURLConnection|NWConnection|import Network|CFStream|CFSocket|WKWebView'
forbid "no token storage or keychain API" 'access_?[Tt]oken|refresh_?[Tt]oken|SecItem|SecKeychain|import Security'
forbid "no third-party packages" '\.package\('
forbid "no local home paths in source" '/Users/[^/]+/'
forbid "SSH configuration confined to the Git transport" '/usr/bin/ssh|SSH_AUTH_SOCK|/\.ssh/' '^Sources/NodCore/GitCommand.swift:'

# Secrets that have a recognisable shape, in every commit and in the files not yet committed.
secrets='sk-ant-[A-Za-z0-9_-]{20,}|sk-(proj-)?[A-Za-z0-9_-]{32,}|gh[pousr]_[A-Za-z0-9]{36,}'
secrets+='|github_pat_[A-Za-z0-9_]{40,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{20,}\.eyJ[A-Za-z0-9_-]{20,}'
secrets+='|-----BEGIN [A-Z ]*PRIVATE KEY-----'
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
  bad "secrets: this is a shallow clone; fetch the whole history first"
elif ! history=$(git log --all -p --no-color --no-textconv); then
  bad "secrets: could not read the history"
else
  # Only names of files are printed, so that a secret is not copied into a log.
  in_files=$(git grep --untracked -lIE -e "$secrets")
  if grep -qE -e "$secrets" <<<"$history"; then
    bad "secrets: the history holds something shaped like one"
  elif [[ -n $in_files ]]; then
    bad "secrets: these files hold something shaped like one"
    printf '%s\n' "$in_files" >&2
  else
    pass "no secrets of a known shape, in history or files"
  fi
fi

# <tool> <what is checked> <command...>
tool() {
  local name=$1 what=$2
  shift 2
  if ! command -v "$name" >/dev/null; then
    if ((strict)); then bad "$what: $name is not installed"; else skipped+=("$name ($what)"); fi
  elif "$@"; then
    pass "$what ($name)"
  else
    bad "$what ($name)"
  fi
}

tool gitleaks "secrets in history" gitleaks git --redact --no-banner .
tool actionlint "workflow mistakes" actionlint
tool zizmor "workflow security" zizmor --offline .github

if ((${#skipped[@]})); then
  echo
  echo "Skipped, not installed:"
  printf '  %s\n' "${skipped[@]}"
fi
exit $failed
