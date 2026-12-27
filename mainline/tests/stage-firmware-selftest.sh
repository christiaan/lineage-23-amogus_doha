#!/bin/bash
# Host selftest of firmware/stage-firmware.sh, sensors/make-hexagonrpcd-tree.sh
# and firmware/fetch-regdb.sh (doha_android#87, backlog 523).
# SAFETY / LICENCE: the real inputs are Qualcomm/Motorola firmware kept
# outside git. Every input here is SYNTHETIC: a few bytes made by this
# script in a temp dir (HOME points there too, so no default path under the
# real ~/doha or ~/android can be reached). No real blob, hash or partition
# image is read, copied or stored. The ".mdt" stubs only carry the 4-byte
# ELF magic the script checks. The network is never used: fetch-regdb.sh runs
# against a fake curl and a tarball of two fake files made here.
# stage-firmware.sh is driven through FW_STAGE (a fake extract.sh staging
# dir), so extract.sh and the partition images are not involved; the EFS
# copies are tiny .zst files made with zstd.
# Documents current behaviour: a missing required blob still writes
# cpio.list (the exit status is what stops the build), see "missing_required".
# Run: bash mainline/tests/stage-firmware-selftest.sh
here=$(cd "$(dirname "$0")" && pwd)
m=$here/..
stage=$m/firmware/stage-firmware.sh hexa=$m/sensors/make-hexagonrpcd-tree.sh regdb=$m/firmware/fetch-regdb.sh
. "$m/android/lib/doha-test.sh"
t=$(mktemp -d) || exit 1; trap 'chmod -R u+w "$t" 2>/dev/null; rm -rf "$t"' EXIT
export HOME=$t/home; mkdir -p "$HOME"
for x in zstd xz tar python3 sha256sum; do command -v $x > /dev/null || { echo "SKIP: no $x"; exit 0; }; done

D=qcom/sm6125/motorola/doha
# ---- fake extract.sh staging dir ---------------------------------------------
# mkstage DIR: files at the paths stage-firmware.sh keeps, 1-6 bytes each.
mkstage() {
	local s=$1 f
	rm -rf "$s"; mkdir -p "$s/$D" "$s/qcom" "$s/ath10k/WCN3990/hw1.0" "$s/qca"
	printf 'S1\n' > "$s/COMPLETE"
	printf 'sha256\tbytes\tpath\tsource\tclass\tuse\tlicence\n' > "$s/MANIFEST.tsv"
	reg() { printf 'x\t1\t%s\tfake:%s\tc\tu\tl\n' "$1" "$1" >> "$s/MANIFEST.tsv"; }
	put() { printf '%s' "${2-B}" > "$s/$1"; reg "$1"; }
	for f in focaltech-ft8719-a0-0000-doha.bin ds_Himax_firmware.bin; do put "$D/$f" 'ab'; done
	put qcom/a630_sqe.fw 'sqe'
	for f in a610_zap adsp cdsp modem ipa_fws venus; do
		printf '\177ELF' > "$s/$D/$f.mdt"; reg "$D/$f.mdt"
		put "$D/$f.b00" 'b0'
	done
	for f in mcfg_hw.mbn mcfg_sw.mbn mbn_hw.txt mbn_sw.txt mbn_hw.dig mbn_sw.dig modemr.jsn modemuw.jsn wlanmdsp.mbn; do put "$D/$f"; done
	put ath10k/WCN3990/hw1.0/board-2.bin 'bd'; put ath10k/WCN3990/hw1.0/firmware-5.bin 'fw5'
	put qca/cmbtfw12.tlv 'bt'; put qca/cmnv12.bin 'nv'
	put qcom/unused-not-in-image.bin 'zz'	# listed by extract.sh, not part of the image
}
mkvendor() { # DIR: fake LineageOS vendor tree for the sensors tree
	local v=$1
	mkdir -p "$v/amogus/proprietary/vendor/etc/sensors" "$v/amogus_doha/proprietary/vendor/etc/sensors/config-doha"
	printf 'file=hw_platform=/sys/devices/soc0/hw_platform\nfile=soc_id=/sys/devices/soc0/soc_id\n' \
		> "$v/amogus/proprietary/vendor/etc/sensors/sns_reg_config"
	printf '{}' > "$v/amogus_doha/proprietary/vendor/etc/sensors/config-doha/a.json"
}
mkregtar() { # OUT.tar: fake persist sensors/ dir (two registry files, one not in the inner dir)
	local d=$t/regsrc; rm -rf "$d"; mkdir -p "$d/sensors/registry/registry"
	printf 'r1' > "$d/sensors/registry/registry/sns_reg_a"; printf 'r2' > "$d/sensors/registry/registry/sns_reg_b"
	printf 'no' > "$d/sensors/registry/file1"
	tar -cf "$1" -C "$d" sensors
}
mkefs() { # DIR: tiny EFS .img.zst copies (-f: remake)
	local d=$1 p; mkdir -p "$d"
	for p in modemst1 modemst2 fsc fsg_a; do printf 'efs-%s' "$p" | zstd -qf -o "$d/$p.img.zst"; done
}
V=$t/vendor; mkvendor "$V"; mkregtar "$t/reg.tar"; mkefs "$t/efs"; mkstage "$t/stage"
# run stage-firmware.sh with the sources redirected into $t; extra env first
st() { ( env VENDOR=$V FW_STAGE=$t/stage REGISTRY_TAR=$t/reg.tar EFS_DIR=$t/efs EFS_SERIAL=TESTSERIAL "$@" bash "$stage" "$DEST" ) > "$t/out" 2>&1; }
DEST=$t/out-firmware

