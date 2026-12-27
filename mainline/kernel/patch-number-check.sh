#!/bin/bash
# patch-number-check.sh: find numbering problems in mainline/patches/ across
# git branches, without checking any of them out (Forgejo #87).
usage() {
cat <<'U'
Usage: patch-number-check.sh [--merge-set a,b,c] [--repo DIR] [branch|ref ...]
       patch-number-check.sh --selftest

Reads mainline/patches/ and mainline/patches-draft/ (drafts reserve their numbers) NNNN-slug.patch on each ref with `git ls-tree` and
`git show`. With no refs, uses every origin/* branch that has patches.
Refs may be short names (resolved as origin/<name> if not a local ref).

Findings, one line each, with the branches involved:
  CLASH   number NNNN is used by different subjects on different branches
  DUP     the same subject (file name minus number) has two numbers
  GAP     numbers missing between 0001 and the highest on one branch
  MULTI   one patch file holds more than one mbox message (^From <sha40> )

Exit 1 if a CLASH involves two or more branches named in --merge-set (use it
to plan a merge), else 0. Exit 2 on usage errors.
U
}
selftest() {
  local self d out rc=0; self=$(readlink -f "$0")
  d=$(mktemp -d "${TMPDIR:-/tmp}/pnc.XXXXXX") || return 1
  (
    set -e; cd "$d"; git init -q .; git config user.email t@t; git config user.name t
    mk() { mkdir -p mainline/patches; printf 'From %s Mon Sep 17 00:00:00 2001\nSubject: x\n\n' "$(printf '%040d' "$2")" > "mainline/patches/$1"; }
    mk 0001-base.patch 1; mk 0002-second.patch 2; mk 0004-fourth.patch 4   # gap at 0003
    git add -A; git commit -qm base; git branch -M main
    git checkout -qb a; mk 0005-alpha.patch 5; mk 0006-moved.patch 6
    git add -A; git commit -qm a
    git checkout -q main; git checkout -qb b; mk 0005-beta.patch 7; mk 0007-moved.patch 8
    git add -A; git commit -qm b
    git checkout -q main; git checkout -qb c; mk 0008-multi.patch 9
    printf 'From %s Mon Sep 17 00:00:00 2001\nSubject: y\n\n' "$(printf '%040d' 10)" >> mainline/patches/0008-multi.patch
    git add -A; git commit -qm c
  ) || { rm -rf "$d"; return 1; }
  out=$("$self" --repo "$d" a b c); st=$?
  chk() { echo "$out" | grep -qE "$1" || { echo "selftest FAIL: no match for $1"; rc=1; }; }
  chk '^CLASH 0005: .*alpha on a.*beta on b|^CLASH 0005: .*beta on b.*alpha on a'
  chk '^DUP moved: 0006 on a; 0007 on b;'
  chk '^GAP a missing 0003'
  chk '^MULTI 0008-multi.patch holds 2 messages on c'
  [ "$st" = 0 ] || { echo "selftest FAIL: exit $st without --merge-set"; rc=1; }
  "$self" --repo "$d" --merge-set a,b a b c >/dev/null; [ $? = 1 ] || { echo "selftest FAIL: merge-set a,b not 1"; rc=1; }
  "$self" --repo "$d" --merge-set a,c a b c >/dev/null; [ $? = 0 ] || { echo "selftest FAIL: merge-set a,c not 0"; rc=1; }
  rm -rf "$d"
  [ $rc = 0 ] && echo "selftest ok"
  return $rc
}
merge_set=""; repo="."; refs=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0;;
    --selftest) selftest; exit $?;;
    --merge-set) merge_set="$2"; shift 2;;
    --repo) repo="$2"; shift 2;;
    -*) echo "unknown option $1" >&2; usage >&2; exit 2;;
    *) refs+=("$1"); shift;;
  esac
done
g() { git -C "$repo" "$@"; }
if [ ${#refs[@]} -eq 0 ]; then
  while read -r r; do
    [ "$r" = origin/HEAD ] && continue; [ "$r" = origin ] && continue
    [ -n "$(g ls-tree --name-only "$r" -- mainline/patches 2>/dev/null)" ] && refs+=("$r")
  done < <(g for-each-ref --format='%(refname:short)' refs/remotes/origin)
fi
declare -A num_subj num_br subj_num subj_br
status=0
for r in "${refs[@]}"; do
  ref="$r"
  g rev-parse -q --verify "$ref^{commit}" >/dev/null || ref="origin/$r"
  g rev-parse -q --verify "$ref^{commit}" >/dev/null || { echo "no such ref: $r" >&2; exit 2; }
  nums=()
  while read -r f; do
    b=${f##*/}; [[ $b =~ ^([0-9]{4})-(.*)\.patch$ ]] || continue
    n=${BASH_REMATCH[1]}; s=${BASH_REMATCH[2]}
    nums+=("$((10#$n))")
    k="$n|$s"; case " ${num_subj[$n]} " in *" $s "*) ;; *) num_subj[$n]+=" $s";; esac
    num_br["$k"]+=" $r"
    case " ${subj_num[$s]} " in *" $n "*) ;; *) subj_num[$s]+=" $n";; esac
    subj_br["$s|$n"]+=" $r"
    c=$(g show "$ref:$f" | grep -cE '^From [0-9a-f]{40} ')
    [ "$c" -gt 1 ] && echo "MULTI $b holds $c messages on $r"
  done < <(g ls-tree -r --name-only "$ref" -- mainline/patches mainline/patches-draft)
  if [ ${#nums[@]} -gt 0 ]; then
    max=$(printf '%s\n' "${nums[@]}" | sort -n | tail -1)
    missing=$(comm -13 <(printf '%s\n' "${nums[@]}" | sort -u) <(seq 1 "$max" | sort) | sort -n | awk '{printf "%s%04d",(NR>1?",":""),$1}')
    [ -n "$missing" ] && echo "GAP $r missing $missing (max $(printf %04d "$max"))"
  fi
done
IFS=',' read -ra ms <<<"$merge_set"
for n in $(printf '%s\n' "${!num_subj[@]}" | sort); do
  set -- ${num_subj[$n]}
  [ $# -gt 1 ] || continue
  line="CLASH $n:"; inset=()
  for s in "$@"; do
    brs=$(echo ${num_br["$n|$s"]} | tr ' ' '\n' | sort -u | paste -sd, -)
    line+=" [$s on $brs]"
    for b in $(echo $brs | tr ',' ' '); do for m in "${ms[@]}"; do
      [ -n "$m" ] && [ "$b" = "$m" ] && inset+=("$s")
    done; done
  done
  echo "$line"
  [ "$(printf '%s\n' "${inset[@]}" | sort -u | grep -c .)" -gt 1 ] && { echo "  ^ clash inside --merge-set"; status=1; }
done
for s in $(printf '%s\n' "${!subj_num[@]}" | sort); do
  set -- ${subj_num[$s]}
  [ $# -gt 1 ] || continue
  line="DUP $s:"
  for n in "$@"; do
    brs=$(echo ${subj_br["$s|$n"]} | tr ' ' '\n' | sort -u | paste -sd, -)
    line+=" $n on $brs;"
  done
  echo "$line"
done
exit $status
