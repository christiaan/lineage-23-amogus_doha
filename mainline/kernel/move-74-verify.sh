#!/bin/bash
# Recompute the per-patch table of docs/mainline/KERNEL-74-MOVE.md (Forgejo #363)
# and print one line per row that disagrees. "doc matches" + exit 0 if none.
#
# usage: move-74-verify.sh [--ref <doha_android ref>|--tree] [--doc FILE]
#                          [--kernel DIR] [--selftest]
#        move-74-verify.sh --queue [--branches "b1 b2|ALL"] [--all]
#                          [--ref <table ref>] [--repo DIR]
#   --ref   doha_android ref whose mainline/patches is the p1222d side
#           (default origin/p1222d-product, the series the doc's table
#           describes; the doc's own branch only carries part of it)
#   --tree  use mainline/patches of the checked-out tree instead
#   --doc   doc to check (default: the checked-out tree's copy)
#   --selftest  doctor one row (0213 changed -> same) in a temp copy, expect
#           exactly one mismatch line
#   --queue  check queued patches (master, unmerged ticket branches) against
#           the table's patch files (--ref): per patch "in table" (same
#           patch-id as the table's patch of that number), "renumbered"
#           (same patch-id as the table's patch with another number) or
#           "missing" (no such patch-id; a note says when the table has a
#           patch of that number with another id = other version).
#           --branches default: master and the ticket branches named in
#           the doc; ALL = every origin branch. Only non-identical blobs
#           are listed unless --all. Exit 1 if any is missing.
# Classes: same (patch-id on rebase-74-all), changed (subject there, other
# id), dropped (subject in v7.4's own log rc5..v7.4), new (none of those).
# Patch-ids are cached in $M74_CACHE (keyed by blob/branch hash).
set -u
HERE=$(cd "$(dirname "$0")/../.." && pwd)
KERNEL=${KERNEL:-$HOME/android/doha-mainline-kernel}
CACHE=${M74_CACHE:-$HOME/.cache/move74-cache}
V74=87b69755cfd3 RC5=693c2e04e3f1
REF=origin/p1222d-product DOC=$HERE/docs/mainline/KERNEL-74-MOVE.md SELF=0
QUEUE=0 QALL=0 REPO= BRANCHES="master aw8695-order-234 em-365 wow-dbg-256 nfc-hal-235 nfc-fwdl-235 ipa-ssr-328"
while [ $# -gt 0 ]; do case $1 in
  --ref) REF=$2; shift;; --tree) REF=;; --doc) DOC=$2; shift;;
  --kernel) KERNEL=$2; shift;; --selftest) SELF=1;;
  --queue) QUEUE=1;; --all) QALL=1;; --branches) BRANCHES=$2; shift;; --repo) REPO=$2; shift;;
  *) sed -n '2,28p' "$0"; exit 2;; esac; shift; done
mkdir -p "$CACHE"
REPO=${REPO:-$HERE}

if [ $SELF = 1 ]; then
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  sed '/^| 0213 |/s/| changed:/| same patch-id (doctored):/' "$DOC" > "$T/doc.md"
  cmp -s "$DOC" "$T/doc.md" && { echo "selftest: no row to doctor"; exit 1; }
  a=(); [ -z "$REF" ] && a=(--tree) || a=(--ref "$REF")
  out=$("$0" "${a[@]}" --doc "$T/doc.md" --kernel "$KERNEL"); n=$(grep -c '^MISMATCH' <<<"$out")
  if [ "$n" = 1 ] && grep -q '^MISMATCH 0213' <<<"$out"; then echo "selftest ok: $out"; else
    echo "selftest FAILED ($n mismatch lines):"; echo "$out"; exit 1; fi
  # queue statuses on a throw-away repo: table branch tbl has 0001 (A) and 0002 (B);
  # branch q has 0001 = A (in table), 0007 = B (renumbered), 0002 = B' (missing, other
  # version of the table's 0002), 0009 = C (missing, no such number)
  R=$T/r; mkdir -p "$R/mainline/patches"; git init -q "$R"; g() { git -C "$R" "$@"; }
  g config user.email t@t; g config user.name t
  mk() { printf '%s\n' "$2" > "$R/f$1"; g add "f$1"; g commit -qm "$3"; g format-patch -1 --stdout > "$R/mainline/patches/$4-x.patch"; }
  mk A a1 "fix A" 0001; mk B b1 "fix B" 0002; g add mainline; g commit -qm tbl; g branch tbl
  g checkout -qb q; g mv mainline/patches/0002-x.patch mainline/patches/0007-x.patch
  mk B2 b2 "fix B again" 0002; mk C c1 "fix C" 0009; g add -A; g commit -qm q
  qo=$(M74_CACHE=$T/c "$0" --queue --repo "$R" --ref tbl --branches q --all); echo "$qo"
  for w in "in table .* 0001" "renumbered .* 0007.*0002" "missing .* 0002.*other" "missing .* 0009"; do
    grep -Eq "^$w" <<<"$qo" || { echo "selftest FAILED: no '$w'"; exit 1; }; done
  echo "selftest ok: queue statuses"; exit 0
