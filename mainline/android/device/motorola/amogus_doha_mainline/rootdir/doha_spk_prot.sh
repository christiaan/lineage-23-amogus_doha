#!/vendor/bin/sh
# CS35L41 speaker protection, the userspace half (doha_android#366).
# Usage: doha_spk_prot.sh check | apply
# Why this exists: the ASoC cs35l41 driver loads the protection firmware
# (wmfw + tuning bin) on DAPM power-up, silently accepts a missing .bin
# (bare firmware, default tuning, not the speaker model), and on a DT system
# applies no calibration at all (docs/mainline/AUDIO.md, "Exact load
# sequence from the driver code"). This does the two checks and the
# calibration write the driver doesn't.
#
#   check  (post-fs-data) both amps need their wmfw AND bin under
#          /vendor/firmware/cirrus/ (names: see fw_ok). A missing file is
#          logged as an error and vendor.doha.audio.spkprot becomes
#          "nofw". Also warns about stock's file names lying around: the
#          loader falls back to them and would then load a firmware whose
#          bin we can't vouch for.
#   apply  (every time doha-audio-init reports mixer=ok, so also after an
#          ADSP restart; doha_spk_prot.rc) refuses unless doha-audio-init
#          reports the gain cap verified (mixer=ok) and the firmware is
#          complete and the calibration of BOTH amps is valid. Then, per
#          amp: Preload Switch on (the driver loads wmfw and bin), and
#          CAL_AMBIENT, CAL_R, CAL_STATUS=1, CAL_CHECKSUM=CAL_R+1 (each a
#          big-endian 32-bit word, see setword), in the
#          order cs_amp_write_cal_coeffs() uses, each read back.
#          Last, and only when all of that held: the SPK amp's protection
#          DSP goes into the playback path (dsp_route: "SPK DSP RX1/RX2
#          Source" ASPRX1, then "SPK PCM Source" DSP, each read back).
#
# Why DSP in the path (#366, backlog 1036): with PCM Source ASP the
# firmware is loaded and calibrated but never runs. cs_dsp_run() is called
# only from the cs35l41 "DSP1" DAPM widget, which powers up only when it
# has a sink, i.e. PCM Source DSP (cs35l41.c audio map); the Preload
# Switch only loads it. So with ASP the speaker plays with no thermal or
# excursion protection at all, only doha-audio-init's gain cap. Stock does
# the same switch (vendor mixer_paths.xml "speaker": SPK/RCV PCM Source
# DSP, DSP RX1/RX2 Source ASPRX1), and so does upstream's Steam Deck UCM
# (alsa-ucm-conf ucm2/AMD/acp5x/HiFi.conf).
# Order matters: CAL_* are written while the core is stopped, so they sit
# in cs_dsp's control cache; the first stream through the route powers
# DSP1, and cs_dsp_run() writes the cache to the DSP (cs_dsp_coeff_sync_
# controls) before it starts the core. Switching to DSP after the CAL
# read-back, and doha-audio-init opening the route only on this run's
# "ready", is what guarantees the firmware never runs uncalibrated.
# The RCV amp (earpiece) stays on ASP: it plays only in calls, at the
# kernel's earpiece cap (analog <= 4), as stock's "handset" path does.
#
# Fallback, the safe option, on any refusal or failed write: both
# "DSP1 Preload Switch" off and "PCM Source" ASP, i.e. the amps run
# without their DSP exactly as doha-audio-init left them, and the state is
# not ready, so doha-audio-init keeps the speaker route off. The gain cap
# is never touched or raised here. If the DSP doesn't start at the first
# stream (cs_dsp_run fails), the amp's input is a stopped DSP: the
# expected result is silence, not unprotected sound (not tested on
# purpose).
#
# Calibration source: persist's factory/audio/{spk,rcv}_{cal_r,ambient}
# (decimal text, no newline), mounted READ ONLY by init at
# /mnt/vendor/persist-spk for the duration of apply; this script only
# reads. The files carry no checksum, so CAL_CHECKSUM is computed;
# if a <amp>_cal_checksum file exists next to them it must equal CAL_R+1.
# Ranges: CAL_R 1000..65535 (4 to 5 digits, u16), ambient 0..60 C (s8).
# CAL_STATUS: 1 = "calibration done, values valid". For the CS35L41 the
# kernel never interprets the value: cs_amp_write_cal_coeffs() writes the
# caller's calStatus as is (cs-amp-lib.c:155), and cs35l41_hda.c only
# writes the cal_data it fetched from EFI (cs35l41_hda.c:406-414, :453),
# no check of the status value. The meaning of 1 comes from the
# same protection firmware family and cs-amp-lib flow on the CS35L56:
# CS35L56_CAL_STATUS_SUCCESS 1 (include/sound/cs35l56.h:299; 3 is
# OUT_OF_RANGE, :300), which cs35l56-shared.c:1052-1056 polls for after
# the firmware's own calibration run. Not proven on the CS35L41 by any
# kernel source (7.4 tree), but the phone's dmesg (#366, p1223d-1) shows
# the amps' protection firmware completing with 1 written and read back.
# The write is only accepted if it reads back (a missing or different
# value refuses, see setword).
# State: vendor.doha.audio.spkprot = running (apply started) | nofw | nocard | nocap | nomount |
# nocal | badcal | calfail | routefail | stale | dspon | ready. dspon: a failed apply's
# DSP-off could not set PCM Source ASP even on retry, so the speaker route
# was switched off (unsafe, not just failed). routefail: calibration fine,
# but the SPK DSP routing was refused or read back wrong. stale: a newer
# setup started while this apply ran; the newer apply decides, this one
# leaves the amps alone (its final state carries its own, old generation).
# ready: calibrated on both amps AND SPK PCM Source reads DSP.
# Test overrides: DOHA_SPK_FW_DIR, DOHA_SPK_CAL_DIR, DOHA_SPK_CARD,
# DOHA_SPK_MIXER_STATE, DOHA_SPK_MNT, DOHA_SPK_MOUNTS, DOHA_SPK_KMSG (all
# unset on the phone), TINYMIX.
TINYMIX=${TINYMIX:-/vendor/bin/tinymix}
FW=${DOHA_SPK_FW_DIR:-/vendor/firmware/cirrus}
CAL=${DOHA_SPK_CAL_DIR:-/mnt/vendor/persist-spk/factory/audio}
MNT=${DOHA_SPK_MNT:-/mnt/vendor/persist-spk}
MOUNTS=${DOHA_SPK_MOUNTS:-/proc/mounts}
CARD_ID=Motoroladoha
# Every tinymix call runs under toybox timeout (-k: SIGKILL 1 s after the
# TERM): this script runs from init via `exec`, so a hung control ioctl
# (Preload waiting on wm_adsp, a wedged ADSP) must not hang init. A call that
# timed out exits 124 (137 when it needed the KILL) and counts as a failure
# on its path; no path retries or probes after a timeout.
TMX_SECS=${DOHA_SPK_TMX_SECS:-3}
tmx() { timeout -k 1 "$TMX_SECS" "$TINYMIX" "$@"; }
timed_out() { [ "$1" = 124 ] || [ "$1" = 137 ]; }
tag=doha-spk-prot

