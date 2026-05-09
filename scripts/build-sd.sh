#!/bin/sh
# Build sd.img: an MS-DOS-partitioned image with a FAT32 boot
# partition (zImage / dtb / uInitrd) followed by an ext2 partition
# pre-populated from rootfs.ext2.
#

set -eu

SDIMG=${1:-sd.img}
TOTAL_MB=256
BOOT_MB=64

KERNEL=linux/arch/arm/boot/zImage
DTB=linux/arch/arm/boot/dts/arm/vexpress-v2p-ca9.dtb
UINITRD=uInitrd
ROOTFS=rootfs.ext2

for f in "$KERNEL" "$DTB" "$UINITRD" "$ROOTFS"; do
    [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done

echo "==> creating empty $SDIMG (${TOTAL_MB} MiB)"
dd if=/dev/zero of="$SDIMG" bs=1M count="$TOTAL_MB" status=none

echo "==> partitioning"
parted -s "$SDIMG" \
    mklabel msdos \
    mkpart primary fat32 1MiB ${BOOT_MB}MiB \
    mkpart primary ext2  ${BOOT_MB}MiB 100%

echo "==> attaching loop device"
LO=$(sudo losetup --find --show --partscan "$SDIMG")
cleanup() { sudo losetup -d "$LO" 2>/dev/null || true; }
trap cleanup EXIT

echo "==> formatting partitions ($LO)"
sudo mkfs.vfat -F32 -n BOOT "${LO}p1" >/dev/null
# p2 will be overwritten by dd of rootfs.ext2 — no need to mkfs it.

echo "==> populating FAT boot partition"
mnt=$(mktemp -d)
sudo mount "${LO}p1" "$mnt"
sudo cp "$KERNEL"   "$mnt"/zImage
sudo cp "$DTB"      "$mnt"/vexpress-v2p-ca9.dtb
sudo cp "$UINITRD"  "$mnt"/uInitrd
[ -f boot.scr ] && sudo cp boot.scr "$mnt"/
sync
sudo umount "$mnt"; rmdir "$mnt"

echo "==> writing rootfs.ext2 onto p2"
sudo dd if="$ROOTFS" of="${LO}p2" bs=4M conv=notrunc,fsync status=none

echo "==> done: $SDIMG"
ls -lh "$SDIMG"
