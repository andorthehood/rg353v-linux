#!/usr/bin/env bash
set -Eeuo pipefail

build_dir=${BUILD_DIR:-/work/build}
mkdir -p "$build_dir"
build_dir=$(realpath "$build_dir")
rootfs="$build_dir/rootfs"
complete="$build_dir/rootfs.complete"

# Linux longterm release from https://www.kernel.org/.
kernel_version=6.12.123
expected_release="$kernel_version-rg353v"
kernel_sha256=392e4f76ff9c70efabf4dc6d35ed340934b8b8c58e1c02fe8e19c53d842d37d5
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
kernel_patches=(
    "$script_dir/patches/rg353v-st7703-fix.patch"
    "$script_dir/patches/rg353v-pmic-poweroff.patch"
)
kernel_patches_sha256=$(cat "${kernel_patches[@]}" | sha256sum | cut -d ' ' -f1)
packages=(
    systemd-sysv udev dbus sudo passwd kbd initramfs-tools kmod e2fsprogs
    iproute2 iputils-ping ca-certificates less usbutils evtest
    firmware-realtek firmware-brcm80211 wireless-regdb
    network-manager wpasupplicant iw rfkill bluez openssh-server
    alsa-utils alsa-ucm-conf systemd-timesyncd
)
rootfs_packages_sha256=$(printf '%s\n' "${packages[@]}" | sha256sum | cut -d ' ' -f1)
default_user_groups='sudo,audio'
rootfs_defaults_sha256=$( {
    printf '%s\n' "$default_user_groups"
    cat "$script_dir/alsa-rg353v.conf" "$script_dir/asound-rg353v.conf"
} | sha256sum | cut -d ' ' -f1)

built_in=(
    ARCH_ROCKCHIP
    BLK_DEV_INITRD RD_GZIP PARTITION_ADVANCED EFI_PARTITION MSDOS_PARTITION
    DEVTMPFS DEVTMPFS_MOUNT TMPFS TMPFS_POSIX_ACL EXT4_FS
    FHANDLE AUTOFS_FS CGROUPS CGROUP_BPF SECCOMP
    VT VT_CONSOLE FW_LOADER INPUT INPUT_EVDEV INPUT_KEYBOARD KEYBOARD_GPIO
    INPUT_MISC INPUT_RK805_PWRKEY INPUT_JOYSTICK INPUT_TOUCHSCREEN
    PINCTRL_ROCKCHIP GPIO_ROCKCHIP GPIOLIB
    I2C I2C_RK3X MFD_RK8XX_I2C REGULATOR REGULATOR_RK808 REGULATOR_FIXED_VOLTAGE
    PWM PWM_ROCKCHIP BACKLIGHT_CLASS_DEVICE BACKLIGHT_PWM COMMON_CLK_RK808
    IOMMU_SUPPORT ROCKCHIP_IOMMU ROCKCHIP_PM_DOMAINS CMA DMA_CMA PM_DEVFREQ
    DRM DRM_ROCKCHIP ROCKCHIP_VOP2 ROCKCHIP_DW_MIPI_DSI ROCKCHIP_DW_HDMI
    DRM_PANEL_NEWVISION_NV3051D DRM_PANEL_SITRONIX_ST7703
    PHY_ROCKCHIP_INNO_DSIDPHY DRM_FBDEV_EMULATION FRAMEBUFFER_CONSOLE
    FRAMEBUFFER_CONSOLE_DETECT_PRIMARY FRAMEBUFFER_CONSOLE_ROTATION
    MMC MMC_BLOCK MMC_DW MMC_DW_ROCKCHIP MMC_SDHCI MMC_SDHCI_PLTFM MMC_SDHCI_OF_DWCMSHC
    PWRSEQ_SIMPLE
    EXTCON USB_SUPPORT USB USB_XHCI_HCD USB_XHCI_PLATFORM
    USB_EHCI_HCD USB_EHCI_HCD_PLATFORM USB_OHCI_HCD USB_OHCI_HCD_PLATFORM
    USB_DWC3 USB_DWC3_DUAL_ROLE USB_DWC3_OF_SIMPLE USB_ROLE_SWITCH
    PHY_ROCKCHIP_INNO_USB2 PHY_ROCKCHIP_NANENG_COMBO_PHY
    HID HID_GENERIC USB_HID
    NET PACKET UNIX INET IPV6 WLAN WLAN_VENDOR_REALTEK WLAN_VENDOR_BROADCOM
    RFKILL SERIAL_8250 SERIAL_8250_DW SERIAL_DEV_BUS SERIAL_DEV_CTRL_TTYPORT
    BT_HCIUART_SERDEV BT_HCIUART_3WIRE BT_HCIUART_RTL BT_HCIUART_BCM BT_LE BT_BREDR
    MODULES MODULE_UNLOAD
)
modules=(
    DRM_PANFROST CFG80211 MAC80211 RTW88 RTW88_8821CS BRCMFMAC
    BT BT_HCIUART BT_HIDP BT_HCIBTUSB HID_MULTITOUCH UHID INPUT_UINPUT
    SND SND_SOC SND_SOC_ROCKCHIP SND_SOC_ROCKCHIP_I2S_TDM SND_SOC_RK817 SND_SOC_ROCKCHIP_SPDIF
    SND_SIMPLE_CARD DRM_DW_HDMI_I2S_AUDIO
    JOYSTICK_ADC KEYBOARD_ADC INPUT_PWM_VIBRA INPUT_JOYDEV
    TOUCHSCREEN_HYNITRON_CSTXXX IIO IIO_BUFFER_CB IIO_MUX ROCKCHIP_SARADC
    CHARGER_RK817 ROCKCHIP_THERMAL
    USB_STORAGE SCSI BLK_DEV_SD
)
config_args=()
for symbol in "${built_in[@]}"; do
    config_args+=(--enable "$symbol")