# Both logcat and the kernel log. The kernel log is the one to read
# (`dmesg | grep doha-spk-prot`): logcat's main buffer rolls over during the
# first boot (p1223b: nothing older than ~35 s left in it).
# Kernel log device: /dev/kmsg is 0600 root:root (first-stage init's mknod)
# and this runs as uid system, so p1222e/p1223b's `echo > /dev/kmsg` was
# refused by plain DAC (EACCES, hence no avc) and 2>/dev/null hid it.
# /dev/kmsg_debug (0622, made on debuggable builds; init's stdio_to_kmsg
# uses it, which is how doha-audio-init's lines get out) takes the write.
# /dev/kmsg stays as the fallback for a root caller. Only existing nodes
# are tried, so nothing is ever created.
kmsg() {
	local k
	for k in ${DOHA_SPK_KMSG:-/dev/kmsg_debug /dev/kmsg}; do
		[ -e "$k" ] || continue
		{ echo "$tag: $*" >> "$k"; } 2> /dev/null && return 0
	done
	return 0
}
loge() { log -p e -t $tag "$*"; kmsg "$*"; return 0; }
logi() { log -p i -t $tag "$*"; kmsg "$*"; return 0; }
# Generation (doha-audio-init's setup counter) this run belongs to, read once
# at the start. The final state goes out as "<gen>:<state>" in one write for
# the route gate, which accepts only the current generation. The plain
# vendor.doha.audio.spkprot (read by audio-check, call-audio, ...) is written
# only while the generation is still current, so a late apply of an older
# generation cannot leave a stale ready there.
GEN=$(getprop vendor.doha.audio.spkprot_gen)
state() {
	[ "$(getprop vendor.doha.audio.spkprot_gen)" = "$GEN" ] &&
		setprop vendor.doha.audio.spkprot "$1"
	[ "$1" = running ] || setprop vendor.doha.audio.spkprot_final "$GEN:$1"
	return 0
}

