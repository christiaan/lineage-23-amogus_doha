#!/bin/bash
# Usage: sepolicy-hostcheck.sh <doha_android checkout> <out dir>
# Needs checkpolicy on PATH (build recipe: docs/mainline/SEPOLICY.md), m4. SEPOLICY=path to system/sepolicy.
set -u
REPO=$1; OUT=$2; SP=${SEPOLICY:-$HOME/android/doha-24.0/system/sepolicy}
DEV=$REPO/mainline/android/device/motorola/amogus_doha_mainline/sepolicy
mkdir -p "$OUT"
# Soong se_build_files order (build/soong/policy.go policyConfOrder), globs per dir.
ORDER="flagging_macros security_classes initial_sids access_vectors global_macros neverallow_macros mls_macros mls_decl mls policy_capabilities te_macros ioctl_defines ioctl_macros nlmsg_defines nlmsg_macros attributes *.te roles_decl roles users initial_sid_contexts fs_use genfs_contexts port_contexts"
# dir list in the order of plat_public, plat_private, system_ext private, plat_vendor, vendor
DIRS="$SP/public $SP/private $DEV/system_ext/private $SP/vendor $DEV/vendor"
: > "$OUT/files.txt"
for pat in $ORDER; do
  if [ "$pat" = "*.te" ]; then continue; fi
  if [ "$pat" = attributes ]; then
    for d in $DIRS; do [ -f $d/attributes ] && echo $d/attributes; done >> "$OUT/files.txt"
    for d in $DIRS; do ls $d/*.te 2>/dev/null; done >> "$OUT/files.txt"
    continue
  fi
  [ "$pat" = flagging_macros ] && { echo $SP/flagging/flagging_macros >> "$OUT/files.txt"; continue; }
  for d in $DIRS; do [ -f $d/$pat ] && echo $d/$pat; done >> "$OUT/files.txt"
done
# the policy_capabilities of the device dir is concatenated too (as Soong does)
FLAGS=""
for f in RELEASE_SEPOLICY_RESTRICT_KERNEL_KEYRING_SEARCH RELEASE_AISEAL_FRAMEWORK RELEASE_AVF_ENABLE_DEVICE_ASSIGNMENT RELEASE_AVF_ENABLE_EARLY_VM RELEASE_AVF_ENABLE_LLPVM_CHANGES RELEASE_AVF_ENABLE_MICROFUCHSIA RELEASE_AVF_ENABLE_NETWORK RELEASE_AVF_SUPPORT_CUSTOM_VM_WITH_PARAVIRTUALIZED_DEVICES RELEASE_HARDWARE_BLUETOOTH_RANGING_SERVICE RELEASE_RANGING_STACK RELEASE_READ_FROM_NEW_STORAGE RELEASE_SUPERVISION_SERVICE RELEASE_TELEPHONY_MODULE RELEASE_UNLOCKED_STORAGE_API; do case $f in RELEASE_TELEPHONY_MODULE|RELEASE_SEPOLICY_RESTRICT_KERNEL_KEYRING_SEARCH) v=false;; *) v=true;; esac; FLAGS="$FLAGS -D target_flag_$f=$v"; done
echo > "$OUT/newline"
args=(); while read f; do args+=("$f" "$OUT/newline"); done < "$OUT/files.txt"
m4 --fatal-warnings -D mls_num_sens=1 -D mls_num_cats=1024 -D target_arch=arm64 \
  -D target_with_asan=false -D target_with_dexpreopt=true -D target_with_native_coverage=false \
  -D target_build_variant=${VARIANT:-userdebug} -D target_full_treble=true -D target_compatible_property=true \
  -D target_treble_sysprop_neverallow=true -D target_enforce_sysprop_owner=true \
  -D target_exclude_build_test=false -D target_requires_insecure_execmem_for_swiftshader=false \
  -D target_enforce_debugfs_restriction=false -D target_recovery=false \
  -D target_restricts_ashmem_usage=false -D target_board_api_level=202604 $FLAGS -s \
  "${args[@]}" > "$OUT/policy.conf" 2> "$OUT/m4.err"; echo "m4 exit $?"; head -5 "$OUT/m4.err"
checkpolicy -M -c 30 -o "$OUT/policy.bin" "$OUT/policy.conf" > "$OUT/checkpolicy.log" 2>&1; echo "checkpolicy exit $?"
tail -15 "$OUT/checkpolicy.log"
