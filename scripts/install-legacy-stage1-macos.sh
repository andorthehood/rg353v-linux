#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# != 2 || ! "$2" =~ ^/dev/disk[0-9]+$ ]]; then
    echo "Usage: sudo $0 /path/to/build /dev/diskN" >&2
    exit 1
fi

build_dir=$1
disk=$2
image="$build_dir/rg353v-stage1-rootfs.ext4"
boot_partition="${disk}s3"
root_partition="${disk}s4"
raw_root="/dev/r${root_partition##*/}"

if [[ $EUID != 0 ]]; then
    echo "Administrator privileges are required to write a card." >&2
    exit 1
fi

disk_info() {
    diskutil info -plist "$1" | plutil -extract "$2" raw -o - -
}

if [[ $(disk_info "$disk" WholeDisk) != true || \
      $(disk_info "$disk" RemovableMedia) != true || \
      $(disk_info "$disk" BusProtocol) != 'Secure Digital' || \
      $(disk_info "$disk" VirtualOrPhysical) != Physical || \
      $(disk_info "$disk" WritableMedia) != true ]]; then
    echo "Refusing to write: $disk is not a writable, removable SD card." >&2
    exit 1
fi

# The tested legacy ArkOS disk layout has loader partitions 1 and 2,
# a FAT boot filesystem at 16 MiB, and the Linux root filesystem in P4.
if [[ $(disk_info "$boot_partition" PartitionMapPartitionOffset) != 16777216 || \
      $(disk_info "$boot_partition" VolumeName) != BOOT ]]; then
    echo "The card does not have the expected legacy boot layout." >&2
    exit 1
fi

image_size=$(stat -f %z "$image")
if (( image_size > $(disk_info "$root_partition" TotalSize) || image_size == 0 || image_size % 1048576 != 0 )); then
    echo "Invalid root filesystem image size for this card." >&2
    exit 1
fi

expected=$(awk '{ print $1 }' "$image.sha256")
actual=$(shasum -a 256 "$image" | awk '{ print $1 }')
if [[ "$actual" != "$expected" ]]; then
    echo "Root filesystem checksum mismatch." >&2
    exit 1
fi

if [[ -z $(disk_info "$boot_partition" MountPoint) ]]; then
    diskutil mount "$boot_partition"
fi
boot_mount=$(disk_info "$boot_partition" MountPoint)
test -s "$boot_mount/Image"
test -s "$boot_mount/uInitrd"
test -s "$boot_mount/rk3566-OC.dtb"
test -s "$boot_mount/extlinux/extlinux.conf"

boot_files=(Image-mainline initrd-mainline.img rg353v-mainline.dtb rg353v-mainline-v2.dtb rk3566-stage1-clean.dtb)
boot_configs=(extlinux-legacy.conf extlinux-mainline.conf extlinux-mainline-v2.conf)
required_bytes=0
for file in "${boot_files[@]}"; do
    if [[ ! -s "$build_dir/legacy-boot/$file" ]]; then
        echo "Missing boot file: $file" >&2
        exit 1
    fi
    file_size=$(stat -f %z "$build_dir/legacy-boot/$file")
    if [[ -f "$boot_mount/$file" ]]; then
        file_size=$((file_size - $(stat -f %z "$boot_mount/$file")))
    fi
    if (( file_size > 0 )); then
        required_bytes=$((required_bytes + file_size))
    fi
done
for file in extlinux.conf "${boot_configs[@]}"; do
    if [[ ! -s "$build_dir/legacy-boot/$file" ]]; then
        echo "Missing boot configuration: $file" >&2
        exit 1
    fi
done
required_bytes=$((required_bytes + 1048576))
available_bytes=$(df -Pk "$boot_mount" | awk 'NR == 2 { printf "%.0f\n", $4 * 1024 }')
if (( available_bytes < required_bytes )); then
    echo "Insufficient free space on the SD boot volume." >&2
    exit 1
fi

partition_uuid=$(disk_info "$root_partition" DiskUUID | tr '[:upper:]' '[:lower:]')
for file in extlinux.conf "${boot_configs[@]}"; do
    if [[ -z "$partition_uuid" ]] || ! grep -Fq "root=PARTUUID=$partition_uuid " "$build_dir/legacy-boot/$file"; then
        echo "The root partition UUID does not match boot configuration: $file" >&2
        exit 1
    fi
done
diskutil unmountDisk "$disk"
echo "Writing Debian to $root_partition."
dd if="$image" of="$raw_root" bs=1m
sync

echo "Verifying the written root filesystem."
written=$(dd if="$raw_root" bs=1m count=$((image_size / 1048576)) | shasum -a 256 | awk '{ print $1 }')
if [[ "$written" != "$expected" ]]; then
    echo "The SD card read-back checksum does not match the image." >&2
    exit 1
fi

diskutil mount "$boot_partition"
boot_mount=$(disk_info "$boot_partition" MountPoint)
for file in "${boot_files[@]}"; do
    cp "$build_dir/legacy-boot/$file" "$boot_mount/$file"
    cmp "$build_dir/legacy-boot/$file" "$boot_mount/$file"
done
for file in "${boot_configs[@]}"; do
    cp "$build_dir/legacy-boot/$file" "$boot_mount/extlinux/$file"
    cmp "$build_dir/legacy-boot/$file" "$boot_mount/extlinux/$file"
done
cp "$build_dir/legacy-boot/extlinux.conf" "$boot_mount/extlinux/extlinux.conf.new"
mv "$boot_mount/extlinux/extlinux.conf.new" "$boot_mount/extlinux/extlinux.conf"
cmp "$build_dir/legacy-boot/extlinux.conf" "$boot_mount/extlinux/extlinux.conf"
sync
diskutil eject "$disk"
echo "Debian root filesystem written and verified; SD card ejected."