# fw_ok amp(spk|rcv): wmfw and bin present and non-empty, by the loader's
# rules: a suffixed wmfw takes only the suffixed bin; the unsuffixed wmfw
# also accepts the unsuffixed bin.
fw_ok() {
	local a=$1 p=$FW/cs35l41-dsp1-spk-prot-doha
	if [ -s "$p-$a.wmfw" ]; then
		[ -s "$p-$a.bin" ] && return 0
		loge "ERROR: $p-$a.bin missing or empty (the driver would load bare firmware)"
		return 1
	fi
	if [ -s "$p.wmfw" ]; then
		{ [ -s "$p-$a.bin" ] || [ -s "$p.bin" ]; } && return 0
		loge "ERROR: no tuning bin for the $a amp ($p-$a.bin, $p.bin)"
		return 1
	fi
	loge "ERROR: no protection firmware for the $a amp ($p-$a.wmfw, $p.wmfw)"
	return 1
}

check_fw() {
	local bad=0
	fw_ok spk || bad=1
	fw_ok rcv || bad=1
	if [ -e "$FW/cs35l41-dsp1-spk-prot.wmfw" ] || [ -e "$FW/cs35l41-dsp1-spk-prot.bin" ]; then
		loge "ERROR: stock-named $FW/cs35l41-dsp1-spk-prot.* present: the loader falls back to it; remove it"
		bad=1
	fi
	return $bad
}

# num FILE MIN MAX: print the file's decimal value if it is all digits and
# in range. No trailing newline in the file, so `read` returns 1 at EOF.
num() {
	local v=
	[ -r "$1" ] || return 1
	read -r v < "$1" || [ -n "$v" ] || return 1
	case $v in '' | *[!0-9]*) return 1 ;; esac
	[ ${#v} -le 6 ] || return 1
	while [ ${#v} -gt 1 ] && [ "${v#0}" != "$v" ]; do v=${v#0}; done
	[ "$v" -ge "$2" ] && [ "$v" -le "$3" ] || return 1
	echo "$v"
}

# read_cal amp: sets r_$amp (CAL_R), t_$amp (ambient); 1 and a state if bad.
read_cal() {
	local a=$1 r t c
	if [ ! -r "$CAL/${a}_cal_r" ] || [ ! -r "$CAL/${a}_ambient" ]; then
		loge "no calibration for the $a amp in $CAL, refusing (DSP stays off)"
		state nocal; return 1
	fi
	r=$(num "$CAL/${a}_cal_r" 1000 65535) &&
		t=$(num "$CAL/${a}_ambient" 0 60) || {
		loge "bad calibration values for the $a amp (cal_r 1000..65535, ambient 0..60), refusing"
		state badcal; return 1
	}
	if [ -e "$CAL/${a}_cal_checksum" ]; then
		c=$(num "$CAL/${a}_cal_checksum" 0 65536) && [ "$c" = $((r + 1)) ] || {
			loge "checksum of the $a calibration is not CAL_R+1, refusing"
			state badcal; return 1
		}
	fi
	eval "r_$a=$r t_$a=$t"
}

card=
card_number() {
	local l
	if [ -n "$DOHA_SPK_CARD" ]; then echo "$DOHA_SPK_CARD"; return 0; fi
	l=$(readlink "/proc/asound/$CARD_ID" 2> /dev/null) || return 1
	case $l in card[0-9]*) echo "${l#card}" ;; *) return 1 ;; esac
}
# mix control value: a failure is logged with the control and tinymix's exit
# code; a control that doesn't exist at all is logged loudly (the RCV names
# are unconfirmed).
mix() {
	local rc
	tmx -D "$card" "$1" "$2" > /dev/null 2>&1 && return 0
	rc=$?
	if timed_out $rc; then
		loge "tinymix '$1' = $2 timed out after ${TMX_SECS} s"
	elif tmx -D "$card" -v "$1" > /dev/null 2>&1; then
		loge "tinymix '$1' = $2 failed (exit $rc)"
	else
		loge "ERROR: control '$1' does not exist or is not readable (exit $rc): name unconfirmed?"
	fi
	return $rc
}

# mix2 control value: mix, and once more if refused.
mix2() {
	mix "$1" "$2" && return 0
	timed_out $? && return 124
	mix "$1" "$2"
}

# The safe state: no DSP in the path, no firmware loaded on purpose. Each
# control on its own, tried twice, each failure logged by mix. If a
# PCM Source write is still refused after the retry, the DSP may be in the
# path of an amp whose calibration is not verified: then the speaker route
# is switched off (the control doha-audio-init turns off when the gain cap
# fails; no new control), state dspon, and this returns 1. A refused Preload
# off alone is only a warning (Source is ASP, the DSP is bypassed).
RESTART=0
# pstate amp: the amp's Preload Switch as on | off | unknown. Only a read that
# positively says Off/0 is "off"; a timeout, a failed or an empty read is
# "unknown" (the ADSP may be wedged or restarting), never taken for off.
pstate() {
	local v
	v=$(tmx -D "$card" -v "$1 DSP1 Preload Switch" 2> /dev/null | tr -d ' \n') || v=
	case $v in
	1 | On | on) echo on ;;
	0 | Off | off) echo off ;;
	*) echo unknown ;;
	esac
}
dsp_off() {
	local p bad=0
	[ -n "$card" ] || return 0
	for p in SPK RCV; do
		mix2 "$p PCM Source" ASP || bad=1
		# After an ADSP restart (RESTART=1) the amps keep good firmware
		# loaded; Preload 0 would unload it and Preload 1 could not bring
		# the CAL_* controls back (#366). Source ASP bypasses the DSP anyway.
		[ "$RESTART" = 1 ] && continue
		mix2 "$p DSP1 Preload Switch" 0 ||
			loge "WARNING: $p Preload Switch still on (firmware loaded, DSP bypassed)"
	done
	[ $bad = 0 ] && return 0
	loge "ERROR: DSP not off (PCM Source ASP refused), leaving the speaker route off"
	mix2 "PRI_MI2S_RX Audio Mixer MultiMedia2" 0 ||
		loge "ERROR: the speaker route could not be switched off"
	state dspon
	return 1
}

