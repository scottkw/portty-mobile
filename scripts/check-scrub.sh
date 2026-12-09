#!/usr/bin/env bash
# Scrub gate for the public tree and its history (CONTEXT D-18). Prints "SCRUB VIOLATION: <file>:<line>: <kind>"
# (in --git-log mode "commit <sha>: <kind>") and never the matched text; prints "SCRUB OK" when clean.
#   denylist entry #n  a line of $PORTTY_SCRUB_DENYLIST (case-insensitive fixed string, binaries included). The file
#                      has no default and must live outside this repository and the scanned directory.
#   magicdns           a *.ts.net name, except the example name and the fake fixture tailnets that
#                      check-backend-boundary.sh allows (its IGNORE and FAKE_NETS are read from it, so the gates agree)
#   tailnet-ip         a 100.64.0.0/10 address, except the fixture range check-backend-boundary.sh allows
#   email              an email address, except GitHub noreply addresses, the commit-trailer noreply, reserved example
#                      domains, $PORTTY_SCRUB_ALLOW_EMAIL, and third-party licence notices under Portty/Resources/Licenses/
#   users-path         a /Users/<name> path, except placeholders
#   signing-identity   an Apple signing identity followed by a name
# Usage: scripts/check-scrub.sh <tree-dir> | --git-log <repo-dir> | --self-test
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
SELF="$HERE/$(basename "$0")"
usage() { echo "usage: $0 <tree-dir> | --git-log <repo-dir> | --self-test" >&2; exit 2; }

DENY=${PORTTY_SCRUB_DENYLIST:-}
[ -n "$DENY" ] || { echo "check-scrub: PORTTY_SCRUB_DENYLIST is not set" >&2; exit 2; }
[ -f "$DENY" ] && [ -r "$DENY" ] && [ -s "$DENY" ] || { echo "check-scrub: denylist missing or empty" >&2; exit 2; }
DENY_DIR="$(cd "$(dirname "$DENY")" && pwd -P)"
inside() { case "$1/" in "$2/"*) return 0 ;; esac; return 1; } # inside <dir> <root>
inside "$DENY_DIR" "$REPO" && { echo "check-scrub: the denylist must not live inside the repository" >&2; exit 2; }

IGNORE=$(sed -n "s/^IGNORE='\([^']*\)'.*/\1/p" "$HERE/check-backend-boundary.sh")
FAKE_NETS=$(sed -n "s/^ *FAKE_NETS='\([^']*\)'.*/\1/p" "$HERE/check-backend-boundary.sh")
[ -n "$IGNORE" ] && [ -n "$FAKE_NETS" ] || { echo "check-scrub: cannot read IGNORE/FAKE_NETS from check-backend-boundary.sh" >&2; exit 2; }

self_test() {
  local rc fails=0 ex seeded entry
  tmp=$(mktemp -d) # global: the EXIT trap runs after this function returns
  trap 'rm -rf "$tmp"' EXIT
  # The example name comes from IGNORE; seeded names are built here so this file holds none literally.
  ex=$(printf '%s' "$IGNORE" | sed 's/^.*)//; s/\[\.\]/./g')
  seeded="host9.tailzz9.${ex#*.tailnet.}"
  entry=$(grep -m1 -v '^[[:space:]]*$' "$DENY")
  mkdir "$tmp/clean"
  cp "$SELF" "$HERE/check-backend-boundary.sh" "$tmp/clean/"
  printf 'host %s\nip 100.64.0.7\nmail noreply@github.com someone@example.invalid 1+u@users.noreply.github.com\npath /Users/someone/x\n' \
    "$ex" > "$tmp/clean/sample.txt"
  plant() { mkdir "$tmp/$1"; cp "$tmp/clean/sample.txt" "$tmp/$1/"; printf 'x %s y\n' "$2" >> "$tmp/$1/sample.txt"; }
  plant denylist "$entry"
  plant magicdns "$seeded"
  plant tailnet-ip "100.$((100 + 1)).2.3"
  plant email "jane""@""mail.test"
  plant users-path "/Users/""jane/src"
  plant signing-identity "Apple Distribution: ""Jane Doe (ABCDE12345)"
  git init -q "$tmp/repo"
  printf 'clean\n' > "$tmp/repo/f.txt"
  git -C "$tmp/repo" add f.txt
  git -C "$tmp/repo" -c user.name=scottkw -c user.email=1+u@users.noreply.github.com commit -qm clean
  expect() { # expect <rc> <case> <args...>
    local want=$1 name=$2
    shift 2
    rc=0
    "$SELF" "$@" > /dev/null 2>&1 || rc=$?
    [ "$rc" -eq "$want" ] || { echo "SELF-TEST FAILED: $name exited $rc, expected $want" >&2; fails=1; }
  }
  expect 0 clean "$tmp/clean"
  for c in denylist magicdns tailnet-ip email users-path signing-identity; do expect 1 "$c" "$tmp/$c"; done
  expect 0 git-log-clean --git-log "$tmp/repo"
  git -C "$tmp/repo" -c user.name=x -c user.email="jane""@""mail.test" commit -q --allow-empty -m seeded
  expect 1 git-log-author --git-log "$tmp/repo"
  PORTTY_SCRUB_DENYLIST="$tmp/clean/sample.txt" expect 2 denylist-inside-scanned-dir "$tmp/clean"
  [ "$fails" -eq 0 ] || exit 1
  echo "SELF-TEST OK"
}