done
for symbol in "${modules[@]}"; do
    config_args+=(--module "$symbol")
done
config_args+=(--set-str LOCALVERSION '-rg353v' \
    --disable LOCALVERSION_AUTO --enable DEBUG_INFO_NONE --disable DEBUG_INFO_BTF)
kernel_config_sha256=$(printf '%s\n' "${config_args[@]}" | sha256sum | cut -d ' ' -f1)

if [[ $(id -u) != 0 || $(uname -m) != aarch64 ]]; then
    echo 'Run this script as root inside a Linux ARM64 build environment.' >&2
    exit 1
fi
reuse_userspace=false
if [[ -f "$complete" && -s "$rootfs/boot/Image" && -s "$rootfs/boot/initrd.img" && -s "$rootfs/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb" ]]; then
    if [[ $(head -n1 "$complete") == "$expected_release" ]] && [[ -s "$rootfs/lib/modules/$expected_release/modules.dep" ]] &&
        grep -Fxq "rootfs_packages_sha256=$rootfs_packages_sha256" "$complete" &&
        grep -Fxq "rootfs_defaults_sha256=$rootfs_defaults_sha256" "$complete"; then
        if grep -Fxq "kernel_patches_sha256=$kernel_patches_sha256" "$complete" &&
            grep -Fxq "kernel_config_sha256=$kernel_config_sha256" "$complete"; then
            echo "Reusing completed root filesystem: $rootfs"
            exit 0
        fi
        # A previous build has a compatible Debian userspace. Refresh its
        # kernel in a separate staging directory before replacing the cache.
        reuse_userspace=true
    fi
    echo "Refreshing the stale root filesystem: $rootfs"
elif [[ -e "$rootfs" || -e "$complete" ]]; then
    echo "Incomplete or invalid rootfs output in $build_dir; move it aside and rerun." >&2
    exit 1
fi

jobs=${JOBS:-$(nproc)}
if [[ -z ${JOBS:-} && $jobs -gt 4 ]]; then
    jobs=4
fi

archive="linux-$kernel_version.tar.xz"
kernel_source="$build_dir/linux-$kernel_version"
kernel_build="$build_dir/linux-build"

if [[ ! -f "$build_dir/$archive" ]]; then
    curl --fail --location --retry 3 --output "$build_dir/$archive.part" \
        "https://cdn.kernel.org/pub/linux/kernel/v6.x/$archive"
    mv "$build_dir/$archive.part" "$build_dir/$archive"
fi
printf '%s  %s\n' "$kernel_sha256" "$build_dir/$archive" | sha256sum --check
if [[ ! -f "$kernel_source/Makefile" ]]; then
    tar -xf "$build_dir/$archive" -C "$build_dir"
fi

# Apply the display and power-off fixes. A cached source tree may already
# contain either patch.
patch_args=(--directory="$kernel_source" --strip=1 --batch --forward --fuzz=0)
for kernel_patch in "${kernel_patches[@]}"; do
    if patch "${patch_args[@]}" --dry-run --silent < "$kernel_patch"; then
        patch "${patch_args[@]}" < "$kernel_patch"
    elif patch "${patch_args[@]}" --reverse --dry-run --silent < "$kernel_patch"; then
        echo "$(basename "$kernel_patch") is already applied."
    else
        echo "$(basename "$kernel_patch") does not match the cached kernel source: $kernel_source" >&2
        exit 1
    fi
