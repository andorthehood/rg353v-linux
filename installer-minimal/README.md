# RG353V Installer Minimal

This project builds a bootable microSD card that installs the same barebones Debian system as [portable-minimal](../portable-minimal/README.md) into the RG353V's internal eMMC. The installed system uses the ArkOS-compatible boot chain, patched Linux 6.12 kernel and the same console, Wi-Fi, SSH, Bluetooth, audio and battery support.

**Installation replaces Android and all existing data on the internal eMMC.** It creates a fresh Debian system with the default login credentials and uses the available internal storage. No settings from the running installer SD card are transferred.

The RG353VS has no internal eMMC and is unsupported by this installer.

## Hardware verification

The installer has been tested on an RG353V with the V2 LCD and 32 GB internal eMMC, using Linux 6.12.123. Installation completed using the START-button confirmation and the handheld booted directly into Debian after removing the installer SD card. SSH verification confirmed the ext4 root filesystem on `/dev/mmcblk0p4`, expanded to approximately 29 GiB, and the Wi-Fi, SSH and Bluetooth services running. A short power-button shutdown and subsequent internal boot also succeeded, including automatic Wi-Fi reconnection. The V1 LCD profile requires hardware testing.

## Build the installer SD image

Use the same ARM64 Docker build environment and the same official RG353V ArkOS donor image described in the [portable-minimal guide](../portable-minimal/README.md#download-the-donor).

From the repository root, run:

```sh
cd installer-minimal
donor="$HOME/Downloads/ArkOS_RG353V_v2.0_02092025.img.xz"
./scripts/build-image.sh "$donor"
```

The output is `build/rg353v-installer-minimal.img` and its SHA-256 checksum. The V2 LCD profile is selected by default. For V1 hardware, run `BOOT_PROFILE=mainline-v1 ./scripts/build-image.sh "$donor"`.

Flash the installer image to a microSD card (16 GB or larger). On macOS, use `diskutil list` to identify the actual whole SD disk, then run:

```sh
sudo ../portable-minimal/scripts/flash-image-macos.sh build/rg353v-installer-minimal.img /dev/disk4
```

Substitute the real SD device identifier for `/dev/disk4`. The flasher replaces the selected SD card and verifies its contents before ejecting it.

## Install Debian to internal storage

1. Insert the installer SD card in TF1.
2. Connect the charger to the DC port or make sure the handheld has at least 60% battery charge. If using the charger, keep it connected throughout the installation.
3. Power on the RG353V. The installer opens directly on the display and checks the eMMC, its boot configuration and the installation payload. Payload verification can take several minutes.
4. When the confirmation screen appears, press the handheld's **START** button to erase Android and install Debian. Installation starts only after this confirmation. Wait until installation and verification finish.
5. Briefly press the power button, wait for the power LED to turn off, remove the installer SD card, and power on again.

If the preflight check reports a problem, correct it and press START to check again. No login or USB keyboard is required for the installer.

The internal system uses the same default user and password as the portable system. Follow the [Wi-Fi, SSH, Bluetooth and audio instructions](../portable-minimal/README.md#connect-to-wi-fi) to set it up.

## Boot and recovery

The installer uses the same vendor bootloader layout as the portable image. ArkOS documents an eMMC installation process that writes its RG353V SD image to the internal eMMC user area. [ArkOS internal-storage installation guide](https://github.com/christianhaitian/arkos/wiki/Frequently-Asked-Questions---RG353V#q-can-i-load-arkos-onto-the-internal-emmc-storage)

Keep a working portable SD card and the [Anbernic RG353V stock Android firmware](https://win.anbernic.com/download/233.html) available before replacing Android. A failure during bootloader installation can require a recovery procedure using a separate recovery SD card or Rockchip's USB loader. [GammaOS RK3566 recovery guide](https://github.com/TheGammaSqueeze/GammaOS-RK3566#help-my-device-is-no-longer-booting-or-i-want-to-go-back-to-stock-os)