echo "== stage-firmware.sh"
st; rc=$?
doha_expect full_rc "$rc" 0
doha_expect full_summary "$(tail -1 "$t/out" | sed "s|$t|T|g")" "stage-firmware: 39 files, 216 bytes in T/out-firmware (manifest: T/out-firmware/MANIFEST)"
doha_expect full_names "$(cd "$DEST" && ls lib/firmware/$D | head -3 | tr '\n' ' ')" "a610_zap.b00 a610_zap.mdt adsp.b00 "
doha_expect full_unused_skipped "$([ -e "$DEST/lib/firmware/qcom/unused-not-in-image.bin" ] && echo present || echo absent)" absent
doha_expect full_bt_wifi "$(cd "$DEST" && ls lib/firmware/qca lib/firmware/ath10k/WCN3990/hw1.0 | tr '\n' ' ')" "lib/firmware/ath10k/WCN3990/hw1.0: board-2.bin firmware-5.bin  lib/firmware/qca: cmbtfw12.tlv cmnv12.bin "
doha_expect efs_files "$(cd "$DEST/efs" && ls | tr '\n' ' ')" "modem_fs1 modem_fs2 modem_fsc modem_fsg serial "
doha_expect efs_content_mode "$(cat "$DEST/efs/modem_fsc") $(stat -c %a "$DEST/efs/modem_fsc")" "efs-fsc 600"
doha_expect efs_serial "$(cat "$DEST/efs/serial")" TESTSERIAL
doha_expect sensors_tree "$(ls "$DEST/usr/share/qcom/sm6125/Motorola/doha/sensors/registry" | tr '\n' ' ') $(cat "$DEST/usr/share/qcom/sm6125/Motorola/doha/serial")" "sns_reg_a sns_reg_b  unknown"
# cpio.list: dirs first (all "dir" lines before any "file" line), root-owned, efs files 0600
cl=$DEST/cpio.list
doha_expect cpio_dirs_first "$(awk '/^file /{f=1} f && /^dir /{bad=1} END{print bad+0}' "$cl")" 0
doha_expect cpio_first_dir "$(head -1 "$cl")" "dir /efs 0755 0 0"
doha_expect cpio_file_line "$(grep ' /lib/firmware/qca/cmnv12.bin ' "$cl" | sed "s|$t|T|")" "file /lib/firmware/qca/cmnv12.bin T/out-firmware/lib/firmware/qca/cmnv12.bin 0644 0 0"
doha_expect cpio_efs_mode "$(grep ' /efs/modem_fs1 ' "$cl" | sed "s|$t|T|")" "file /efs/modem_fs1 T/out-firmware/efs/modem_fs1 0600 0 0"
doha_expect cpio_counts "$(grep -c '^file ' "$cl") $(find "$DEST" -type f ! -name cpio.list ! -name MANIFEST | wc -l)" "39 39"
doha_expect cpio_every_dir_listed "$(grep '^dir ' "$cl" | wc -l) $(cd "$DEST" && find lib usr efs -type d | wc -l)" "$(cd "$DEST" && find lib usr efs -type d | wc -l) $(cd "$DEST" && find lib usr efs -type d | wc -l)"
# MANIFEST: size column and the first 16 hex of sha256
line=$(grep ' /lib/firmware/qcom/a630_sqe.fw ' "$DEST/MANIFEST")
doha_expect manifest_size "$(echo "$line" | awk '{print $1}')" 3
doha_expect manifest_sha "$(echo "$line" | awk '{print $2}')" "$(printf 'sqe' | sha256sum | cut -c1-16)"
doha_expect manifest_src "$(echo "$line" | sed 's/.*<- //')" "fake:qcom/a630_sqe.fw"
doha_expect manifest_efs_line "$(grep ' /efs/modem_fsg ' "$DEST/MANIFEST" | sed 's/^ *//')" "9  (EFS, not hashed)  /efs/modem_fsg  <- fsg_a.img.zst"
doha_expect manifest_serial "$(grep -c '/efs/serial' "$DEST/MANIFEST")" 1
# switches: no modem (drops wifi, efs, modem files), no dsp (no sensors), no bt
st FW_MODEM=0 FW_DSP=0 FW_BT=0; rc=$?
doha_expect minimal_rc "$rc" 0
doha_expect minimal_tree "$(cd "$DEST" && find . -type f ! -name cpio.list ! -name MANIFEST | sort | tr '\n' ' ')" \
 "./lib/firmware/qcom/a630_sqe.fw ./lib/firmware/$D/a610_zap.b00 ./lib/firmware/$D/a610_zap.mdt ./lib/firmware/$D/ds_Himax_firmware.bin ./lib/firmware/$D/focaltech-ft8719-a0-0000-doha.bin "
