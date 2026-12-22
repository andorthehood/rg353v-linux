#!/usr/bin/env bash
set -euo pipefail

build_dir=${BUILD_DIR:-/work/build}
output_dir=${OUTPUT_DIR:-/output}
rootfs="$build_dir/rootfs"
root_uuid=${ROOT_UUID:?Set ROOT_UUID to the existing extlinux.conf root UUID}
root_partuuid=${ROOT_PARTUUID:?Set ROOT_PARTUUID to the SD root partition GPT UUID}
root_partuuid=$(printf '%s' "$root_partuuid" | tr '[:upper:]' '[:lower:]')
legacy_dtb=${LEGACY_DTB:-$output_dir/arkos-boot-reference/rk3566-OC.dtb}

test -s "$rootfs/boot/Image"
test -s "$rootfs/boot/initrd.img"
test -s "$rootfs/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb"
test -s "$legacy_dtb"

mkdir -p "$output_dir/legacy-boot"
install -d -m 2755 "$rootfs/var/log/journal"

# Orphan-file is enabled by modern mke2fs and is unavailable in Linux 4.19.
image="$output_dir/rg353v-stage1-rootfs.ext4"
truncate -s 2784M "$image.tmp"
mkfs.ext4 -F -L rootfs -U "$root_uuid" -O ^orphan_file -m 0 -d "$rootfs" "$image.tmp"
e2fsck -fn "$image.tmp"
mv "$image.tmp" "$image"
(cd "$output_dir" && sha256sum "${image##*/}" > "${image##*/}.sha256")

cp "$rootfs/boot/Image" "$output_dir/legacy-boot/Image-mainline"
cp "$rootfs/boot/initrd.img" "$output_dir/legacy-boot/initrd-mainline.img"
cp "$rootfs/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb" "$output_dir/legacy-boot/rg353v-mainline.dtb"

# Keep the board's display setup and cap its overclocked CPU operating points.
safe_dtb="$output_dir/legacy-boot/rk3566-stage1-clean.dtb"
cp "$legacy_dtb" "$safe_dtb"
opp_nodes=$(fdtget -l "$safe_dtb" /cpu0-opp-table)
for frequency in 1608000000 1800000000 1992000000; do
    if printf '%s\n' "$opp_nodes" | grep -Fxq "opp-$frequency"; then
        fdtput -r "$safe_dtb" "/cpu0-opp-table/opp-$frequency"
    fi
done

# Rockchip's vendor U-Boot merges these DT properties into extlinux APPEND
# and can override the root device with an obsolete SDK partition ID.
for property in bootargs bootargs_ext; do
    if fdtget -p "$safe_dtb" /chosen | grep -Fxq "$property"; then
        fdtput -d "$safe_dtb" /chosen "$property"
    fi
done

cat > "$output_dir/legacy-boot/extlinux.conf" <<EOF
LABEL Debian
  LINUX /Image
  FDT /rk3566-stage1-clean.dtb
  APPEND root=PARTUUID=$root_partuuid rootfstype=ext4 rootwait rw console=ttyFIQ0,1500000 console=tty1 consoleblank=0 loglevel=7 logo.nologo systemd.show_status=1 video=HDMI-A-1:1280x720@60
EOF

cat > "$output_dir/legacy-boot/extlinux-mainline.conf" <<EOF
LABEL Debian
  LINUX /Image-mainline
  INITRD /initrd-mainline.img
  FDT /rg353v-mainline.dtb
  APPEND root=PARTUUID=$root_partuuid rootfstype=ext4 rootwait rw console=ttyS2,1500000n8 console=tty0 consoleblank=0 loglevel=7 logo.nologo systemd.show_status=1
EOF

echo "Android-compatible root filesystem ready: $image"
