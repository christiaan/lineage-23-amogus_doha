#!/bin/bash
# Syntax check of every script under mainline/android/ (#232): bash -n for bash
# shebangs, dash -n (required; fails without dash) for /system/bin/sh or no shebang, py_compile
# for .py. Names each failing file. Fixture/data dirs are skipped.
# Not scanned: phone scripts built another way than a listed quoted heredoc (bts_phone_script,
# printf, unlisted heredocs); the listed ones get the 32-bit lint only, not a syntax check.
# Usage: android-syntax.sh [DIR]   |   android-syntax.sh selftest
# 32-bit lint (#256): phone shells (mksh) do 32-bit arithmetic and `test -gt`, host shells
# do not, so a host selftest passes while the phone wraps. Phone-side = shebang
# /system/bin/sh, /vendor/bin/sh, /bin/sh or none (bash files are host-side, not checked).
# Flags, inside $(( )) or on a `[ .. -gt|-lt|-ge|-le|-eq|-ne .. ]`/test line: (a) a decimal
# literal over 2147483647, (b) 0x with more than 8 significant hex digits, (c) a *1000
# or 1000* product; anywhere: date +%s%N. A line with `# mksh32-ok: reason` is skipped.
# Bash files: the quoted heredoc bodies that become phone scripts are listed in
# PHONE_HEREDOCS as `file:DELIM:N` (N-th `<<'DELIM'` in the file, path relative to
# mainline/android). Same rules, real line numbers of the bash file. A listed heredoc that
# is not found fails the lint, so the list cannot rot silently; add new phone heredocs here.
PHONE_HEREDOCS="bt-s2idle-check.sh:PHONE:1 p1223e-check.sh:PHONE:1 p1223e-check.sh:PHONE:2
sleep-check.sh:EOF:1
h234-diag.sh:EOS:1 h234-diag.sh:EOS:2 h234-diag.sh:EOS:3 h234-diag.sh:EOS:4
h234-diag.sh:EOS:5"
lint32() {
	lint32_awk '' 0 "$@"
}
# lint32_awk HEREDOC-DELIM N FILE..: with a delimiter, lint only the body of the N-th quoted heredoc
lint32_awk() {
	local hd=$1 hn=$2; shift 2
	awk -v hd="$hd" -v hn="$hn" -v q=39 '
	BEGIN { qc = sprintf("%c", q + 0) }
	function big(n) { sub(/^0+/, "", n); return length(n) > 10 || (length(n) == 10 && n > "2147483647") }
	hd == "" && FNR == 1 { if ($0 ~ /^#!/ && $0 !~ /(^#![ ]*|\/)sh([ ]|$)/) nextfile }
	hd != "" {
		if (inb) { if ($0 == hd) { inb = 0; found = 1; nextfile } }
		else { if (index($0, "<<" qc hd qc) > 0 || index($0, "<<-" qc hd qc) > 0) { if (++seen == hn) { inb = 1; opened = FNR } } ; next }
	}
	/mksh32-ok:/ || /^[ \t]*#/ { next }
	{
		hit = ""
		if ($0 ~ /%s%N/) hit = "date %s%N"
		arith = ""; l = $0
		while ((i = index(l, "$((")) > 0) { l = substr(l, i + 3); j = index(l, "))"); arith = arith " " (j ? substr(l, 1, j - 1) : l) }
		if ($0 ~ /(^|[ \t;&|])(\[|test)[ \t].*-(gt|lt|ge|le|eq|ne)[ \t]/) arith = arith " " $0
		if (arith != "") {
			t = arith
			while (match(t, /0[xX][0-9a-fA-F]+/)) {
				h = substr(t, RSTART + 2, RLENGTH - 2); sub(/^0+/, "", h)
				if (length(h) > 8) hit = hit " hex>32bit"
				t = substr(t, 1, RSTART - 1) " " substr(t, RSTART + RLENGTH)
			}
			if (t ~ /\*[ ]*1000([^0-9]|$)/ || t ~ /(^|[^0-9.])1000[ ]*\*/) hit = hit " *1000 product"
			while (match(t, /[0-9A-Za-z_.]+/)) {
				w = substr(t, RSTART, RLENGTH)
				if (w ~ /^[0-9]+$/ && big(w)) hit = hit " literal>2147483647"
				t = substr(t, RSTART + RLENGTH)
			}
		}
		if (hit != "") { printf "%s:%d: 32-bit:%s\n", FILENAME, FNR, hit; bad = 1 }
	}
	END { if (hd != "" && !found) { printf "%s: 32-bit lint: phone heredoc <<%s #%d not found (update PHONE_HEREDOCS)\n", FILENAME, hd, hn; bad = 1 }; exit bad }' "$@"
}
check_tree() {
	local dir=$1 bad=0 f sh tmp
	sh=$(command -v dash) || { echo "android-syntax: dash not found; install dash (the check relies on its strictness)"; return 2; }
	tmp=$(mktemp -d)
	while IFS= read -r f; do
		case $f in
		*.py) python3 -I -c 'import sys,py_compile; py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)' "$f" "$tmp/c.pyc" 2>"$tmp/err" || { echo "SYNTAX FAIL: $f"; cat "$tmp/err"; bad=1; } ;;
		*.sh) lint32 "$f" >>"$tmp/lint" || bad=1
			case $(head -1 "$f") in
			'#!'*bash*) bash -n "$f" 2>"$tmp/err" ;;
			*) "$sh" -n "$f" 2>"$tmp/err" ;;
			esac || { echo "SYNTAX FAIL: $f"; cat "$tmp/err"; bad=1; } ;;
		esac
	done < <(find "$dir" \( -name fixtures -o -name selftest-data -o -name patches \) -prune -o -type f \( -name '*.sh' -o -name '*.py' \) -print | sort)
	for e in $PHONE_HEREDOCS; do
		f=${e%%:*}; e=${e#*:}
		lint32_awk "${e%:*}" "${e#*:}" "$dir/$f" >>"$tmp/lint" || bad=1
	done
	[ -s "$tmp/lint" ] && cat "$tmp/lint"
	rm -rf "$tmp"
	return $bad
}
if [ "${1:-}" = selftest ]; then
	d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
	PHONE_HEREDOCS=""
	mkdir "$d/sub"
	printf '#!/bin/bash\nif true; then echo ok; fi\n' > "$d/sub/good.sh"
	printf 'x = 1\n' > "$d/good.py"
	check_tree "$d" > "$d/out" || { echo "selftest: good tree failed"; cat "$d/out"; exit 1; }
	printf '#!/system/bin/sh\nif true; then echo ok\n' > "$d/sub/bad-sh.sh"
	! check_tree "$d" > "$d/out" && grep -q 'FAIL: .*bad-sh.sh' "$d/out" || { echo "selftest: broken sh not caught"; exit 1; }
	rm "$d/sub/bad-sh.sh"; printf '#!/bin/bash\nfi\n' > "$d/sub/bad-bash.sh"
	! check_tree "$d" > "$d/out" && grep -q 'FAIL: .*bad-bash.sh' "$d/out" || { echo "selftest: broken bash not caught"; exit 1; }
	rm "$d/sub/bad-bash.sh"; printf 'def (:\n' > "$d/bad.py"
	! check_tree "$d" > "$d/out" && grep -q 'FAIL: .*bad.py' "$d/out" || { echo "selftest: broken py not caught"; exit 1; }
	rm "$d/bad.py"; rm -f "$d/out"
	printf '#!/system/bin/sh\nx=$((1766000000 + 3155760000))\n' > "$d/sub/a.sh"
	printf '#!/vendor/bin/sh\n[ "$v" -gt 3000000000 ] && echo big\n' > "$d/sub/b.sh"
	printf 'x=$((0x1ffffffff & 3))\ny=$((t*1000*2))\nn=$(date +%%s%%N)\n' > "$d/sub/c.sh"
	check_tree "$d" > "$d/out"; for w in a.sh:2 b.sh:2 c.sh:1 c.sh:2 c.sh:3; do grep -q "sub/${w%:*}:${w#*:}: 32-bit" "$d/out" || { echo "selftest: 32-bit hit $w not caught"; cat "$d/out"; exit 1; }; done
	rm "$d/sub/a.sh" "$d/sub/b.sh" "$d/sub/c.sh"
	printf '#!/system/bin/sh\nx=$((2147483647 + 0)); y=$((0x00000000ffffffff & 3)); [ "$v" -gt 5 ]\nz=$((3155760000 + 1)) # mksh32-ok: host-only\n# $((3155760000))\ns=3155760000\n' > "$d/sub/ok1.sh"
	printf '#!/bin/bash\nx=$((3155760000 * 2))\n' > "$d/sub/host.sh"
	check_tree "$d" > "$d/out" || { echo "selftest: false 32-bit positive"; cat "$d/out"; exit 1; }
	# phone heredocs in a bash file: body linted with real line numbers, host lines outside not
	printf '#!/bin/bash\nx=$((3155760000 * 2))\ncat <<'"'"'PHONE'"'"'\nok=1\ny=$((3155760000 + 1))\nz=$((4000000000 + 1)) # mksh32-ok: proven\nPHONE\nw=$((3155760000 + 1))\n' > "$d/sub/hd.sh"
	PHONE_HEREDOCS="sub/hd.sh:PHONE:1"; out=$(check_tree "$d" 2>&1)
	[ "$out" = "$d/sub/hd.sh:5: 32-bit: literal>2147483647" ] || { echo "selftest: phone heredoc hit wrong"; echo "$out"; exit 1; }
	PHONE_HEREDOCS="sub/hd.sh:NOPE:1"; check_tree "$d" > "$d/out" && { echo "selftest: missing heredoc delimiter passed"; exit 1; }
	grep -q 'not found' "$d/out" || { echo "selftest: missing heredoc not reported"; cat "$d/out"; exit 1; }
	PHONE_HEREDOCS="sub/hd.sh:PHONE:2"; check_tree "$d" > "$d/out" && { echo "selftest: missing 2nd heredoc passed"; exit 1; }
	PHONE_HEREDOCS=""; check_tree "$d" > "$d/out"; grep -q 'hd.sh:[0-9]*: 32-bit' "$d/out" && { echo "selftest: host bash linted"; exit 1; }
	echo "selftest ok"; exit 0
fi
check_tree "${1:-$(dirname "$0")/../android}"
