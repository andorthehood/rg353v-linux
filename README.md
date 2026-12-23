# RG353V Linux

A barebones Debian 13 ARM64 system for the Anbernic RG353V. It boots directly to a Linux login prompt from a microSD card using a patched mainline Linux 6.12 LTS kernel and includes Debian's standard package management.

## Hardware support

The stock-compatible image has been tested on an RG353V with the V2 LCD (`38 21`), using Linux 6.12.123. Its boot chain comes from the publicly available February 2025 ArkOS donor, preserving the original Android installation on the internal eMMC.

- The Debian login prompt, USB keyboard and V2 LCD work on the tested device. Short-press shutdown and subsequent power-on work on battery power.
- Boot logs confirm the framebuffer console, Panfrost GPU initialization and RTL8821CS Bluetooth firmware loading.
- The Wi-Fi adapter (`wlan0`) connects to a local network, and SSH login works from another computer.
- Built-in speaker playback works through the RK817 codec.
- Battery capacity, voltage, current and discharging state are readable through the RK817 power-supply driver. Charging, headphone and HDMI audio, V1 LCD, Bluetooth pairing and suspend support require further hardware testing.

## Set up a blank SD card

This procedure assumes a completely empty microSD card of 16 GB or more and the original Android installation on the RG353V's internal eMMC. The image can be built on an ARM64 Mac with Docker Desktop or on ARM64 Linux with Docker. The flashing instructions below use macOS.

The stock Android bootloader may be incompatible with a standalone mainline U-Boot SD image. We reuse the donor's compatible bootloader region and board backlight metadata with a fresh Debian SD image and mainline kernel. [ROCKNIX RG353V installation notes](https://rocknix.org/devices/anbernic/rg353pmvvs/#installation)

### Download the donor

