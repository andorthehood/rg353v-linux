#!/usr/bin/env bash
set -euo pipefail

build_dir=${BUILD_DIR:-/work/build}
output_dir=${OUTPUT_DIR:-/output}
rootfs="$build_dir/rootfs"
bootloader="$build_dir/u-boot-rockchip.bin"
dtb=dtbs/rockchip/rk3566-anbernic-rg353v.dtb
image_size_mib=3072
boot_start_mib=16
boot_size_mib=256
root_start_mib=$((boot_start_mib + boot_size_mib))
root_size_mib=$((image_size_mib - root_start_mib - 16))

for path in "$bootloader" "$rootfs/boot/Image" "$rootfs/boot/$dtb"; do
    if [[ ! -s "$path" ]]; then
        echo "Missing required boot artifact: $path" >&2
        exit 1
    fi
done

# The bootloader starts at sector 64 and must fit before the first partition.
if (( $(stat -c %s "$bootloader") > boot_start_mib * 1024 * 1024 - 32768 )); then
    echo "U-Boot does not fit in the reserved boot area." >&2
    exit 1
fi

mkdir -p "$output_dir"
tmp_dir=$(mktemp -d "$build_dir/assemble.XXXXXX")
trap 'rm -rf -- "$tmp_dir"' EXIT

boot_img="$tmp_dir/boot.fat"
root_img="$tmp_dir/root.ext4"
disk_img="$tmp_dir/rg353v.img"
boot_files="$tmp_dir/boot-files"

mkdir -p "$boot_files/extlinux" "$boot_files/dtbs/rockchip"
cp "$rootfs/boot/Image" "$boot_files/Image"
cp "$rootfs/boot/$dtb" "$boot_files/$dtb"

initrd_line=''
if [[ -s "$rootfs/boot/initrd.img" ]]; then
    cp -L "$rootfs/boot/initrd.img" "$boot_files/initrd.img"
    initrd_line='  INITRD /initrd.img'
fi

cat > "$boot_files/extlinux/extlinux.conf" <<EOF
DEFAULT debian
TIMEOUT 10
LABEL debian
  MENU LABEL Debian 13 - RG353V console
  LINUX /Image
  FDT /$dtb
$initrd_line
  APPEND root=LABEL=rootfs rootwait rw console=ttyS2,1500000n8 console=tty0 consoleblank=0 loglevel=7 logo.nologo systemd.show_status=1
EOF

truncate -s "${boot_size_mib}M" "$boot_img"
mkfs.vfat -F 32 -n BOOT "$boot_img"
mcopy -i "$boot_img" -s "$boot_files/"* ::/
fsck.vfat -n "$boot_img"

truncate -s "${root_size_mib}M" "$root_img"
mkfs.ext4 -F -L rootfs -m 0 -d "$rootfs" "$root_img"
e2fsck -fn "$root_img"

# Construct a regular disk image, with no loop devices or host disks involved.
truncate -s "${image_size_mib}M" "$disk_img"
sfdisk "$disk_img" <<EOF
label: dos
unit: sectors

start=$((boot_start_mib * 2048)), size=$((boot_size_mib * 2048)), type=c, bootable
start=$((root_start_mib * 2048)), size=$((root_size_mib * 2048)), type=83
EOF

dd if="$bootloader" of="$disk_img" bs=512 seek=64 conv=notrunc status=none
dd if="$boot_img" of="$disk_img" bs=4M seek=$((boot_start_mib / 4)) conv=notrunc,sparse status=none
dd if="$root_img" of="$disk_img" bs=4M seek=$((root_start_mib / 4)) conv=notrunc,sparse status=none
sfdisk --verify "$disk_img"

image_name=rg353v-linux-standalone.img
cp --sparse=always "$disk_img" "$output_dir/$image_name.tmp"
mv "$output_dir/$image_name.tmp" "$output_dir/$image_name"
(cd "$output_dir" && sha256sum "$image_name" > "$image_name.sha256")
echo "Image ready: $output_dir/$image_name"