is_mounted() { grep -q " $MNT " "$MOUNTS" 2> /dev/null; }

# The firmware loads ASYNCHRONOUSLY: the Preload write only queues
# wm_adsp's boot_work (wm_adsp_early_event, PRE_PMU), the write returns at
# once, and the CAL_* controls are created by cs_dsp while it parses the
# wmfw, about a second later. Writing them right after Preload therefore
# hit "control does not exist" (p1222e: state calfail, the RCV amp never
# even asked for its firmware). So: switch both amps on first, then wait
# for each amp's CAL_R control to appear, then write.
preload() { # P: Preload Switch on (not when it already is: restart)
	# After a restart only an amp that positively reads Off gets the write;
	# On keeps its firmware, unknown is left alone (wait_cal then decides).
	[ "$RESTART" = 1 ] && [ "$(pstate "$1")" != off ] && return 0
	mix "$1 DSP1 Preload Switch" 1 || { loge "$1: Preload Switch not accepted"; return 1; }
}
# 10 s is not too short: at boot the control showed ~1-2 s after the firmware
# load began (p1228-1: wmfw 28.09, CAL_* written 31.6). After an ADSP restart
# (p1228-1, 214 s) it did not appear in 10 s and the kernel log shows no
# cs35l41 DSP1 firmware load at all up to 266 s, so waiting longer would not
# have helped; why the load does not start then is open (guess: the Preload
# switch still reads On from the earlier apply, so writing 1 is no change and
# queues no load). With the gate now closed on calfail that costs the speaker
# until the next reboot, not safety.
wait_cal() { # P: wait up to 10 s for the firmware's CAL_R control to exist
	local i=0 c="$1 DSP1 Protection cd CAL_R" end r
	end=$(($(date +%s) + 10))
	while [ $i -lt 100 ] && [ "$(date +%s)" -lt $end ]; do
		tmx -D "$card" -v "$c" > /dev/null 2>&1
		r=$?
		[ $r = 0 ] && return 0
		# a hung control ioctl: stop probing, the caller turns the DSP off
		timed_out $r && { loge "$1: tinymix timed out reading '$c'"; return 1; }
		sleep 0.1
		i=$((i + 1))
	done
	loge "$1: control '$c' did not appear within 10 s of Preload (firmware load failed or the control is named differently: tinymix -D $card controls | grep CAL)"
	return 1
}