fi

# patch-ids of a kernel range, cached by tip hash: "id subject-less" lines "id<TAB>subject"
branch_ids() { # $1 branch
  local tip f; tip=$(git -C "$KERNEL" rev-parse "$1^{commit}") || exit 3
  f=$CACHE/br-$tip
  [ -s "$f" ] || { git -C "$KERNEL" log -p --format='commit %H' "$V74..$1" | git patch-id --stable |
    while read -r id c; do printf '%s\t%s\n' "$id" "$(git -C "$KERNEL" log -1 --format=%s "$c")"; done > "$f.t" && mv "$f.t" "$f"; }
  echo "$f"
}

# patch files: "NNNN<TAB>ids(comma)<TAB>subject"
files() {
  if [ -n "$REF" ]; then git -C "$REPO" ls-tree --name-only "$REF" mainline/patches/ | grep '\.patch$'
  else ls "$HERE"/mainline/patches/*.patch; fi
}
read_patch() { if [ -n "$REF" ]; then git -C "$REPO" show "$REF:$1"; else cat "$1"; fi; }
PF=$CACHE/pf-$(echo "${REF:-tree}" | tr / _)-$(files | while read -r p; do
    [ -n "$REF" ] && git -C "$REPO" rev-parse "$REF:$p" || git hash-object "$p"; done | sha1sum | cut -c1-12)
if [ ! -s "$PF" ]; then
  files | while read -r p; do
    n=$(basename "$p" | cut -c1-4)
    ids=$(read_patch "$p" | git patch-id --stable | cut -d' ' -f1 | paste -sd,)
    subj=$(read_patch "$p" | awk '/^Subject:/{s=$0; sub(/^Subject: *(\[[^]]*\] *)*/,"",s); while((getline l)>0 && l ~ /^[ \t]/){sub(/^[ \t]+/,"",l); s=s" "l}; print s; exit}')
    printf '%s\t%s\t%s\n' "$n" "$ids" "$subj"
  done > "$PF.t" && mv "$PF.t" "$PF"
fi

