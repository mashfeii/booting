---
title: 'booting the Kernel on vexpress-a9'
subtitle: 'Source: [GitHub](https://github.com/mashfeii/booting)'
author: 'Timofei Mashenkov (t.mashenkov@innopolis.university)'
date: 2026-05-10
geometry: margin=2cm
fontsize: 11pt
linkcolor: '#0b5ea8'
---

```{=typst}
#show heading: it => {
  it
  v(0.8em, weak: true)
}
#show raw.where(block: true): set text(size: 9pt)
```

# Summary

A full **bootloader → initramfs → rootfs** chain on a `vexpress-a9` qemu target, running entirely in userspace under qemu-system-arm

qemu hands control to **u-boot 2022.01**, u-boot reads `zImage` / `vexpress-v2p-ca9.dtb` / `uInitrd` from the FAT partition of an
SD-card image and `bootz`'s the kernel; the **Linux 6.6 LTS** kernel unpacks the cpio initramfs and executes `/init`; the initramfs mounts
the second SD partition and `switch_root`s into the **BusyBox 1.36 static** rootfs, where `/sbin/init` reads `/etc/inittab` and spawns a login shell on `ttyAMA0`

Both `/init` and `/etc/init.d/rcS` print `=== [initramfs] … ===` / `=== [rootfs] … ===` markers so each stage is unambiguously visible in the serial console screenshots

# Environment

| Layer            | Software                                                    |
| ---------------- | ----------------------------------------------------------- |
| Host             | macOS / Apple Silicon                                       |
| VM               | OrbStack Ubuntu 24.04 (amd64 userspace, Rosetta-translated) |
| Cross toolchain  | `gcc-arm-linux-gnueabihf` (ARM 32-bit, ARMv7-A)             |
| Emulator         | qemu-system-arm, TCG (no KVM under nested virt)             |
| Bootloader       | u-boot v2022.01, `vexpress_ca9x4_defconfig`                 |
| Kernel           | Linux 6.6 LTS, `vexpress_defconfig`                         |
| Userspace        | BusyBox 1.36.1, statically linked                           |
| Storage delivery | SD-card image: FAT32 (boot) + ext2 (rootfs)                 |

The host architecture is incidental: every binary on the target side is ARM 32-bit, cross-compiled, and runs under qemu's TCG software
emulation. Rosetta translation of the build tools makes compilation ~2× slower than native, no other effect

```{=typst}
#pagebreak()
```

# Boot flow

```
qemu-system-arm -M vexpress-a9 -kernel u-boot/u-boot
                                -drive if=sd,file=sd.img,...
  │
  └── stage 1: u-boot                              (the bootloader)
        mmc rescan                                  enumerate the SD device
        fatload mmc 0:1 0x60003000 zImage           load kernel into DRAM
        fatload mmc 0:1 0x62000000 uInitrd          load ramdisk
        fatload mmc 0:1 0x63000000 vexpress-...dtb  load device tree
        bootz   0x60003000 0x62000000 0x63000000    jump to kernel
  │
  └── stage 2: Linux kernel                        (the OS)
        decompress zImage, parse DTB, init drivers
        unpack uInitrd into a tmpfs as /
        exec /init  (PID 1, from the initramfs)
  │
  └── stage 3: /init in initramfs                  (early userspace)
        mount -t proc/sysfs/devtmpfs
        mount /dev/mmcblk0p2 /mnt/root              the real rootfs
        exec switch_root /mnt/root /sbin/init       pivot
  │
  └── stage 4: /sbin/init in rootfs                (final userspace)
        read /etc/inittab
        run /etc/init.d/rcS  (sysinit)
        spawn shell on ttyAMA0
```

Stage 3 is the conceptual: an initramfs is a _staging area_ loaded into RAM that lets early userspace prepare the
real rootfs (load drivers, decrypt disks, mount network shares, etc.) before pivoting into it

Here it is minimal — just a `mount` of the SD's ext2 partition and a `switch_root` — but the mechanism is the
same one used by every distro's `dracut`/`mkinitcpio`-generated ramdisk on real hardware

```{=typst}
#pagebreak()
```

# Build pipeline

## u-boot

```sh
cd ~/lab3/u-boot
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
make vexpress_ca9x4_defconfig
make -j"$(nproc)"
file u-boot
```

Smoke test (qemu loads u-boot directly via `-kernel`):

```sh
qemu-system-arm -M vexpress-a9 -m 512M -nographic -kernel u-boot/u-boot
```

![u-boot 2022.01 banner: DRAM/Flash/MMC detected on vexpress-a9, autoboot countdown begins](images/uboot-banner.png)

## Linux kernel

