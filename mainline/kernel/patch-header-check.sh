#!/bin/bash
# patch-header-check.sh: check the headers of mainline/patches/*.patch
# (Forgejo #87, backlog item 663, generalises the manual check of item 660).
export GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0
usage() {
cat <<'U'
Usage: patch-header-check.sh [--patches DIR] [--tree DIR]... [--list]
       patch-header-check.sh --selftest

Per patch: "Subject: [PATCH" present; "From:" (author) and "Date:" headers
present and not a placeholder (empty, 1970, or the 2001 format-patch magic
date); every "Fixes: <hash> (\"subject\")" has a hash of at least 12 hex
chars and a quoted subject. The standard "From 0000... Mon Sep 17" mbox line
is NOT flagged (format-patch writes it).
With a kernel git (--tree, repeatable; default ~/android/doha-mainline-kernel
then ~/android/scratch-258/linux-blobless.git, missing ones skipped) the
hash must resolve (git cat-file -e) and its subject equal the quoted one.
A hash found in no tree is BAD only if some tree has full history; else it is
printed as UNVERIFIED (a shallow tree cannot say) and never fails.
Output: BAD / UNVERIFIED lines; exit 1 if any BAD, 2 on usage errors.
U
}
check() { # patches-dir trees...
  local dir=$1 f bad=0 full=0 t; shift
  local -a trees=()
  for t in "$@"; do
    [ -d "$t" ] && git -C "$t" rev-parse --git-dir > /dev/null 2>&1 || continue
    trees+=("$t")
    [ "$(git -C "$t" rev-parse --is-shallow-repository)" = false ] && full=1
  done
  [ ${#trees[@]} = 0 ] && echo "note: no kernel tree found, Fixes hashes unverified"
  for f in "$dir"/*.patch; do
    [ -e "$f" ] || continue
    local n; n=$(basename "$f")
    local hdr; hdr=$(sed -n '1,/^---$/p' "$f")
    grep -q '^Subject: \[PATCH' <<< "$hdr" || { echo "BAD $n: no 'Subject: [PATCH' line"; bad=1; }
    local a d
    a=$(grep -m1 '^From: ' <<< "$hdr" | sed 's/^From: *//')
    d=$(grep -m1 '^Date: ' <<< "$hdr" | sed 's/^Date: *//')
    { [ -z "$a" ] || [[ $a =~ ^[[:space:]]*(<.*>)?$ ]]; } && { echo "BAD $n: missing or empty From: author"; bad=1; }
    if [ -z "$d" ] || [[ $d =~ (^|[^0-9])1970 ]] || [[ $d == *"Sep 2001"* ]] || [[ $d == *"17 Sep 2001"* ]]; then
      echo "BAD $n: missing or placeholder Date: '$d'"; bad=1; fi
    local line
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      local h s
      if [[ $line =~ ^Fixes:\ +([0-9a-fA-F]+)\ +\(\"(.*)\"\)\ *$ ]]; then h=${BASH_REMATCH[1]}; s=${BASH_REMATCH[2]}
      else echo "BAD $n: Fixes line not 'Fixes: <hash> (\"subject\")': $line"; bad=1; continue; fi
      if [ ${#h} -lt 12 ]; then echo "BAD $n: Fixes hash $h has ${#h} chars, need 12+"; bad=1; continue; fi
      local found='' real
      for t in "${trees[@]}"; do
        if git -C "$t" cat-file -e "$h^{commit}" 2> /dev/null; then found=$t; break; fi
      done
      if [ -z "$found" ]; then
        if [ $full = 1 ]; then echo "BAD $n: Fixes hash $h not in any full-history tree"; bad=1
        else echo "UNVERIFIED $n: Fixes $h (no full-history tree)"; fi
        continue
      fi
      real=$(git -C "$found" log -1 --format=%s "$h")
      [ "$real" = "$s" ] || { echo "BAD $n: Fixes $h subject is \"$real\", quoted \"$s\""; bad=1; }
    done < <(grep '^Fixes:' <<< "$(sed -n '1,/^---$/p' "$f")")
  done
  return $bad
}
selftest() {
  local d rc=0 self; self=$(readlink -f "$0")
  d=$(mktemp -d "${TMPDIR:-/tmp}/phc.XXXXXX") || return 1
  trap 'rm -rf "$d"' RETURN
  ( set -e; cd "$d"; git init -q full; cd full; git config user.email t@t; git config user.name t
    git commit -q --allow-empty -m "foo: real subject"; git rev-parse HEAD > ../h ) || return 1
  local H; H=$(cat "$d/h")
  mk() { # name fixes-line [date]
    mkdir -p "$d/p$1"
    printf 'From 0000000000000000000000000000000000000000 Mon Sep 17 00:00:00 2001\nFrom: A <a@b>\nDate: %s\nSubject: [PATCH] x\n\n%s\n---\n' "${3:-Wed, 23 Dec 2026 12:00:00 +0000}" "$2" > "$d/p$1/0001-x.patch"
  }
  local n=0 fails=0
  ck() { # label expect-rc expect-grep dir trees...
    local l=$1 er=$2 eg=$3 pd=$4 out r=0; shift 4; n=$((n+1))
    out=$(bash "$self" --patches "$pd" "$@" 2>&1) || r=$?
    if [ "$r" = "$er" ] && grep -q -- "$eg" <<< "$out"; then echo "ok $n $l"; else echo "FAIL $n $l (rc $r, want $er, grep '$eg'): $out"; fails=$((fails+1)); fi
  }
  mk good "Fixes: ${H:0:12} (\"foo: real subject\")"; ck good 0 '^$\|note' "$d/pgood" --tree "$d/full"
  mk unk "Fixes: 123456789abc (\"foo: real subject\")"; ck unknown-hash 1 'not in any full' "$d/punk" --tree "$d/full"
  mk wrong "Fixes: ${H:0:12} (\"foo: other\")"; ck wrong-subject 1 'subject is' "$d/pwrong" --tree "$d/full"
  mk short "Fixes: ${H:0:11} (\"foo: real subject\")"; ck 11-char 1 'need 12' "$d/pshort" --tree "$d/full"
  mk nosub "Fixes: ${H:0:12}"; ck no-quoted-subject 1 'not .Fixes: <hash>' "$d/pnosub" --tree "$d/full"
  git clone -q --depth 1 "file://$d/full" "$d/shallow" 2> /dev/null; mkdir -p "$d/emptyb"
  ck shallow-unverified 0 UNVERIFIED "$d/punk" --tree "$d/shallow"
  ck no-tree 0 UNVERIFIED "$d/punk" --tree "$d/missing"
  mk nofix "" ; ck no-fixes 0 '^$\|note' "$d/pnofix" --tree "$d/full"
  mk pd "" "Mon, 17 Sep 2001 00:00:00 +0000"; ck placeholder-date 1 'placeholder Date' "$d/ppd" --tree "$d/full"
  mkdir -p "$d/pns"; printf 'From: A <a@b>\nDate: Wed, 23 Dec 2026 12:00:00 +0000\nSubject: x\n---\n' > "$d/pns/0001-x.patch"
  ck no-subject-tag 1 "Subject: \[PATCH" "$d/pns" --tree "$d/full"
  mkdir -p "$d/pnf"; printf 'Date: Wed, 23 Dec 2026 12:00:00 +0000\nSubject: [PATCH] x\n---\n' > "$d/pnf/0001-x.patch"
  ck no-author 1 'From: author' "$d/pnf" --tree "$d/full"
  echo "$n checks, $fails failed"; [ $fails = 0 ]
}
patches=$(cd "$(dirname "$0")/../patches" 2> /dev/null && pwd); trees=()
while [ $# -gt 0 ]; do case $1 in
  --selftest) selftest; exit $? ;;
  --patches) patches=$2; shift 2 ;;
  --tree) trees+=("$2"); shift 2 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;; esac; done
[ ${#trees[@]} = 0 ] && trees=("$HOME/android/doha-mainline-kernel" "$HOME/android/scratch-258/linux-blobless.git")
[ -d "$patches" ] || { echo "no patches dir $patches" >&2; exit 2; }
check "$patches" "${trees[@]}"