# queued patches against the table's patch files
if [ $QUEUE = 1 ]; then
  [ -n "$REF" ] || { echo "--queue needs --ref, not --tree"; exit 2; }
  declare -A TID TBLOB
  while IFS=$'\t' read -r n ids subj; do TID[${ids%%,*}]=$n; done < "$PF"
  while read -r p; do TBLOB[$(basename "$p" | cut -c1-4)]=$(git -C "$REPO" rev-parse "$REF:$p"); done < <(files)
  [ "$BRANCHES" = ALL ] && BRANCHES=$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/remotes/origin | sed 's|^origin/||' | grep -vx -e HEAD -e origin)
  miss=0; cnt_in=0; cnt_re=0; cnt_mi=0
  for b in $BRANCHES; do
    r=; for c in "origin/$b" "$b"; do git -C "$REPO" rev-parse -q --verify "$c^{commit}" >/dev/null && { r=$c; break; }; done
    [ -n "$r" ] || { echo "no branch $b (merged and deleted?)"; continue; }
    while read -r p; do
      [ -n "$p" ] || continue
      n=$(basename "$p" | cut -c1-4); blob=$(git -C "$REPO" rev-parse "$r:$p")
      if [ "${TBLOB[$n]:-}" = "$blob" ]; then st="in table"; note=; subj=
      else
        t=$(git -C "$REPO" show "$r:$p"); st=; note=
        subj=$(awk '/^Subject:/{s=$0; sub(/^Subject: *(\[[^]]*\] *)*/,"",s); while((getline l)>0 && l ~ /^[ \t]/){sub(/^[ \t]+/,"",l); s=s" "l}; print s; exit}' <<<"$t")
        for id in $(git patch-id --stable <<<"$t" | cut -d' ' -f1); do
          tn=${TID[$id]:-}; if [ -z "$tn" ]; then st=missing; break; fi
          if [ "$tn" = "$n" ]; then st="in table"; else st=renumbered; note=" (table: $tn)"; fi
        done
        [ -n "$st" ] || st=missing
        if [ "$st" = missing ] && [ -n "${TBLOB[$n]:-}" ]; then note=" (table has a $n with another patch-id: other version)"; fi
      fi
      case $st in "in table") cnt_in=$((cnt_in+1));; renumbered) cnt_re=$((cnt_re+1));; missing) cnt_mi=$((cnt_mi+1)); miss=1;; esac
      if [ "$st" != "in table" ] || [ $QALL = 1 ]; then printf '%-10s %-18s %s%s  %s\n' "$st" "$b" "$n" "$note" "$subj"; fi
    done < <(git -C "$REPO" ls-tree --name-only "$r" mainline/patches/ | grep '\.patch$')
  done
  echo "queue: in table $cnt_in, renumbered $cnt_re, missing $cnt_mi (patch files over the listed branches)"
  exit $miss
fi
BR=$(branch_ids rebase-74-all); CK=$(branch_ids move-74-check)
UP=$CACHE/up-$(git -C "$KERNEL" rev-parse "$V74^{commit}")
[ -s "$UP" ] || git -C "$KERNEL" log --format=%s "$RC5..$V74" | sort -u > "$UP"

# classify
declare -A CLS; declare -A SUBJ
while IFS=$'\t' read -r n ids subj; do
  c=same
  for id in ${ids//,/ }; do grep -q "^$id	" "$BR" || c=x; done
  if [ "$c" = x ]; then
    if cut -f2 "$BR" | grep -Fxq -- "$subj"; then c=changed
    elif grep -Fxq -- "$subj" "$UP"; then c=dropped
    else c=new; fi
  fi
  CLS[$n]=$c; SUBJ[$n]=$subj
done < "$PF"

# doc table -> class
bad=0; declare -A SEEN
while IFS= read -r line; do
  [[ $line =~ ^\|\ (0[0-9]{3})\ \|\ (.*)\ \|\ (.*)\ \|$ ]] || continue
  n=${BASH_REMATCH[1]} st=${BASH_REMATCH[3]}; SEEN[$n]=1
  case $st in same\ patch-id*) d=same;; changed*) d=changed;; dropped*|drop\ on\ the\ move*) d=dropped;;
    MISSING*|new*|only*) d=new;; *) d="?($st)";; esac
  if [ -z "${CLS[$n]:-}" ]; then
    [ "$d" = new ] && [[ $st == MISSING* ]] && continue
    echo "MISMATCH $n: doc says $d, no such patch file in ${REF:-tree}"; bad=1
  elif [ "$d" != "${CLS[$n]}" ]; then
    echo "MISMATCH $n: doc says $d, computed ${CLS[$n]} (${SUBJ[$n]})"; bad=1
  fi
done < "$DOC"
for n in "${!CLS[@]}"; do [ -n "${SEEN[$n]:-}" ] || { echo "MISMATCH $n: patch file ${SUBJ[$n]} (${CLS[$n]}) missing from doc table"; bad=1; }; done | sort
[ $bad = 0 ] && ! (for n in "${!CLS[@]}"; do [ -n "${SEEN[$n]:-}" ] || echo x; done) | grep -q x || bad=1

# commits on rebase-74-all whose subject no patch file has: the doc must name them
extra=$(cut -f2 "$BR" | grep -Fxv -f <(cut -f3 "$PF"))
while IFS= read -r s; do [ -z "$s" ] && continue
  k=${s#*: }; k=${k#*: }; k=${k%% (*}
  grep -qF "$k" "$DOC" || { echo "MISMATCH only-on-7.4: '$s' not named in doc"; bad=1; }; done <<<"$extra"
[ $bad = 0 ] && { echo "doc matches"; exit 0; }
exit 1
