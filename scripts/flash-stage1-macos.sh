#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# != 2 || ! "$2" =~ ^/dev/disk[0-9]+$ ]]; then
    echo "Usage: sudo $0 /path/to/rg353v-stage1.img /dev/diskN" >&2
    exit 1
fi

image=$1
disk=$2
raw_disk="/dev/r${disk##*/}"
info=$(diskutil info -plist "$disk")

read_info() {
    printf '%s' "$info" | plutil -extract "$1" raw -o - -
}

if [[ $EUID != 0 ]]; then
    echo "Administrator privileges are required to write a card." >&2
    exit 1
fi

# Only allow an actual writable, whole SD card in the card reader.
if [[ $(read_info WholeDisk) != true || $(read_info RemovableMedia) != true || \
      $(read_info BusProtocol) != 'Secure Digital' || \
      $(read_info VirtualOrPhysical) != Physical || $(read_info WritableMedia) != true ]]; then
    echo "Refusing to write: $disk is not a writable, removable SD card." >&2
    exit 1
fi

image_size=$(stat -f %z "$image")
card_size=$(read_info TotalSize)
if (( image_size > card_size || image_size == 0 || image_size % 1048576 != 0 || card_size % 512 != 0 )); then
    echo "Invalid image size for this card." >&2
    exit 1
fi

expected=$(awk '{ print $1 }' "$image.sha256")
actual=$(shasum -a 256 "$image" | awk '{ print $1 }')
if [[ "$expected" != "$actual" ]]; then
    echo "Image checksum mismatch." >&2
    exit 1
fi

echo "Writing $image to $disk ($(read_info MediaName))."
diskutil unmountDisk "$disk"
# Clear any backup GPT from the previous layout, at the physical end of the card.
dd if=/dev/zero of="$raw_disk" bs=512 count=2048 seek=$((card_size / 512 - 2048))
dd if="$image" of="$raw_disk" bs=1m
sync

echo "Verifying the written image."
written=$(dd if="$raw_disk" bs=1m count=$((image_size / 1048576)) | shasum -a 256 | awk '{ print $1 }')
if [[ "$written" != "$expected" ]]; then
    echo "The SD card read-back checksum does not match the image." >&2
    exit 1
fi

diskutil eject "$disk"
echo "SD card written, verified and ejected."