done
mkdir -p "$kernel_build"

# Start with the arm64 defaults, retaining Rockchip support. Disable the
# other platform families and the general-purpose defconfig's bulk modules,
# then explicitly enable the board's display, storage and input drivers.
sed -E '/^CONFIG_ARCH_ROCKCHIP=y$/b; s/^(CONFIG_ARCH_[A-Z0-9_]+)=y$/# \1 is not set/; s/^(CONFIG_[A-Z0-9_]+)=m$/# \1 is not set/' \
    "$kernel_source/arch/arm64/configs/defconfig" > "$kernel_build/.config"

"$kernel_source/scripts/config" --file "$kernel_build/.config" \
    "${config_args[@]}"

make_kernel=(make -C "$kernel_source" O="$kernel_build" ARCH=arm64)
"${make_kernel[@]}" olddefconfig

# Fail early if Kconfig dependencies drop a driver needed to reach the prompt.
for symbol in DRM_ROCKCHIP ROCKCHIP_VOP2 ROCKCHIP_DW_MIPI_DSI \
    DRM_PANEL_NEWVISION_NV3051D DRM_PANEL_SITRONIX_ST7703 \
    DRM_FBDEV_EMULATION FRAMEBUFFER_CONSOLE MMC_DW_ROCKCHIP EXT4_FS USB_HID; do
    if ! grep -qx "CONFIG_$symbol=y" "$kernel_build/.config"; then
        echo "Required kernel configuration CONFIG_$symbol=y is missing." >&2
        exit 1
    fi
done

"${make_kernel[@]}" -j"$jobs" Image modules dtbs
kernel_release=$("${make_kernel[@]}" --no-print-directory -s kernelrelease)
if [[ "$kernel_release" != "$expected_release" ]]; then
    echo "Unexpected kernel release: $kernel_release (expected $expected_release)" >&2
    exit 1
fi

# Build in a temporary directory, so an interrupted run cannot look complete.
staging=$(mktemp -d "$build_dir/.rootfs.XXXXXX")
chmod 0755 "$staging"
cleanup_rootfs() {
    local status=$?
    trap - EXIT
    local still_mounted=0
    for directory in sys proc dev; do
        if mountpoint -q "$staging/$directory"; then
            if ! umount "$staging/$directory"; then
                still_mounted=1
            fi
        fi
    done
    if (( still_mounted )); then
        echo "Unmount the filesystems under $staging before removing that directory." >&2
        return 1
    fi
    rm -rf -- "$staging"
    return "$status"
}
trap cleanup_rootfs EXIT

export DEBIAN_FRONTEND=noninteractive
if [[ "$reuse_userspace" == true ]]; then
    cp -a --reflink=auto "$rootfs/." "$staging/"
    rm -rf -- "$staging/usr/lib/modules/$kernel_release"
else
debootstrap --arch=arm64 --variant=minbase --components=main,non-free-firmware \
    --include="$(IFS=,; echo "${packages[*]}")" trixie "$staging" \
    https://deb.debian.org/debian

cat > "$staging/etc/apt/sources.list" <<'APT'
deb https://deb.debian.org/debian trixie main non-free-firmware
deb https://deb.debian.org/debian trixie-updates main non-free-firmware
deb https://security.debian.org/debian-security trixie-security main non-free-firmware
APT
cat > "$staging/etc/fstab" <<'FSTAB'
LABEL=rootfs / ext4 defaults,noatime 0 1
FSTAB
printf '%s\n' rg353v > "$staging/etc/hostname"
cat > "$staging/etc/hosts" <<'HOSTS'
127.0.0.1 localhost
127.0.1.1 rg353v
::1 localhost ip6-localhost ip6-loopback
HOSTS

chroot "$staging" useradd --create-home --shell /bin/bash --groups "$default_user_groups" anbernic
printf '%s\n' 'anbernic:anbernic' | chroot "$staging" chpasswd
chroot "$staging" passwd -l root
chroot "$staging" systemctl --root=/ set-default multi-user.target
chroot "$staging" systemctl --root=/ enable getty@tty1.service

install -D -m 0644 "$script_dir/alsa-rg353v.conf" \
    "$staging/usr/share/alsa/init/postinit/10-rg353v.conf"
install -m 0644 "$script_dir/asound-rg353v.conf" "$staging/etc/asound.conf"