# The CAL_* controls are cs_dsp coefficient controls: BYTES, 4 bytes, one
# BIG-endian 32-bit DSP word (cs_amp_write_cal_coeff() does cpu_to_be32()).
# tinymix (external/tinyalsa, 24.0) handles a BYTES control its own way:
#  - a write takes one argument PER BYTE, each 0..255: `tinymix C 28` set
#    byte 0 only (p1223b: SPK CAL_AMBIENT read `1c 00 00 00`, i.e.
#    0x1c000000), and CAL_R (> 255) is refused with exit 1;
#  - a successful write still exits 2 (tinymix_set_value returns ENOENT
#    after tinymix_set_byte_ctl), so the exit code says nothing: in p1223b
#    the first write "failed" with exit 2 and gave calfail;
#  - `-v` prints " %02x" per byte from a signed char, so a byte >= 0x80
#    shows as ffffffXX.
# So: write the four big-endian bytes, ignore the exit code, read the word
# back and compare.
# No arithmetic on a full 32-bit word: Android's sh (mksh) does 32-bit
# signed $(( )), so shifting four bytes into one number wraps negative when
# the top bit is set (#366, #256). Words are handled as 8 lowercase hex
# digits and compared as strings. Each byte (0..255) is the only number
# that gets arithmetic.
hex8() { # VALUE: decimal (at most 9 digits) or 0x + 8 hex digits -> 8 lowercase hex digits
	local h
	case $1 in
	0x*)
		h=$(printf %s "${1#0x}" | tr A-F a-f)
		case $h in *[!0-9a-f]*) return 1 ;; esac
		[ ${#h} = 8 ] || return 1
		echo "$h" ;;
	'' | *[!0-9]*) return 1 ;;
	*)
		[ ${#1} -le 9 ] || return 1
		printf '%08x\n' "$1" ;;
	esac
}
be32() { # 8 hex digits -> four decimal byte arguments, big-endian
	local h=$1 t u
	t=${h#??}; u=${t#??}
	echo "$((0x${h%??????})) $((0x${t%????})) $((0x${u%??})) $((0x${u#??}))"
}
word() { # control: print its 4 bytes as 8 lowercase hex digits
	local out b n=0 v=
	out=$(tmx -D "$card" -v "$1" 2> /dev/null | head -n 1)
	for b in $out; do
		case $b in *[!0-9a-fA-F]*) return 1 ;; ?) b=0$b ;; esac
		b=${b#"${b%??}"}
		v=$v$b
		n=$((n + 1))
	done
	[ $n = 4 ] && printf %s "$v" | tr A-F a-f
}
setword() { # control value
	local rc v w
	w=$(hex8 "$2") || { loge "ERROR: '$1': bad value '$2'"; return 1; }
	tmx -D "$card" "$1" $(be32 "$w") > /dev/null 2>&1
	rc=$?
	v=$(word "$1") || {
		loge "ERROR: cannot read back '$1' as a 4-byte word (tinymix write exit $rc), not accepting it"
		return 1
	}
	[ "$v" = "$w" ] || { loge "'$1' reads 0x$v after writing $2 (0x$w) (tinymix write exit $rc)"; return 1; }
}

# setenum control value: write an enum control and read it back (tinymix
# -v prints the current enum string only).
setenum() {
	local v
	mix "$1" "$2" || return 1
	v=$(tmx -D "$card" -v "$1" 2> /dev/null | head -n 1 | tr -d ' \r')
	[ "$v" = "$2" ] && return 0
	loge "'$1' reads '${v:-nothing}' after writing $2"
	return 1
}
# dsp_route: the SPK amp's protection DSP into the playback path. Called only
# after both amps' CAL_* are written and read back. DSP RX1 and RX2 both take
# the amp's own slot (ASPRX1), as stock's mixer_paths and the HDA driver's
# cs35l41_hda_set_mixer for a left/right amp do; the kernel default RX2 =
# ASPRX2 would also power the second RX slot. rc 2: the generation moved on
# (a newer setup wrote PCM Source ASP and owns the amps now).
dsp_route() {
	if [ "$(getprop vendor.doha.audio.spkprot_gen)" != "$GEN" ]; then
		loge "setup generation changed during apply (was ${GEN:-unset}): SPK PCM Source not switched to DSP, the newer apply decides"
		return 2
	fi
	setenum "SPK DSP RX1 Source" ASPRX1 && setenum "SPK DSP RX2 Source" ASPRX1 &&
		setenum "SPK PCM Source" DSP || return 1
	# The three tinymix calls can take seconds (3 s timeout each): a newer
	# setup may have bumped the generation and written ASP meanwhile. Re-read
	# after the DSP write and take it back, so the newer apply's ASP stands.
	if [ "$(getprop vendor.doha.audio.spkprot_gen)" != "$GEN" ]; then
		loge "setup generation changed while switching to DSP (was ${GEN:-unset}): SPK PCM Source put back on ASP, the newer apply decides"
		mix2 "SPK PCM Source" ASP || loge "ERROR: SPK PCM Source could not be put back on ASP"
		return 2
	fi
	return 0
}

write_cal() { # P amp: the four CAL_* in cs_amp_write_cal_coeffs() order, each read back
	local p=$1 a=$2 r t pre="$1 DSP1 Protection cd"
	eval "r=\$r_$a t=\$t_$a"
	setword "$pre CAL_AMBIENT" "$t" && setword "$pre CAL_R" "$r" &&
		setword "$pre CAL_STATUS" 1 && setword "$pre CAL_CHECKSUM" $((r + 1)) || {
		loge "$p: CAL_* not written (see the line above; not exposed, refused, or only while the core runs: AUDIO.md section 4)"
		return 1
	}
	logi "$p: CAL_AMBIENT $t, CAL_R $r, CAL_STATUS 1, CAL_CHECKSUM $((r + 1)) written and read back"
}

case "$1" in
check)
	if check_fw; then
		logi "protection firmware complete for both amps"
	else
		loge "ERROR: speaker protection firmware incomplete: the DSP stays off, amps run under doha-audio-init's gain cap"
		state nofw
	fi
	[ "$(getprop vendor.doha.ro.persist)" = 1 ] ||
		loge "persist not read-only: calibration will not be applied"
	;;