TARGET="" LOG="" LOG_MAIL=""
case "${1:-}" in
  --self-test) [ $# -eq 1 ] || usage; self_test; exit 0 ;;
  --git-log)
    [ $# -eq 2 ] || usage
    TARGET="$(cd "$2" && pwd -P)"
    LOG=$(mktemp)
    LOG_MAIL=$(mktemp)
    trap 'rm -f "$LOG" "$LOG_MAIL"' EXIT
    FMT='commit %H%nauthor %an <%ae>%ncommitter %cn <%ce>%n%n%B'
    # shortcut: binary blobs in history are not scanned (git log -p skips them); the tree scan covers current binaries.
    { git -C "$TARGET" log --all -p --cc --format="$FMT"; git -C "$TARGET" for-each-ref --format='ref %(refname) %(taggername) %(taggeremail) %(contents)'; } > "$LOG"
    # The email scan skips diff sections of third-party licence files (a pathspec would also drop commits).
    awk '/^commit [0-9a-f]+$/ || /^diff --git / { skip = ($0 ~ /^diff --git a\/Portty\/Resources\/Licenses\//) } !skip' "$LOG" > "$LOG_MAIL"
    ;;
  ''|-*) usage ;;
  *) [ $# -eq 1 ] || usage; TARGET="$(cd "$1" && pwd -P)" ;;
esac
inside "$DENY_DIR" "$TARGET" && { echo "check-scrub: the denylist must not live inside the scanned directory" >&2; exit 2; }

# find_hits <grep-flags...>: "<file>:<line>:<match>" per hit; reads $LOGF in --git-log mode.
find_hits() {
  if [ -n "${LOGF:-}" ]; then
    grep -no "$@" "$LOGF" | sed 's/^/log:/' || true
  else
    (cd "$TARGET" && grep -rno --exclude-dir=.git "$@" . | sed 's#^\./##') || true
  fi
}
FAIL=0
# report <kind>: hits on stdin; prints locations only (the commit in --git-log mode).
report() {
  local hits
  hits=$(cut -d: -f1,2)
  [ -n "$hits" ] || return 0
  if [ -n "$LOG" ]; then
    hits=$(printf '%s\n' "$hits" | cut -d: -f2 | awk 'NR == FNR { need[$1] = 1; next }
      /^commit [0-9a-f]+$/ && length($2) == 40 { sha = substr($2, 1, 12) }
      /^ref refs\// { sha = "(ref list)" }
      FNR in need { print "commit " sha }' - "$LOGF" | sort -u)
  fi
  printf '%s\n' "$hits" | sed "s/^/SCRUB VIOLATION: /; s/\$/: $1/"
  FAIL=1
}
# shellcheck disable=SC2016 # awk program, not shell
rest='{ m = $0; sub(/^[^:]*:[^:]*:/, "", m) }' # awk prelude: m = the match

export LOGF="$LOG"
n=0
while IFS= read -r entry || [ -n "$entry" ]; do
  n=$((n + 1))
  [ -n "${entry//[[:space:]]/}" ] || continue
  report "denylist entry #$n" < <(find_hits -aiF -e "$entry")
done < "$DENY"

report magicdns < <(find_hits -IiE '[A-Za-z0-9.-]*[A-Za-z0-9-][.]ts[.]net' | awk -v ig="$IGNORE" -v fake="$FAKE_NETS" "$rest"'
  { l = " " m; gsub(ig, "", l); if (l !~ /[A-Za-z0-9-][.][Tt][Ss][.][Nn][Ee][Tt]/) next
    k = split(tolower(m), p, "."); if (k >= 3 && p[k - 2] ~ ("^(" fake ")$")) next; print }')

report tailnet-ip < <(find_hits -IE '(^|[^0-9.])100[.](6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])[.][0-9]+[.][0-9]+' | awk "$rest"'
  { sub(/^[^0-9]/, "", m); if (m !~ /^100[.](64[.]0[.][0-9]+|100[.]100[.]100|127[.]255[.]255)$/) print }')

# a@b.co is a fixture vendored byte-for-byte from the public Mac repository.
LOGF="$LOG_MAIL" report email < <(LOGF="$LOG_MAIL" find_hits -IE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+[.][A-Za-z]{2,}' |
  awk -v allow="$(printf '%s' "${PORTTY_SCRUB_ALLOW_EMAIL:-}" | tr '[:upper:]' '[:lower:]')" "$rest"'
  /^Portty\/Resources\/Licenses\// { next }
  { m = tolower(m); d = m; sub(/^[^@]*@/, "", d)
    if (m ~ /@users[.]noreply[.]github[.]com$/ || m == "noreply@github.com" || m == "noreply@anthropic.com" || m == "a@b.co") next
    if (d ~ /(^|[.])(example[.](com|org|net)|invalid|example)$/) next
    if (d ~ /[.]ts[.]net$/ || (allow != "" && m == allow)) next
    print }')

report users-path < <(find_hits -IE '/Users/[A-Za-z0-9._-]+' | awk "$rest"'
  { if (m !~ /^\/Users\/(someone|Shared|k)$/) print }') # k: placeholder in the vendored Mac fixture path-click.json

report signing-identity < <(find_hits -IE '(Apple|iPhone) (Distribution|Development): *[A-Za-z]')

[ "$FAIL" -eq 0 ] || exit 1
echo "SCRUB OK"