install -d "$staging/etc/ssh/sshd_config.d"
cat > "$staging/etc/ssh/sshd_config.d/00-rg353v.conf" <<'SSH_CONFIG'
PermitRootLogin no
PasswordAuthentication yes
SSH_CONFIG

# The image uses an empty machine-id. Run Debian's key generator before
# SSH even when systemd does not identify the boot as the first boot.
install -d "$staging/etc/systemd/system/sshd-keygen.service.d"
cat > "$staging/etc/systemd/system/sshd-keygen.service.d/10-rg353v.conf" <<'KEYGEN_SERVICE'
[Unit]
Description=Generate missing SSH host keys
ConditionFirstBoot=
ConditionPathIsReadWrite=/etc/ssh
ConditionPathIsSymbolicLink=!/etc/ssh
KEYGEN_SERVICE
chroot "$staging" systemctl --root=/ enable \
    NetworkManager.service bluetooth.service ssh.service sshd-keygen.service \
    systemd-timesyncd.service
fi

mkdir -p "$staging/boot/dtbs/rockchip"
install -m 0644 "$kernel_build/arch/arm64/boot/Image" "$staging/boot/Image"
install -m 0644 "$kernel_build/.config" "$staging/boot/config-$kernel_release"
install -m 0644 "$kernel_build/arch/arm64/boot/dts/rockchip/rk3566-anbernic-rg353v.dtb" \
    "$staging/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb"
"${make_kernel[@]}" INSTALL_MOD_PATH="$staging" INSTALL_MOD_STRIP=1 modules_install
rm -f -- "$staging/lib/modules/$kernel_release/build" "$staging/lib/modules/$kernel_release/source"

# Include the storage drivers needed to resolve the SD root device on the
# target hardware, using the configured partition UUID or filesystem label.
printf '%s\n' 'COMPRESS=gzip' 'MODULES=most' > "$staging/etc/initramfs-tools/conf.d/rg353v"
mount --bind /dev "$staging/dev"
mount --bind /proc "$staging/proc"
mount --bind /sys "$staging/sys"
if [[ "$reuse_userspace" == true ]]; then
    chroot "$staging" update-initramfs -u -k "$kernel_release"
else
    chroot "$staging" update-initramfs -c -k "$kernel_release"
fi
cp "$staging/boot/initrd.img-$kernel_release" "$staging/boot/initrd.img"
umount "$staging/sys" "$staging/proc" "$staging/dev"

chroot "$staging" apt-get clean
truncate -s 0 "$staging/etc/machine-id"
# Let each installed system generate its own SSH identity.
rm -f -- "$staging"/etc/ssh/ssh_host_*_key{,.pub}
# Avoid baking the build container's resolver settings into the SD image.
rm -f "$staging/etc/resolv.conf"
touch "$staging/etc/resolv.conf"

test -s "$staging/boot/Image"
test -s "$staging/boot/initrd.img"
test -s "$staging/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb"
test -s "$staging/lib/modules/$kernel_release/modules.dep"

# Keep the previous cache until the new kernel, modules and initramfs have
# all been built and installed. Publish the completion marker last.
new_complete=$(mktemp "$build_dir/.rootfs-complete.XXXXXX")
printf '%s\nkernel_patches_sha256=%s\nkernel_config_sha256=%s\nrootfs_packages_sha256=%s\nrootfs_defaults_sha256=%s\n' \
    "$kernel_release" "$kernel_patches_sha256" "$kernel_config_sha256" \
    "$rootfs_packages_sha256" "$rootfs_defaults_sha256" > "$new_complete"
previous_rootfs=''
if [[ -d "$rootfs" ]]; then
    previous_rootfs=$(mktemp -d "$build_dir/.rootfs-previous.XXXXXX")
    mv "$rootfs" "$previous_rootfs/rootfs"
fi
if ! mv "$staging" "$rootfs"; then
    if [[ -n "$previous_rootfs" ]]; then
        mv "$previous_rootfs/rootfs" "$rootfs"
        rmdir "$previous_rootfs"
    fi
    rm -f -- "$new_complete"
    exit 1
fi
if ! mv -f "$new_complete" "$complete"; then
    mv "$rootfs" "$staging"
    if [[ -n "$previous_rootfs" ]]; then
        mv "$previous_rootfs/rootfs" "$rootfs"
        rmdir "$previous_rootfs"
    fi
    rm -f -- "$new_complete"
    exit 1
fi
trap - EXIT
if [[ -n "$previous_rootfs" ]]; then
    rm -rf -- "$previous_rootfs"
fi
printf 'Root filesystem ready at %s\n' "$rootfs"