Download `ArkOS_RG353V_v2.0_02092025.img.xz` for the **RG353V/RG353VS** from the [official ArkOS download page](https://github.com/christianhaitian/arkos/wiki#download-links). The maintainer publishes MD5 `f8edec54d7e24cbd15878156d8a82bd0`. Verify the expected SHA-256 below.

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
| `mainline-v2` (default) | Patched Linux 6.12.123 | Login prompt and V2 LCD verified |
| `mainline-v1` | Patched Linux 6.12.123 | V1 LCD requires hardware testing |

Build with the validated V2 profile by default.

```sh
./scripts/build-image.sh "$donor"
```

For a V1 RG353V, select the V1 profile.

```sh
BOOT_PROFILE=mainline-v1 ./scripts/build-image.sh "$donor"
```

The result is `build/rg353v-linux.img` and its SHA-256 checksum. It contains the vendor loader region, the two required loader/resource GPT partitions, a FAT boot partition with Linux 6.12, an initramfs and both panel device trees, and a new ext4 Debian root partition. The Debian filesystem is assembled with `debootstrap` and boots to `multi-user.target`.

The builder checks the donor board and boot layout, verifies the new partition table and both filesystems, and compares the embedded boot and root data with the generated artifacts. Downloaded sources and intermediate build files are cached in Docker volume `anbernic-rg353v-linux-build`. Debian package versions depend on the repositories at build time.

### Flash the empty card

On macOS, identify the blank SD card with `diskutil list` and substitute its actual whole-disk identifier for `/dev/disk4`. Run in Terminal.

```sh
disk=/dev/disk4
diskutil info "$disk"
sudo ./scripts/flash-image-macos.sh build/rg353v-linux.img "$disk"
```

The flasher checks that the target is a writable, removable Secure Digital card, verifies the image checksum, replaces its partition layout, reads back the written bytes and ejects the card. It writes the partition table last so macOS cannot mount and modify the FAT boot volume before its data is verified. The image is compact, leaving remaining card capacity unallocated for expansion later.

## Boot and test

1. Insert the card in the handheld's TF1 (system) slot.
2. Connect a wired USB keyboard to the data/OTG USB-C port.
3. Power on the RG353V. The Debian login prompt should appear.
4. Log in with username `anbernic` and default password `anbernic`.
5. Run `uname -a`, `cat /etc/os-release` and `lsblk` to confirm the system.
6. Briefly press the power button or run `sudo poweroff`. Wait until both the screen and green power LED turn off before removing the card.

## Connect to Wi-Fi

The image includes NetworkManager, `wpa_supplicant`, `iw` and `rfkill`. Use the text-based menu to select your network and enter its password.

```sh
sudo nmtui
```

Select **Activate a connection**, choose your Wi-Fi network and enter its password. Alternatively, list nearby networks and connect from the command line.

```sh
nmcli device wifi list
sudo nmcli --ask device wifi connect "YOUR_SSID"
ip -br addr show wlan0
```

Replace `YOUR_SSID` with your network name. NetworkManager saves the connection so the handheld can reconnect automatically. [NetworkManager command examples](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nmcli-examples.html)

The system clock synchronizes automatically once networking is available. Run `timedatectl status` to check synchronization before installing packages.

## Connect over SSH

OpenSSH Server is installed and starts automatically. Host keys are generated separately on each installed system.

After connecting to Wi-Fi, display the handheld's IP address.

```sh
hostname -I
```

From another computer on the same network, connect using the address shown.

```sh
ssh anbernic@192.168.1.100
```

The default password is `anbernic`. These credentials are public, so change the password with `passwd` after testing the connection.

## Pair a Bluetooth keyboard

BlueZ is installed and the Bluetooth service starts automatically. Connect a USB keyboard for the initial pairing, put the Bluetooth keyboard into pairing mode and open the Bluetooth console.

```sh
sudo rfkill unblock bluetooth
sudo bluetoothctl
```

Enter the following commands at the Bluetooth console.

```text
power on
agent KeyboardDisplay
default-agent
scan on
```

When your keyboard appears, replace `XX:XX:XX:XX:XX:XX` with its Bluetooth address.

```text
pair XX:XX:XX:XX:XX:XX
trust XX:XX:XX:XX:XX:XX
connect XX:XX:XX:XX:XX:XX
scan off
quit
```

If the pairing prompt displays a passkey, type it on the Bluetooth keyboard and press Enter. Verify that you can type on the Bluetooth keyboard before unplugging the USB keyboard. [Bluetoothctl manual](https://manpages.debian.org/trixie/bluez/bluetoothctl.1.en.html)

## Audio

The image includes ALSA utilities and the RK817 sound-card drivers. The onboard codec is the default audio device, with the speaker selected and playback volume initialized to 75%.

```sh
aplay -l
speaker-test -c 2 -t sine -l 1
```

Use the mixer to adjust playback volume or select the headphone output.

```sh
amixer -c rk817int sset Master playback 75%
amixer -c rk817int sset "Playback Mux" HP
```

Select `SPK` in `Playback Mux` to return to the speaker. Run `sudo alsactl store rk817int` to save the mixer settings.

## Battery status

The RK817 power-supply driver exposes battery and charger information through sysfs.

```sh
cat /sys/class/power_supply/rk817-battery/capacity
cat /sys/class/power_supply/rk817-battery/status
cat /sys/class/power_supply/rk817-charger/online
```

Capacity is reported as a percentage. The charger reports `1` when connected and `0` when disconnected. Battery voltage and current are available as `voltage_avg` in microvolts and `current_avg` in microamps. Negative current indicates discharge. [Linux power-supply documentation](https://docs.kernel.org/power/power_supply_class.html)

## Switch display profiles

Both profiles use the same mainline kernel, initramfs and Debian root partition. The FAT `BOOT` partition contains `extlinux/extlinux-mainline-v1.conf` and `extlinux/extlinux-mainline-v2.conf`. To select the validated V2 profile on macOS, copy its configuration over the active one.

```sh
cp /Volumes/BOOT/extlinux/extlinux-mainline-v2.conf /Volumes/BOOT/extlinux/extlinux.conf
diskutil eject /dev/disk4
```

Use the actual SD device identifier for ejection. The same procedure with `extlinux-mainline-v1.conf` selects the V1 panel profile.

Panel ID `38 21` identifies V2 (ST7703), and `30 52` identifies V1 (NV3051D). [Upstream U-Boot panel identification](https://lists.u-boot-project.org/pipermail/u-boot/2024-January/543740.html)

## Implementation notes

- The RK3566 BootROM checks eMMC before SD. The donor bootloader region and GPT loader partitions let the internal vendor bootloader load Linux from the SD card. [RK3566 boot order](https://pine64.org/documentation/Quartz64/Development/#boot-order)
- The stock-compatible image identifies its root partition by GPT `PARTUUID`, independently of MMC device numbering. Device-tree `/chosen/bootargs` should remain free of conflicting root arguments because vendor U-Boot merges them into the extlinux command line. [Vendor U-Boot implementation](https://github.com/christianhaitian/rk356x-uboot/blob/main/common/fdt_support.c#L306-L369)
- The V2 profile uses the `anbernic,rg353v-panel-v2` panel and configures its `vcc-supply` and `iovcc-supply` from the LCD regulator. [Upstream RG353PS device tree](https://github.com/torvalds/linux/blob/v6.12/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353ps.dts)
- Ao Zhong's ST7703 patch corrects the V2 panel's initialization sequence for Linux 6.12.123. [ROCKNIX patch](https://github.com/ROCKNIX/distribution/blob/next/projects/ROCKNIX/devices/RK3566/patches/linux/0003-drm-panel-st7703-Fix-Panel-Initialization-for-Anbern.patch)
- The V2 profile uses the donor PWM brightness table and default brightness. The `systemd.restore_state=0` kernel argument prevents systemd from restoring a saved brightness value.
- Chris Morgan's RGxx3 device-tree patch sets `system-power-controller` on the RK817 PMIC to enable hardware power-off in both display profiles. [Original patch](https://gist.github.com/macromorgan/32277185643ae90d892c73e26d473bd9#file-0010-arm64-dts-rockchip-set-rgxx3-pmic-as-system-power-co-patch)

## Standalone mainline image (experimental)

Running `build-image.sh` without a donor image builds standalone mainline U-Boot 2025.10, a FAT boot partition and the Debian ext4 root partition. Upstream U-Boot detects the RG353V display revision, and the Linux kernel build includes both panel drivers. [U-Boot RGxx3 documentation](https://docs.u-boot.org/en/latest/board/anbernic/rgxx3.html) · [Upstream Linux RG353V device tree](https://github.com/torvalds/linux/blob/master/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353v.dts)

```sh
./scripts/build-image.sh
```

To flash it on a Mac, use a spare card and identify its whole-disk device. For example, if it is `/dev/disk4`, run the following command. This replaces the entire card.

```sh
sudo ./scripts/flash-image-macos.sh build/rg353v-linux-standalone.img /dev/disk4
```
