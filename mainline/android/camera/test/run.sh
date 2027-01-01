#!/bin/bash
# Build and run hal-test.cpp on the PC, with the address and undefined
# behaviour sanitizers, against the camera tree that `build.sh sync` made.
# Usage: run.sh [camera source]     TREE=<Android tree>
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TREE=${TREE:-$HOME/android/doha-24.0-mainline}
SRC=$(realpath "${1:-$TREE/device/motorola/amogus_doha_mainline-camera}")
JPEG=$TREE/external/libjpeg-turbo EXIF=$TREE/external/libexif
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

SAN=(-g -O1 -ffunction-sections -fsanitize=address,undefined -fno-sanitize-recover=undefined)
INC=(-I"$SRC"/{include,include/linux/local,include/linux/upstream,meson_generated/include,src/android}
	-I"$SRC"/include/android/{hardware/libhardware,system/core}/include
	-I"$SRC"/include/android/metadata -I"$JPEG" -I"$EXIF" -I"$TREE/external/libyuv/include")

# the only thing libexif uses of Android's log
mkdir "$OUT/log"
echo 'static inline int android_errorWriteLog(int tag, const char *s) { return 0; }' > "$OUT/log/log.h"

for f in "$JPEG"/{jcapimin,jcapistd,jccoefct,jccolor,jcdctmgr,jchuff,jcicc,jcinit,jcmainct,jcmarker,jcmaster,jcomapi,jcparam,jcphuff,jcprepct,jcsample,jctrans,jdatadst,jerror,jfdctflt,jfdctfst,jfdctint,jidctflt,jidctfst,jidctint,jidctred,jmemmgr,jmemnobs,jquant1,jquant2,jutils,jcarith,jaricom,jpeg_nbits_table,jsimd_none}.c \
	"$EXIF"/libexif/*.c; do
	o=$OUT/c-$(basename "$(dirname "$f")")-$(basename "$f" .c).o
	echo "gcc ${SAN[*]} -w -I$OUT -I$JPEG -I$EXIF -DSIZEOF_SIZE_T=8 -DGETTEXT_PACKAGE='\"x\"' -c $f -o $o"
done | xargs -P"$(nproc)" -I{} sh -c '{}'

for f in "$SRC"/src/libcamera/base/{backtrace,file,flags,log,memfd,mutex,shared_fd,thread,unique_fd,utils,class,object,message,event_dispatcher,event_dispatcher_poll,event_notifier,timer,bound_method,signal,semaphore}.cpp \
	"$SRC"/src/libcamera/{color_space,fence,formats,framebuffer,geometry,mapped_framebuffer,stream,value_node,pixel_format,v4l2_pixelformat}.cpp \
	"$SRC"/src/android/jpeg/{encoder_libjpeg,exif}.cpp \
	"$SRC"/src/android/mm/generic_camera_buffer.cpp "$HERE/hal-test.cpp"; do
	# The HAL's static tables use libcamera's, a library of its own on the
	# phone: link, and so initialise, that first
	case $f in "$SRC"/src/libcamera/*) n=a ;; *) n=b ;; esac
	echo "g++ -std=c++20 ${SAN[*]} -w -include $SRC/meson_generated/config.h -DLIBCAMERA_BASE_PRIVATE ${INC[*]} -c $f -o $OUT/$n-$(basename "$f" .cpp).o"
done | xargs -P"$(nproc)" -I{} sh -c '{}'

g++ "${SAN[@]}" -Wl,--gc-sections "$OUT"/*.o -o "$OUT/hal-test" -lpthread
LIBCAMERA_LOG_LEVELS='*:FATAL' "$OUT/hal-test"
