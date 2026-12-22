# RG353V Linux

A minimal Debian ARM64 system for the Anbernic RG353V. The goal is to build it incrementally, starting with a console and adding networking, Bluetooth input and a lightweight Wayland desktop.

## Current status

Stage 1 has reached the Debian 13 login prompt on real RG353V hardware. The successful boot uses the stock-compatible SD bootloader and Linux 4.19.172 kernel, while preserving the original Android installation on the internal eMMC.

U-Boot 2025.10 and Linux 6.12.123 LTS also build successfully. The standalone mainline SD image and boot through the existing vendor loader still require hardware testing. Interactive keyboard login, Wi-Fi, SSH, Bluetooth and Wayland are future milestones.

## Build Debian and the mainline kernel

An ARM64 Mac with Docker Desktop, or an ARM64 Linux machine with Docker, can build the native ARM64 target. From the project directory, run the following command.

```sh
./scripts/build-stage1.sh
```

The build produces the experimental `build/rg353v-stage1.img` and its SHA-256 checksum. Downloaded sources and intermediate build files are cached in the Docker volume `anbernic-rg353v-stage1-build`. The Debian filesystem is assembled with `debootstrap` and boots to `multi-user.target`. The Debian package versions depend on the repositories at build time.

## Reproduce the verified boot with Android on the eMMC

The RG353V with the stock Android bootloader may be unable to boot a mainline U-Boot image from SD. The verified approach reuses the SD boot chain of a compatible ArkOS card and replaces its Linux root filesystem with the Debian build. This path was tested using an RG353V ArkOS kernel from November 2023 (`4.19.172`). [ArkOS RG353V documentation](https://github.com/christianhaitian/arkos/wiki/Frequently-Asked-Questions---RG353V) · [ROCKNIX RG353V installation notes](https://rocknix.org/devices/anbernic/rg353pmvvs/#installation)

The following macOS example assumes that Docker has built the project as described above, and that a compatible RG353V ArkOS SD card is inserted. Use a spare copy of the card. The installer replaces the SD card's Linux root partition and updates its boot configuration.

Identify the whole-disk device with `diskutil list` and substitute its actual identifier for `/dev/disk4`.

```sh
disk=/dev/disk4
diskutil info "$disk"
diskutil info "${disk}s4"

mkdir -p build/arkos-boot-reference
cp /Volumes/BOOT/rk3566-OC.dtb build/arkos-boot-reference/
cp /Volumes/BOOT/extlinux/extlinux.conf build/arkos-boot-reference/

root_uuid=$(sed -nE 's/.*root=UUID=([^ ]+).*/\1/p' build/arkos-boot-reference/extlinux.conf | head -n1)
if [ -z "$root_uuid" ]; then
  root_uuid=$(uuidgen | tr '[:upper:]' '[:lower:]')
fi
root_partuuid=$(diskutil info -plist "${disk}s4" | plutil -extract DiskUUID raw -o - -)

docker run --rm --platform linux/arm64 \
  --mount "type=bind,source=$PWD/scripts,target=/work/scripts,readonly" \
  --mount "type=bind,source=$PWD/build,target=/output" \
  --mount type=volume,source=anbernic-rg353v-stage1-build,target=/work/build \
  -e "ROOT_UUID=$root_uuid" \
  -e "ROOT_PARTUUID=$root_partuuid" \
  anbernic-rg353v-builder:stage1 /work/scripts/assemble-legacy-rootfs.sh

sudo ./scripts/install-legacy-stage1-macos.sh build "$disk"
```

The installer checks the removable SD device and its partition layout, verifies the image checksum, writes the Debian filesystem, verifies the written bytes, updates the FAT boot volume and ejects the card. Run it in macOS Terminal with a reader that reports the Secure Digital protocol.

The boot volume retains the compatible vendor kernel and bootloader. The generated `build/legacy-boot/extlinux-mainline.conf` provides an experimental mainline kernel entry for later testing.

## Boot and test

1. Insert the card in the handheld's TF1 (system) slot.
2. Connect a wired USB keyboard to the data/OTG USB-C port.
3. Power on the RG353V. Linux should display boot messages followed by a login prompt.
4. Log in with username `anbernic` and temporary password `anbernic`. Choose a new password when prompted.
5. Run `uname -a`, `cat /etc/os-release` and `lsblk` to confirm the system.
6. Shut down using `sudo poweroff` before removing the card.

## Hardware findings from the first boot

- The root identifier for a direct boot without an initramfs is the SD root partition's GPT `PARTUUID`. Its value is different from the ext4 filesystem UUID.
- The vendor RG353V DTB contains `/chosen/bootargs` with a stale SDK root device, `root=PARTUUID=614e0000-0000`. Rockchip's U-Boot merges that property into the extlinux command line and can overwrite the configured root device. Removing `bootargs` and `bootargs_ext` from a copied DTB fixed the indefinite `Waiting for root device` failure. [Vendor U-Boot's `fdt_chosen()` implementation](https://github.com/christianhaitian/rk356x-uboot/blob/main/common/fdt_support.c#L306-L369)
- The original ArkOS initramfs hardcodes `/dev/mmcblk1p4` in its root-mount script. The legacy kernel has the SD controller, MMC block driver, ext4 and framebuffer console built in. It successfully booted Debian directly with `root=PARTUUID=... rootfstype=ext4 rootwait rw`.
- The donor DTB provides CPU operating points up to 1.992 GHz. The tested configuration limits it to 1.416 GHz as a precaution. Disabling CPU frequency scaling entirely with `cpufreq.off=1` caused continuous `cpuN policy NULL` warnings, so the verified boot uses the regular CPU frequency driver.
- `logo.nologo` and a higher kernel log level made the console visible during diagnosis. A quiet boot hid the root-device wait behind the old ArkOS splash screen.
- The generated ext4 filesystem disables the newer `orphan_file` feature for compatibility with the legacy kernel.

## Standalone mainline image (experimental)

The image from `build-stage1.sh` contains U-Boot, a FAT boot partition and the Debian ext4 root partition. Upstream U-Boot detects the RG353V display revision, and the Linux kernel build includes both panel drivers. [U-Boot RGxx3 documentation](https://docs.u-boot.org/en/latest/board/anbernic/rgxx3.html) · [Upstream Linux RG353V device tree](https://github.com/torvalds/linux/blob/master/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353v.dts)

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
