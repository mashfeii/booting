#!/bin/sh
# Boot the full chain: qemu loads u-boot, u-boot loads zImage/dtb/
# uInitrd from the SD's FAT partition, kernel mounts the cpio
# initramfs, /init pivots into rootfs.ext2 on the SD's ext2 partition.
#

set -eu

SDIMG=${1:-sd.img}
UBOOT=${2:-u-boot/u-boot}

[ -f "$SDIMG" ] || { echo "missing: $SDIMG (run scripts/build-sd.sh first)" >&2; exit 1; }
[ -f "$UBOOT" ] || { echo "missing: $UBOOT" >&2; exit 1; }

exec qemu-system-arm \
    -M vexpress-a9 \
    -m 512M \
    -nographic \
    -net none \
    -kernel "$UBOOT" \
    -drive  "if=sd,file=$SDIMG,format=raw,id=sd0"
