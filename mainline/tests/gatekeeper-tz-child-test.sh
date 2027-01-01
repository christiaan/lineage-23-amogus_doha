#!/bin/bash
# Host test of the Gatekeeper HAL's child process (doha_android#130):
# gatekeeper/tz_child.h and tz_forward.h with a fake AOSP device and a fake
# TrustZone half. Needs g++.
#   bash mainline/tests/gatekeeper-tz-child-test.sh
# QOD=<qcom-open-daemons checkout> also compares the struct's header with the
# one it has there.
set -e
d=$(cd "$(dirname "$0")" && pwd)
g=$d/../android/device/motorola/amogus_doha_mainline/gatekeeper
w=$(mktemp -d "${TMPDIR:-/tmp}/gk-child.XXXXXX")
trap 'rm -rf "$w"' EXIT
# The interface, as in qcom-open-daemons' daemons/gatekeeper-tz/include
cat > "$w/gatekeeper_tz.h" <<'H'
#pragma once
#include <stdint.h>
#define GATEKEEPER_TZ_MAX_SECRET 256
struct gatekeeper_tz_job {
    uint32_t uid;
    uint32_t secret_len;
    uint64_t challenge;
    uint8_t secret[GATEKEEPER_TZ_MAX_SECRET];
};
extern "C" __attribute__((noreturn)) void gatekeeper_tz_run(int jobs_fd, int token_fd);
H
inc=$w
[ -z "${QOD:-}" ] || inc=$QOD/daemons/gatekeeper-tz/include
g++ -std=c++17 -Wall -Wextra -Werror -I"$inc" -I"$g" "$d/gatekeeper-tz-child-test.cpp" -o "$w/t"
# setsid: the test ends its own process group at the end
setsid -w "$w/t"