apply)
	# doha-audio-init's route gate keeps waiting while this runs
	state running
	card=$(card_number) || { loge "no sound card, nothing applied"; state nocard; exit 1; }
	# A boot starts with both Preload Switches positively Off. Anything else
	# (On, one amp On, a failed or empty read) is an ADSP restart: the amps
	# may hold good firmware, so never write Preload 0 (it would unload it).
	ps_spk=$(pstate SPK) ps_rcv=$(pstate RCV)
	if [ "$ps_spk" != off ] || [ "$ps_rcv" != off ]; then
		RESTART=1
		logi "ADSP restart (Preload SPK $ps_spk, RCV $ps_rcv): firmware kept, no Preload 0"
	fi
	mixer=${DOHA_SPK_MIXER_STATE:-$(getprop vendor.doha.audio.mixer)}
	if [ "$mixer" != ok ]; then
		loge "gain cap not verified (mixer=$mixer), refusing; DSP stays off"
		state nocap; dsp_off; exit 1
	fi
	if ! check_fw; then
		loge "ERROR: firmware incomplete, DSP stays off"
		state nofw; dsp_off; exit 1
	fi
	if ! is_mounted; then
		loge "ERROR: persist is not mounted at $MNT (init's mount failed: see logcat -s init), so no calibration can be read; DSP stays off"
		state nomount; dsp_off; exit 1
	fi
	read_cal spk && read_cal rcv || { dsp_off; exit 1; }
	if preload SPK && preload RCV && wait_cal SPK && wait_cal RCV &&
		write_cal SPK spk && write_cal RCV rcv; then
		dsp_route
		case $? in
		0)
			logi "calibration written and verified for both amps; SPK PCM Source DSP (protection in the playback path), RCV ASP"
			state ready ;;
		2)
			state stale; exit 1 ;;
		*)
			loge "ERROR: SPK protection DSP not put in the playback path; DSP off, speaker route stays off"
			state routefail; dsp_off; exit 1 ;;
		esac
	else
		[ "$RESTART" = 1 ] && loge "restart: CAL_* not usable with the firmware kept (kernel draft 0250 missing?); calfail, Preload left On"
		state calfail; dsp_off; exit 1
	fi
	;;
postcheck)
	# After init's umount (doha_spk_prot.rc runs this after each try): still
	# mounted means busy. Wait a moment so the caller's next umount can
	# succeed; "last" is the final try and logs the failure.
	is_mounted || exit 0
	if [ "$2" = last ]; then
		loge "ERROR: persist still mounted at $MNT after retries (umount busy)"
	else
		logi "persist still mounted at $MNT, retrying umount"
		sleep 1
	fi
	exit 1
	;;
*)
	echo "usage: $0 check|apply|postcheck [last]" >&2; exit 2
	;;
esac
