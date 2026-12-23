# RG353V Linux

A minimal Debian ARM64 system for the Anbernic RG353V. The goal is to build it incrementally, starting with a console and adding networking, Bluetooth input and a lightweight Wayland desktop.

## Current status

Stage 1 has reached the Debian 13 login prompt on real RG353V hardware with both Linux 4.19.172 and the patched mainline Linux 6.12.123 LTS kernel. Both use the publicly available February 2025 ArkOS donor's stock-compatible boot chain, while preserving the original Android installation on the internal eMMC. Mainline was verified on an RG353V with the V2 LCD (`38 21`).

The mainline boot journal also confirms framebuffer console, Panfrost GPU initialization and RTL8821CS Bluetooth firmware loading. Wi-Fi still reports SDIO timeout errors, and interactive keyboard login, network access, Bluetooth pairing, power management and Wayland require testing. Standalone U-Boot 2025.10 builds successfully and remains experimental.

## Set up a blank SD card

This procedure assumes a completely empty microSD card of 16 GB or more, an ARM64 Mac with Docker Desktop (or ARM64 Linux with Docker), and the original Android installation on the RG353V's internal eMMC.

The stock Android bootloader may be incompatible with a standalone mainline U-Boot SD image. To retain Android, we reuse the RG353V-compatible hardware boot files from a downloaded ArkOS image and construct a fresh Debian SD image. [ROCKNIX RG353V installation notes](https://rocknix.org/devices/anbernic/rg353pmvvs/#installation)

### Download the donor

Download `ArkOS_RG353V_v2.0_02092025.img.xz` for the **RG353V/RG353VS** from the [official ArkOS download page](https://github.com/christianhaitian/arkos/wiki#download-links). Verify the maintainer's published MD5 (`f8edec54d7e24cbd15878156d8a82bd0`). The SHA-256 below was calculated when preparing this project.

```sh
donor="$HOME/Downloads/ArkOS_RG353V_v2.0_02092025.img.xz"
shasum -a 256 "$donor"
# Expected: 14d5059ba4deb99a731f7972135f5621dd71d6b10facdaaeb6feffc431aa456f
```

Keep the donor file on the build machine. The builder reads it directly.

### Build the SD image

Run the following command from the cloned project directory, substituting the donor file's actual path. Compressed `.img.xz` and extracted `.img` files are supported. Select a boot profile with `BOOT_PROFILE` according to the display revision.

| Profile | Kernel | Validation |
| --- | --- | --- |
| `legacy` (default) | Vendor Linux 4.19.172 | Login prompt verified; vendor kernel detects the panel |
| `mainline-v2` | Patched Linux 6.12.123 | Login prompt and V2 LCD verified |
| `mainline-v1` | Linux 6.12.123 | V1 LCD requires hardware testing |

For a known V2 RG353V, build with the validated mainline profile.

```sh
BOOT_PROFILE=mainline-v2 ./scripts/build-stage1.sh "$donor"
```

For a device with an unknown panel revision, the default legacy profile provides a working console from which the panel can be identified.

```sh
./scripts/build-stage1.sh "$donor"
```

The result is `build/rg353v-stage1-stock-compatible.img` and its SHA-256 checksum. It contains the vendor loader region, the two required loader/resource GPT partitions, a fresh FAT boot partition with both kernels and their device trees, and a new ext4 Debian root partition. The original ArkOS Linux and games filesystems are omitted. The Debian filesystem is assembled with `debootstrap` and boots to `multi-user.target`.

The builder checks the donor board and kernel configuration, verifies the new partition table and both filesystems, and compares the embedded boot and root data with the generated artifacts. Downloaded sources and intermediate build files are cached in Docker volume `anbernic-rg353v-stage1-build`. Debian package versions depend on the repositories at build time.

### Flash the empty card

On macOS, identify the blank SD card with `diskutil list` and substitute its actual whole-disk identifier for `/dev/disk4`. Run in Terminal.

```sh
disk=/dev/disk4
diskutil info "$disk"
sudo ./scripts/flash-stage1-macos.sh build/rg353v-stage1-stock-compatible.img "$disk"
```

The flasher checks that the target is a writable, removable Secure Digital card, verifies the image checksum, replaces its partition layout, reads back the written bytes and ejects the card. It writes the partition table last so macOS cannot mount and modify the FAT boot volume before its data is verified. The image is compact, leaving remaining card capacity unallocated for expansion later.

## Boot and test

1. Insert the card in the handheld's TF1 (system) slot.
2. Connect a wired USB keyboard to the data/OTG USB-C port.
3. Power on the RG353V. Linux should display boot messages followed by a login prompt.
4. Log in with username `anbernic` and temporary password `anbernic`. Choose a new password when prompted.
5. Run `uname -a`, `cat /etc/os-release` and `lsblk` to confirm the system.
6. Shut down using `sudo poweroff` before removing the card.

## Switch kernels or display profiles

Both kernels use the same Debian root partition and compatible SD boot chain. The FAT `BOOT` partition contains `extlinux/extlinux-legacy.conf`, `extlinux/extlinux-mainline.conf` (V1) and `extlinux/extlinux-mainline-v2.conf` (V2). To switch an existing card to the validated mainline V2 profile on macOS, copy its configuration over the active one.

```sh
cp /Volumes/BOOT/extlinux/extlinux-mainline-v2.conf /Volumes/BOOT/extlinux/extlinux.conf
diskutil eject /dev/disk4
```

Use the actual SD device identifier for ejection. The same procedure with `extlinux-legacy.conf` restores the verified vendor-kernel profile.

On the vendor kernel, `sudo dmesg | grep 'panel id:'` identifies the display. `38 21` is V2 (ST7703), and `30 52` is V1 (NV3051D). [Upstream U-Boot panel identification](https://lists.u-boot-project.org/pipermail/u-boot/2024-January/543740.html)

## Hardware findings from the first boot

- The root identifier for a direct boot without an initramfs is the SD root partition's GPT `PARTUUID`. Its value is different from the ext4 filesystem UUID.
- The vendor RG353V DTB contains `/chosen/bootargs` with a stale SDK root device, `root=PARTUUID=614e0000-0000`. Rockchip's U-Boot merges that property into the extlinux command line and can overwrite the configured root device. Removing `bootargs` and `bootargs_ext` from a copied DTB fixed the indefinite `Waiting for root device` failure. [Vendor U-Boot's `fdt_chosen()` implementation](https://github.com/christianhaitian/rk356x-uboot/blob/main/common/fdt_support.c#L306-L369)
- The original ArkOS initramfs hardcodes `/dev/mmcblk1p4` in its root-mount script. The legacy kernel has the SD controller, MMC block driver, ext4 and framebuffer console built in. It successfully booted Debian directly with `root=PARTUUID=... rootfstype=ext4 rootwait rw`.
- The donor DTB provides CPU operating points up to 1.992 GHz. The tested configuration limits it to 1.416 GHz as a precaution. Disabling CPU frequency scaling entirely with `cpufreq.off=1` caused continuous `cpuN policy NULL` warnings, so the verified boot uses the regular CPU frequency driver.
- `logo.nologo` and a higher kernel log level made the console visible during diagnosis. A quiet boot hid the root-device wait behind the old ArkOS splash screen.
- The generated ext4 filesystem disables the newer `orphan_file` feature for compatibility with the legacy kernel.
- macOS automatically mounted the new FAT boot volume and added filesystem metadata during the first full-image verification. The loader region, Debian filesystem and individual boot files were subsequently verified independently before the successful hardware boot. The flasher now verifies the image body before publishing the partition table, keeping the FAT filesystem unmounted during that check.

## Mainline V2 display findings

- The mainline kernel booted to `multi-user.target` even when its LCD was distorted or black. Persistent systemd journals confirmed the kernel, framebuffer and `getty@tty1.service` were running.
- The upstream RG353V device tree defaults to the V1 LCD. The V2 variant selects `anbernic,rg353v-panel-v2`, replaces `vdd-supply` with `vcc-supply` and `iovcc-supply`, and keeps both supplied by the existing LCD regulator, following the [upstream RG353PS device tree](https://github.com/torvalds/linux/blob/v6.12/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353ps.dts).
- The ST7703 driver's V2 initialization sequence still uses two incorrect vendor register values in Linux 6.12.123. Ao Zhong's two-line fix changes `SETVCOM` to `7f 7f` and `SETPOWER_EXT` to `26 62`. Including this patch restored the V2 console on our hardware. [ROCKNIX patch](https://github.com/ROCKNIX/distribution/blob/next/projects/ROCKNIX/devices/RK3566/patches/linux/0003-drm-panel-st7703-Fix-Panel-Initialization-for-Anbern.patch)
- The mainline PWM backlight driver synthesizes a brightness table when the device tree omits it. Copying the original vendor table and default level into the V2 DTB improved the screen brightness. The quiet profile prevents the old saved brightness value from being restored and suppresses kernel and systemd boot messages on the console.

## Standalone mainline image (experimental)

Running `build-stage1.sh` without a donor image builds standalone mainline U-Boot, a FAT boot partition and the Debian ext4 root partition. Upstream U-Boot detects the RG353V display revision, and the Linux kernel build includes both panel drivers. [U-Boot RGxx3 documentation](https://docs.u-boot.org/en/latest/board/anbernic/rgxx3.html) · [Upstream Linux RG353V device tree](https://github.com/torvalds/linux/blob/master/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353v.dts)

```sh
./scripts/build-stage1.sh
```

To flash it on a Mac, use a spare card and identify its whole-disk device. For example, if it is `/dev/disk4`, run the following command. This replaces the entire card.

```sh
sudo ./scripts/flash-stage1-macos.sh build/rg353v-stage1.img /dev/disk4
```

The standalone image is still an experimental alternative to the verified stock-compatible boot.

## Roadmap

1. Boot to a local Debian login prompt. **Verified.**
2. Connect over Wi-Fi using SSH.
3. Pair a Bluetooth keyboard.
4. Improve power, audio, input and graphics support.
5. Run Labwc and general-purpose Linux applications with a minimal Wayland session.
