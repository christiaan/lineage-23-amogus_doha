#!/bin/bash
# upstream-prep.sh: copy mainline/patches/*.patch into an output directory
# with the AI-involvement trailer converted to the tag the kernel tree's own
# process documents prescribe (Forgejo #87, #258). Nothing is sent, nothing is
# edited in place, and Signed-off-by is never added (the human submitter signs).
set -o pipefail
usage() {
cat <<'U'
Usage: upstream-prep.sh <outdir> [patch ...]
       upstream-prep.sh --selftest

Copies the patches (default: all mainline/patches/*.patch) into <outdir>.
<outdir> must be new/empty or have been made by this script (marker file
.upstream-prep-out), and must not be inside the repo.

In the commit message (before the first "---") a line
  Co-Authored-By: Claude <model words> <noreply@...>
becomes (one per patch, deduplicated, same position)
  Assisted-by: Claude:claude-<model-words-lowercase-dashed>
BUT only if the kernel tree's Documentation/process/{coding-assistants,
generated-content,submitting-patches}.rst actually prescribes an "Assisted-by:"
tag (KERNEL_TREE, default ~/android/doha-mainline-kernel). If it does not, the
trailer is kept unchanged and a warning is printed: AI involvement stays
disclosed either way. The diff body is never touched.

Reports patches lacking Signed-off-by and a summary count.
U
}

KERNEL_TREE=${KERNEL_TREE:-$HOME/android/doha-mainline-kernel}
MARK=.upstream-prep-out

# Prints 1 if the kernel tree documents an Assisted-by: tag, else 0.
doc_has_tag() {
  local d=$1/Documentation/process f
  for f in coding-assistants.rst generated-content.rst submitting-patches.rst; do
    [ -f "$d/$f" ] && grep -q 'Assisted-by:' "$d/$f" && { echo 1; return; }
  done
  echo 0
}

# convert_one <in> <out> <convert 0|1>; prints one status word on stdout:
# converted | kept | none ; and ",nosob" appended when no Signed-off-by.
convert_one() {
  local in=$1 out=$2 conv=$3
  awk -v conv="$conv" '
    BEGIN { inmsg = 1; seen = 0; sob = 0; st = "none" }
    inmsg && /^---$/ { inmsg = 0 }
    inmsg && /^Signed-off-by:/ { sob = 1 }
    inmsg && /^Co-Authored-By: Claude / {
      if (seen) { next }                      # dedupe
      seen = 1
      if (conv == 1) {
        m = $0; sub(/^Co-Authored-By: Claude /, "", m); sub(/ *<.*$/, "", m)
        gsub(/\./, "-", m); gsub(/ +/, "-", m); m = tolower(m)
        print "Assisted-by: Claude:claude-" m; st = "converted"
      } else { print; st = "kept" }
      next
    }
    { print }
    END { printf "%s%s\n", st, (sob ? "" : ",nosob") > "/dev/stderr" }
  ' "$in" > "$out" 2> "$out.st" || { rm -f "$out" "$out.st"; return 1; }
  cat "$out.st"; rm -f "$out.st"
}

run() {  # run <outdir> [patch...]
  local outdir=$1; shift
  local repo; repo=$(cd "$(dirname "$0")" && git rev-parse --show-toplevel) && [ -n "$repo" ] ||
    { echo "refusing: $0 is not inside a git checkout" >&2; return 2; }
  local patches=("$@") p
  [ ${#patches[@]} -eq 0 ] && patches=("$repo"/mainline/patches/*.patch)
  # check every input before <outdir> is touched: an unmatched glob or a
  # typo would otherwise give an empty copy counted as "no AI trailer"
  for p in "${patches[@]}"; do
    [ -f "$p" ] || { echo "refusing: no such patch: $p" >&2; return 2; }
  done
  mkdir -p "$outdir" || return 2
  local ro; ro=$(cd "$outdir" && pwd -P)
  case "$ro/" in "$repo"/*) echo "refusing: $ro is inside the repo $repo" >&2; return 2;; esac
  if [ -n "$(ls -A "$ro")" ] && [ ! -f "$ro/$MARK" ]; then
    echo "refusing: $ro is non-empty and was not made by upstream-prep.sh" >&2; return 2
  fi
  : > "$ro/$MARK"
  local conv; conv=$(doc_has_tag "$KERNEL_TREE")
  if [ "$conv" = 0 ]; then
    echo "WARNING: $KERNEL_TREE/Documentation/process has no 'Assisted-by:' tag" >&2
    echo "WARNING: (checked coding-assistants, generated-content, submitting-patches)." >&2
    echo "WARNING: keeping 'Co-Authored-By: Claude' unchanged; disclosure stays in place." >&2
    echo "WARNING: generated-content.rst asks for tools/prompts in the changelog or cover letter." >&2
  fi
  local st n=0 nconv=0 nkept=0 nnone=0 nosob=() f
  for p in "${patches[@]}"; do
    f=$(basename "$p")
    st=$(convert_one "$p" "$ro/$f" "$conv") ||
      { echo "error: could not convert $p" >&2; return 1; }
    n=$((n+1))
    case "$st" in
      converted*) nconv=$((nconv+1));;
      kept*) nkept=$((nkept+1));;
      *) nnone=$((nnone+1));;
    esac
    case "$st" in *nosob) nosob+=("$f");; esac
  done
  echo "patches: $n  converted: $nconv  trailer kept: $nkept  no AI trailer: $nnone"
  echo "lacking Signed-off-by: ${#nosob[@]} (the human submitter must sign; not added)"
  [ ${#nosob[@]} -gt 0 ] && [ ${#nosob[@]} -le 5 ] && printf '  %s\n' "${nosob[@]}"
  echo "output: $ro"
}

selftest() {
  local t; t=$(mktemp -d); trap 'rm -rf "$t"' RETURN
  local fail=0 self; self=$(readlink -f "$0")
  mkdir -p "$t/in" "$t/kyes/Documentation/process" "$t/kno/Documentation/process"
  echo 'Assisted-by: AGENT_NAME:MODEL_VERSION' > "$t/kyes/Documentation/process/coding-assistants.rst"
  echo 'nothing' > "$t/kno/Documentation/process/coding-assistants.rst"
  mk() { # name withtrailer withsob
    { echo "From abc Mon Sep 17 00:00:00 2001"; echo "Subject: [PATCH] $1"; echo
      echo "Body text."; echo
      [ "$3" = 1 ] && echo "Signed-off-by: Human <h@example.org>"
      if [ "$2" = 1 ]; then echo "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
        echo "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"; fi
      echo "---"; echo " f | 1 +"; echo
      echo "--- a/f"; echo "+++ b/f"; echo "+Co-Authored-By: Claude in diff"; } > "$t/in/$1.patch"; }
  mk a 1 1; mk b 1 0; mk c 0 1
  chk() { [ "$2" = "$3" ] || { echo "FAIL: $1 (got '$2', want '$3')"; fail=1; }; }
  body() { sed -n '/^---$/,$p' "$1"; }
  local k
  for k in kyes kno; do
    KERNEL_TREE=$t/$k "$self" "$t/out-$k" "$t"/in/*.patch > "$t/log-$k" 2>&1
    local f
    for f in a b c; do
      cmp -s <(body "$t/in/$f.patch") <(body "$t/out-$k/$f.patch") || { echo "FAIL: $k/$f body changed"; fail=1; }
      cmp -s "$t/in/$f.patch" "$t/out-$k/$f.patch" && [ $f != c ] && [ $k = kyes ] && { echo "FAIL: $k/$f unchanged"; fail=1; }
      chk "$k/$f no SoB added" "$(grep -c '^Signed-off-by:' "$t/out-$k/$f.patch")" "$(grep -c '^Signed-off-by:' "$t/in/$f.patch")"
      # only the trailer block differs
      chk "$k/$f diff only trailer" "$(diff "$t/in/$f.patch" "$t/out-$k/$f.patch" | grep -E '^[<>]' | grep -vcE '^[<>] (Co-Authored-By|Assisted-by):')" 0
    done
  done
  chk "yes: one Assisted-by in a" "$(grep -c '^Assisted-by: Claude:claude-opus-5-5$' "$t/out-kyes/a.patch")" 1
  chk "yes: no Co-Authored-By left in message of a" "$(sed '/^---$/,$d' "$t/out-kyes/a.patch" | grep -c '^Co-Authored-By')" 0
  chk "no: one Co-Authored-By kept in a" "$(sed '/^---$/,$d' "$t/out-kno/a.patch" | grep -c '^Co-Authored-By: Claude')" 1
  grep -q WARNING "$t/log-kno" || { echo "FAIL: no warning without doc tag"; fail=1; }
  grep -q 'lacking Signed-off-by: 1' "$t/log-kyes" || { echo "FAIL: SoB report"; fail=1; }
  # guards
  mkdir -p "$t/full"; echo x > "$t/full/x"
  "$self" "$t/full" "$t"/in/a.patch >/dev/null 2>&1 && { echo "FAIL: non-empty dir accepted"; fail=1; }
  "$self" "$(dirname "$self")/../../tmp-inside" >/dev/null 2>&1 && { echo "FAIL: in-repo dir accepted"; fail=1; }
  rmdir "$(dirname "$self")/../../tmp-inside" 2>/dev/null
  "$self" "$t/outm" "$t/in/nonexistent.patch" >/dev/null 2>&1; chk "missing patch refused (exit 2)" "$?" 2
  [ ! -e "$t/outm/nonexistent.patch" ] || { echo "FAIL: empty copy of a missing patch"; fail=1; }
  [ $fail = 0 ] && echo "selftest: ok" || { echo "selftest: FAILED"; return 1; }
}

case "${1:-}" in
  --selftest)
    git -C "$(dirname "$0")" rev-parse --show-toplevel > /dev/null 2>&1 \
      || { echo "SKIP: upstream-prep selftest needs a git checkout (no .git here)"; exit 0; }
    selftest;;
  ""|-h|--help) usage; [ -z "${1:-}" ] && exit 2 || exit 0;;
  *) run "$@";;
esac