```sh
cd ~/lab3/linux
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
make vexpress_defconfig
make -j"$(nproc)" zImage modules dtbs
ls arch/arm/boot/zImage arch/arm/boot/dts/arm/vexpress-v2p-ca9.dtb
```

`vexpress_defconfig` includes the AMBA primecell drivers and ext2/devtmpfs support

![kernel build output: `zImage` and `vexpress-v2p-ca9.dtb` in place](images/kernel-build.png)

## BusyBox

```sh
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
make defconfig
make -j"$(nproc)"
make install
file _install/bin/busybox
```

Static linking means the initramfs and rootfs need zero shared libraries — significantly smaller and immune to glibc/musl drift

The same `_install/` tree is copied verbatim into both the initramfs cpio and the ext2 rootfs

![`file _install/bin/busybox`: ELF 32-bit ARM, statically linked](images/busybox-static.png)

## Initramfs

`initramfs/init` is a 13-line shell script that mounts `/proc`, `/sys`, `/dev`, then `mount`s `/dev/mmcblk0p2` and `switch_root`s into it

```sh
( cd initramfs && find . | cpio -o -H newc | gzip ) > initramfs.cpio.gz
mkimage -A arm -O linux -T ramdisk -C gzip -n initramfs -d initramfs.cpio.gz uInitrd
```

`mkimage` from `u-boot-tools` prepends the 64-byte legacy header that `bootz` needs to recognise the ramdisk as the second `bootz` argument

## Rootfs and SD-card image

```sh
dd if=/dev/zero of=rootfs.ext2 bs=1M count=64 status=none
mkfs.ext2 -F -d rootfs rootfs.ext2

scripts/build-sd.sh sd.img
# parted: 1MiB-65MiB  FAT32  boot   (zImage, dtb, uInitrd)
#         65MiB-end   ext2   root   (= rootfs.ext2)
```

`build-sd.sh` handles the `parted` layout, `losetup --partscan`, `mkfs.vfat` of p1, copy of the boot artefacts into p1, and `dd` of `rootfs.ext2` directly onto p2

```{=typst}
#pagebreak()
```

# Boot demonstration

The full chain runs from a single qemu invocation, u-boot is driven manually for this report

```sh
scripts/run-qemu.sh sd.img u-boot/u-boot
```

## Stage 1 — u-boot loads the kernel from the SD card

`mmc rescan` enumerates the SD controller, `ls mmc 0:1` confirms the three boot files are present in the FAT partition, then three `fatload`s pull them into DRAM at non-overlapping addresses

`bootz` jumps to the kernel with the initrd and DTB pointers as arguments

![u-boot: `mmc list`, `fatload`, `bootz` sequence](images/uboot-fatload.png)

```{=typst}
#pagebreak()
```

## Stage 2 — kernel hand-off

`Starting kernel ...` is the last u-boot line, everything from there on is kernel printk

The kernel decompresses, parses the DTB, and initialises the AMBA pl011 UART

![Kernel starts: `Starting kernel ...` and first printk](images/kernel-handoff.png)

```{=typst}
#pagebreak()
```

## Stage 3 — initramfs `/init` runs

The kernel finds `/init` at the root of the unpacked cpio and execs it as PID 1

The `[initramfs]` markers are deliberate — they are proof that this script ran inside the cpio ramdisk, not from disk

![`=== [initramfs] /init starting ===` and friends](images/initramfs-init.png)

```{=typst}
#pagebreak()
```

## Stage 3 → 4 — switch_root pivots into the real rootfs

`switch_root` is the in-kernel pivot that swaps PID 1's root mount with `/mnt/root`, frees the initramfs tmpfs, and `exec`s `/sbin/init` from the _new_ root

After this point the cpio is gone and the ext2 partition is `/`

![`switch_root to rootfs` followed by the rootfs's first lines](images/switch-root.png)

```{=typst}
#pagebreak()
```

## Stage 4 — rootfs `init.d/rcS` and shell

Busybox `init` reads `/etc/inittab`, runs `/etc/init.d/rcS` once at sysinit time, then opens `ttyAMA0` for `/bin/sh`

The deployed `inittab` uses the `askfirst` action, so busybox prints `Please press Enter to activate this console.` and waits — the visible boundary between sysinit output and the interactive shell

After Enter, `uname -a`, `mount`, `cat /proc/cmdline`, and `cat /etc/inittab` from the shell confirm the expected kernel version (`Linux 6.6.0 … armv7l`), the ext2 mount on `/`, and the bootargs u-boot passed in

![`/etc/init.d/rcS` running, welcome banner, then busybox's `askfirst` prompt](images/rootfs-rcS.png)

![From the shell: `uname -a`, `mount`, `cat /proc/cmdline`, and `cat /etc/inittab`](images/shell-prompt.png)
