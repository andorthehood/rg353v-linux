# RG353V Internal Storage Installer

This project builds a bootable microSD card that installs the same barebones Debian system as [portable](../portable/README.md) into the RG353V's internal eMMC. The installed system uses the ArkOS-compatible boot chain, patched Linux 6.12 kernel and the same console, Wi-Fi, SSH, Bluetooth, audio and battery support.

**Installation replaces Android and all existing data on the internal eMMC.** It creates a fresh Debian system with the default login credentials and uses the available internal storage. No settings from the running installer SD card are transferred.

The RG353VS has no internal eMMC and is unsupported by this installer. Internal boot remains unverified on hardware.

## Build the installer SD image

Use the same ARM64 Docker build environment and the same official RG353V ArkOS donor image described in the [portable installation guide](../portable/README.md#download-the-donor).

From the repository root, run:

```sh
cd installer
donor="$HOME/Downloads/ArkOS_RG353V_v2.0_02092025.img.xz"
./scripts/build-image.sh "$donor"
```

The output is `build/rg353v-installer.img` and its SHA-256 checksum. The V2 LCD profile is selected by default. For V1 hardware, run `BOOT_PROFILE=mainline-v1 ./scripts/build-image.sh "$donor"`.

Flash the installer image to a microSD card (16 GB or larger). On macOS, use `diskutil list` to identify the actual whole SD disk, then run:

```sh
sudo ../portable/scripts/flash-image-macos.sh build/rg353v-installer.img /dev/disk4
```

Substitute the real SD device identifier for `/dev/disk4`. The flasher replaces the selected SD card and verifies its contents before ejecting it.

## Install Debian to internal storage

1. Insert the installer SD card in TF1 and connect a wired USB keyboard.
2. Make sure the handheld has at least 60% battery charge. Keep it powered throughout the installation.
3. Power on the RG353V and log in using `anbernic` / `anbernic`.
4. Run the preflight check, which identifies the eMMC, checks its boot configuration and validates the installation payload without writing to it. Payload verification can take several minutes.

   ```sh
   sudo rg353v-install --check
   ```

5. To start the installation, run:

   ```sh
   sudo rg353v-install
   ```

   Confirm the destructive operation by entering `ERASE ANDROID` when prompted. Wait until installation and verification finish.

6. Shut down using `sudo poweroff`, wait for the power LED to turn off, remove the installer SD card, and power on again.

The internal system uses the same default user and password as the portable system. Follow the [Wi-Fi, SSH, Bluetooth and audio instructions](../portable/README.md#connect-to-wi-fi) to set it up.

## Boot and recovery

The installer uses the same vendor bootloader layout as the portable image. ArkOS documents an eMMC installation process that writes its RG353V SD image to the internal eMMC user area. [ArkOS internal-storage installation guide](https://github.com/christianhaitian/arkos/wiki/Frequently-Asked-Questions---RG353V#q-can-i-load-arkos-onto-the-internal-emmc-storage)

Keep a working portable SD card and the [Anbernic RG353V stock Android firmware](https://win.anbernic.com/download/233.html) available before replacing Android. A failure during bootloader installation can require a recovery procedure using a separate recovery SD card or Rockchip's USB loader. [GammaOS RK3566 recovery guide](https://github.com/TheGammaSqueeze/GammaOS-RK3566#help-my-device-is-no-longer-booting-or-i-want-to-go-back-to-stock-os)