doha_expect minimal_no_efs_dir "$([ -e "$DEST/efs" ] && echo present || echo absent)" absent
st FW_MODEM=0 FW_BT=0 FW_SENSORS=1 FW_DSP=0; doha_expect sensors_needs_dsp "$(grep -c 'needs FW_DSP=1' "$t/out") $([ -d "$DEST/usr" ] && echo usr || echo nousr)" "1 nousr"
st FW_TATEST=1; doha_expect tatest_needs_blobs "$? $(grep -c 'cmnlib.mdt\|fpctzapp.mdt' "$t/out")" "1 2"
# regdb dir staged for wifi
mkdir "$t/regdir"; printf 'db' > "$t/regdir/regulatory.db"; printf 'sig' > "$t/regdir/regulatory.db.p7s"; echo "2026.01.01 abc" > "$t/regdir/VERSION"
st REGDB_DIR=$t/regdir; rc=$?
doha_expect regdb_staged "$rc $(cat "$DEST/lib/firmware/regulatory.db.p7s") $(grep -c 'wireless-regdb 2026.01.01' "$DEST/MANIFEST")" "0 sig 2"
# refusals: DEST not named *firmware* is refused before anything is wiped
mkdir "$t/keepme"; touch "$t/keepme/x"
( env FW_STAGE=$t/stage bash "$stage" "$t/keepme" ) > "$t/out" 2>&1; rc=$?
doha_expect dest_name_refused "$rc $([ -e "$t/keepme/x" ] && echo kept) $(grep -c 'named \*firmware\*' "$t/out")" "2 kept 1"
( env FW_STAGE=$t/stage bash "$stage" ) > "$t/out" 2>&1; doha_expect no_arg "$?" 1
rm "$t/stage/COMPLETE"; st; doha_expect no_complete_marker "$? $(grep -c 'no COMPLETE marker' "$t/out")" "2 1"
mkstage "$t/stage"; mv "$t/stage/MANIFEST.tsv" "$t/stage/m"; st; doha_expect no_manifest_tsv "$? $(grep -c 'no MANIFEST.tsv' "$t/out")" "2 1"
mkstage "$t/stage"
# missing required blob: names the file, non-zero, FW_ALLOW_MISSING=1 stages the rest
rm "$t/stage/$D/venus.mdt"; sed -i "/venus.mdt/d" "$t/stage/MANIFEST.tsv"
st; rc=$?
doha_expect missing_required_rc "$rc" 1
doha_expect missing_required_named "$(grep -c "missing: $D/venus.mdt" "$t/out")" 1
doha_expect missing_required_count "$(grep -c 'item(s) missing' "$t/out")" 1
# current behaviour: cpio.list and the other files are still written; only the exit status stops the build
doha_expect missing_required_cpio_written "$([ -s "$DEST/cpio.list" ] && echo yes)" yes
st FW_ALLOW_MISSING=1; doha_expect allow_missing "$?" 0
# an .mdt that is not an ELF file is reported
mkstage "$t/stage"; printf 'XXXX' > "$t/stage/$D/adsp.mdt"; st; doha_expect not_elf "$? $(grep -c 'adsp.mdt is not an ELF' "$t/out")" "1 1"
# optional blobs: missing EFS source and no REGDB file only warn / are skipped
mkstage "$t/stage"; rm "$t/efs/fsc.img.zst"; st; rc=$?
doha_expect missing_efs_named "$rc $(grep -c 'fsc.img.zst' "$t/out")" "1 1"
st FW_EFS=0; doha_expect fw_efs_off "$? $([ -e "$DEST/efs" ] && echo efs || echo noefs)" "0 noefs"
mkefs "$t/efs"
st EFS_SERIAL=; doha_expect no_serial_named "$? $(grep -c 'EFS_SERIAL' "$t/out")" "1 1"
# DEST equal to, inside or above a source dir: refused before anything is wiped (887)
mkstage "$t/stage"
for pair in "$t/firmware:FW_STAGE=$t/firmware" "$t/efsx/firmware:EFS_DIR=$t/efsx" "$t/top/firmware:FW_STAGE=$t/top/firmware/in"; do
	d=${pair%%:*} e=${pair#*:}; mkstage "$d"; [ "$e" = "FW_STAGE=$t/top/firmware/in" ] && mkstage "$t/top/firmware/in"
	( env VENDOR=$V REGISTRY_TAR=$t/reg.tar EFS_DIR=$t/efs EFS_SERIAL=X FW_STAGE=$d "$e" bash "$stage" "$d" ) > "$t/out" 2>&1; rc=$?
	doha_expect "dest_overlap[$e]" "$rc $([ -e "$d/COMPLETE" ] && echo kept) $(grep -c 'overlap' "$t/out")" "2 kept 1"
done
# a MANIFEST.tsv row naming a file that is not there: named, never silent success
mkstage "$t/stage"; rm "$t/stage/qca/cmnv12.bin"
st; doha_expect row_without_file "$? $(grep -c 'cmnv12.bin (listed in' "$t/out")" "1 1"
# a row with a ".." path is refused and nothing is written outside DEST
mkstage "$t/stage"; printf 'x\t1\t%s\tfake\tc\tu\tl\n' "$D/../../../../../evil/adsp.mdt" >> "$t/stage/MANIFEST.tsv"
mkdir -p "$t/evil"; st; doha_expect manifest_dotdot "$? $(grep -c 'unsafe path' "$t/out") $(ls "$t/evil" | wc -l)" "1 1 0"
# nothing staged at all is not a success, even with FW_ALLOW_MISSING=1
mkstage "$t/stage"; printf 'sha256\tbytes\tpath\tsource\tclass\tuse\tlicence\n' > "$t/stage/MANIFEST.tsv"
st FW_ALLOW_MISSING=1 FW_MODEM=0 FW_DSP=0 FW_BT=0; doha_expect zero_files_fail "$? $(grep -c 'nothing staged' "$t/out")" "1 1"
mkstage "$t/stage"
# the script never writes outside DEST: the fake source tree is unchanged
mkefs "$t/efs"; snap() { find "$t/stage" "$t/efs" "$V" "$t/reg.tar" -type f -exec sha256sum {} + | sort; }
before=$(snap); st; doha_expect sources_untouched "$([ "$before" = "$(snap)" ] && echo same)" same

echo "== make-hexagonrpcd-tree.sh"
O=$t/hexa
hx() { ( env VENDOR_TREE=$V REGISTRY_TAR=$t/reg.tar KERNEL_TREE=$t/nokernel "$@" ) > "$t/out" 2>&1; }
hx QUIET=1 python3 -I "$hexa" "$O"; rc=$?
doha_expect hexa_rc_summary "$rc $(cat "$t/out")" "0 hexagonrpcd tree: 5 files (config 0, registry 2), 96 bytes"
doha_expect hexa_tree "$(cd "$O" && find . | sort | tr '\n' ' ')" ". ./acdb ./dsp ./sensors ./sensors/config ./sensors/registry ./sensors/registry/sns_reg_a ./sensors/registry/sns_reg_b ./sensors/sns_reg.conf ./socinfo ./socinfo/hw_platform ./socinfo/soc_id "
doha_expect hexa_registry_inner_only "$(ls "$O/sensors/registry" | tr '\n' ' ')" "sns_reg_a sns_reg_b "
doha_expect hexa_soc0_shim "$(cat "$O/socinfo/soc_id") $(cat "$O/socinfo/hw_platform")" "394 IDP"
touch "$O/stale"; hx QUIET=1 python3 -I "$hexa" "$O"; rc=$?
doha_expect hexa_rebuild "$rc $([ -e "$O/stale" ] && echo stale || echo rebuilt)" "0 rebuilt"
hx QUIET=1 SNS_CONFIG=doha python3 -I "$hexa" "$O"; doha_expect hexa_config_doha "$? $(ls "$O/sensors/config")" "0 a.json"
# inputs are read only: nothing outside OUT_DIR changed
doha_expect hexa_inputs_untouched "$(find "$V" "$t/reg.tar" -newer "$O/sensors/sns_reg.conf" | wc -l)" 0
# refusals: a directory that isn't this script's tree (the fake $HOME here; "/" is never passed to the script), bad SNS_CONFIG, missing input
mkdir -p "$HOME/keep"; touch "$HOME/keep/x"
# "/" is deliberately not passed: the guard is "exists and has no sensors/sns_reg.conf", the same for any directory
for d in "$HOME" "$t/keepme"; do
	hx QUIET=1 python3 -I "$hexa" "$d"; rc=$?
	doha_expect "hexa_refuse[$d]" "$rc $(grep -c 'refusing to wipe' "$t/out")" "1 1"
done
doha_expect hexa_home_kept "$([ -e "$HOME/keep/x" ] && [ -e "$t/keepme/x" ] && echo kept)" kept
hx QUIET=1 SNS_CONFIG=bogus python3 -I "$hexa" "$O"; doha_expect hexa_bad_config "$? $(grep -c 'must be empty or doha' "$t/out")" "1 1"
hx QUIET=1 REGISTRY_TAR=$t/none.tar python3 -I "$hexa" "$O"; doha_expect hexa_missing_input "$? $(grep -c 'missing input' "$t/out")" "1 1"
hx QUIET=1 VENDOR_TREE=$t/novendor python3 -I "$hexa" "$O"; doha_expect hexa_missing_vendor "$?" 1
# an empty registry is an error; a registry member with a path is refused
rm -rf "$t/e"; mkdir -p "$t/e/sensors/registry/registry"; tar -cf "$t/empty.tar" -C "$t/e" sensors
hx QUIET=1 REGISTRY_TAR=$t/empty.tar python3 -I "$hexa" "$t/hexa2"; doha_expect hexa_empty_registry "$? $(grep -c 'empty sensor registry' "$t/out")" "1 1"
# an sns_reg.conf asking for an unknown soc0 attribute is refused
printf 'file=x=/sys/devices/soc0/unknown_attr\n' > "$V/amogus/proprietary/vendor/etc/sensors/sns_reg_config"
hx QUIET=1 python3 -I "$hexa" "$t/hexa3"; doha_expect hexa_unknown_soc0 "$? $(grep -c 'no soc0 value for unknown_attr' "$t/out")" "1 1"
mkvendor "$V"
# default OUT_DIR is under $HOME (the fake one here)
hx QUIET=1 python3 -I "$hexa"; doha_expect hexa_default_out "$? $([ -e "$HOME/doha/mainline/hexagonrpcd-tree/sensors/sns_reg.conf" ] && echo home)" "0 home"
# non-quiet run prints the soc0 report against a fake kernel socinfo.c
mkdir -p "$t/kern/drivers/soc/qcom"; printf 'attr.soc_id = x; attr.revision = y;\nqcom_board_id(SM6125)\n' > "$t/kern/drivers/soc/qcom/socinfo.c"
hx KERNEL_TREE=$t/kern python3 -I "$hexa" "$t/hexa4"; doha_expect hexa_report "$? $(grep -c 'SM6125 (id 394) in socinfo soc_id table: yes' "$t/out") $(grep -c 'hw_platform .*MISSING' "$t/out")" "0 1 1"

echo "== fetch-regdb.sh"
V0=2026.00.01
mkdir -p "$t/rd/wireless-regdb-$V0"; printf 'FAKEDB' > "$t/rd/wireless-regdb-$V0/regulatory.db"; printf 'FAKESIG' > "$t/rd/wireless-regdb-$V0/regulatory.db.p7s"
tar -cJf "$t/regdb.tar.xz" -C "$t/rd" "wireless-regdb-$V0"
good=$(sha256sum < "$t/regdb.tar.xz" | cut -d' ' -f1)
mkdir "$t/cb"
cat > "$t/cb/curl" <<'E'
#!/bin/sh
# fake curl: copies $FAKE_TARBALL to the -o file; logs the URL; no network
out= url=
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; -*) ;; *) url=$1 ;; esac; shift; done
echo "$url" >> "$T/curl.log"
[ -n "$FAKE_CURL_FAIL" ] && exit 22
cp "$FAKE_TARBALL" "$out"
E
chmod +x "$t/cb/curl"
rg() { ( env T=$t PATH=$t/cb:$PATH FAKE_TARBALL=$t/regdb.tar.xz REGDB_VERSION=$V0 REGDB_URL=http://fake.invalid/regdb.tar.xz "$@" ) > "$t/out" 2>&1; }
rg REGDB_SHA256=$good bash "$regdb" "$t/rdir"; rc=$?
doha_expect regdb_ok "$rc $(grep -v 'overridden from the environment' "$t/out" | sed "s|$t|T|") $(cat "$t/rdir/regulatory.db") $(cat "$t/rdir/regulatory.db.p7s")" "0 T/rdir FAKEDB FAKESIG"
doha_expect regdb_version_file "$(cat "$t/rdir/VERSION")" "$V0 $good"
doha_expect regdb_sums "$(cd "$t/rdir" && sha256sum -c --quiet SHA256SUMS && echo ok)" ok
doha_expect regdb_one_download "$(wc -l < "$t/curl.log")" 1
rg REGDB_SHA256=$good bash "$regdb" "$t/rdir"; doha_expect regdb_cache_hit "$? $(wc -l < "$t/curl.log")" "0 1"
printf 'tampered' > "$t/rdir/regulatory.db"
rg REGDB_SHA256=$good bash "$regdb" "$t/rdir"; doha_expect regdb_cache_tampered_redownload "$? $(cat "$t/rdir/regulatory.db") $(wc -l < "$t/curl.log")" "0 FAKEDB 2"
# bad hash: refused, nothing installed
rg REGDB_SHA256=0000000000000000000000000000000000000000000000000000000000000000 bash "$regdb" "$t/rbad"; rc=$?
doha_expect regdb_bad_hash "$rc $(grep -c 'sha256 mismatch' "$t/out") $(ls "$t/rbad" | wc -l)" "1 1 0"
# download failure
rg FAKE_CURL_FAIL=1 REGDB_SHA256=$good bash "$regdb" "$t/rfail"; doha_expect regdb_download_fail "$? $(grep -c 'download failed' "$t/out") $(ls "$t/rfail" 2>/dev/null | wc -l)" "1 1 0"
# tarball without the files
mkdir -p "$t/rd2/wireless-regdb-$V0"; printf 'x' > "$t/rd2/wireless-regdb-$V0/other"; tar -cJf "$t/rd2.tar.xz" -C "$t/rd2" "wireless-regdb-$V0"
rg FAKE_TARBALL=$t/rd2.tar.xz REGDB_SHA256=$(sha256sum < "$t/rd2.tar.xz" | cut -d' ' -f1) bash "$regdb" "$t/rnofile"; doha_expect regdb_missing_files "$? $(grep -c 'not in the tarball' "$t/out")" "1 1"
# tarball with members "../x" and an absolute path next to the real files: only the two named files are extracted
mkdir -p "$t/rd3/wireless-regdb-$V0" "$t/rd3/sub"; cp "$t/rd/wireless-regdb-$V0"/* "$t/rd3/wireless-regdb-$V0/"; printf 'EVIL' > "$t/rd3/evil"
tar -cJf "$t/rd3.tar.xz" -P --transform="s|^evil|../evil|;s|^t-abs|$t/abs-evil|" -C "$t/rd3" "wireless-regdb-$V0" evil
rg FAKE_TARBALL=$t/rd3.tar.xz REGDB_SHA256=$(sha256sum < "$t/rd3.tar.xz" | cut -d' ' -f1) bash "$regdb" "$t/rtraverse"; rc=$?
doha_expect regdb_traversal_members_ignored "$rc $(ls "$t/rtraverse" | tr '\n' ' ') $([ -e "$t/evil-outside" ] && echo escaped)$([ -e "$t/abs-evil" ] && echo escaped)" "0 SHA256SUMS VERSION regulatory.db regulatory.db.p7s  "
# a failed download leaves no valid cache: the next run downloads again
rg REGDB_SHA256=$good bash "$regdb" "$t/rhalf" > /dev/null; n=$(wc -l < "$t/curl.log")
printf 'tampered' > "$t/rhalf/regulatory.db"
rg FAKE_CURL_FAIL=1 REGDB_SHA256=$good bash "$regdb" "$t/rhalf"; rc=$?
doha_expect regdb_failed_redownload_invalidates "$rc $([ -e "$t/rhalf/VERSION" ] && echo VERSION)" "1 "
n=$(wc -l < "$t/curl.log"); rg REGDB_SHA256=$good bash "$regdb" "$t/rhalf"; doha_expect regdb_after_failure_downloads "$? $(( $(wc -l < "$t/curl.log") - n ))" "0 1"
# a half-written DIR (files, no VERSION; or VERSION without SHA256SUMS) reads as invalid
rm -f "$t/rhalf/SHA256SUMS"; n=$(wc -l < "$t/curl.log"); rg REGDB_SHA256=$good bash "$regdb" "$t/rhalf"
doha_expect regdb_no_sums_redownload "$? $(( $(wc -l < "$t/curl.log") - n ))" "0 1"
rm -f "$t/rhalf/regulatory.db.p7s"; n=$(wc -l < "$t/curl.log"); rg REGDB_SHA256=$good bash "$regdb" "$t/rhalf"
doha_expect regdb_missing_file_redownload "$? $(( $(wc -l < "$t/curl.log") - n )) $(cat "$t/rhalf/regulatory.db.p7s")" "0 1 FAKESIG"
# environment overrides are accepted but announced on stderr
doha_expect regdb_override_warned "$(grep -c 'overridden from the environment' "$t/out")" 1
# pinned defaults: the real URL names the pinned version, never fetched here
doha_expect regdb_default_pin "$(grep -c '^REGDB_URL=\${REGDB_URL:-https://mirrors.edge.kernel.org/.*wireless-regdb-\$REGDB_VERSION.tar.xz}' "$regdb")" 1
bash "$regdb" > /dev/null 2>&1; doha_expect regdb_no_arg "$?" 1
doha_summary "stage-firmware selftest"
