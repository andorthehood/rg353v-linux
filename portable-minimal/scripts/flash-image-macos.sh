#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# != 2 || ! "$2" =~ ^/dev/disk[0-9]+$ ]]; then
    echo "Usage: sudo $0 /path/to/rg353v-portable-minimal.img /dev/diskN" >&2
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
if (( image_size > card_size || image_size < 2097152 || image_size % 1048576 != 0 || card_size % 512 != 0 )); then
    echo "Invalid image size for this card." >&2
    exit 1
fi

sha256() {
    /usr/bin/openssl dgst -sha256 -r "$@" | awk '{ print $1 }'
}

expected=$(awk '{ print $1 }' "$image.sha256")
actual=$(sha256 "$image")
if [[ "$expected" != "$actual" ]]; then
    echo "Image checksum mismatch." >&2
    exit 1
fi

body_blocks=$((image_size / 1048576 - 1))
expected_head=$(dd if="$image" bs=1m count=1 2>/dev/null | sha256)
expected_body=$(dd if="$image" bs=1m skip=1 2>/dev/null | sha256)

echo "Writing $image to $disk ($(read_info MediaName))."
diskutil unmountDisk "$disk"
# Clear any backup GPT from the previous layout, at the physical end of the card.
dd if=/dev/zero of="$raw_disk" bs=512 count=2048 seek=$((card_size / 512 - 2048))
# Clear the old partition table and write the new image body first. Publishing
# the new table at the end prevents macOS from mounting and modifying BOOT
# before we verify its bytes.
dd if=/dev/zero of="$raw_disk" bs=1m count=1
dd if="$image" of="$raw_disk" bs=1m skip=1 seek=1 conv=notrunc
sync

echo "Verifying the written image body."
written_body=$(dd if="$raw_disk" bs=1m skip=1 count="$body_blocks" | sha256)
if [[ "$written_body" != "$expected_body" ]]; then
    echo "The SD card image body does not match the source." >&2
    exit 1
fi

echo "Writing and verifying the partition table and initial boot region."
dd if="$image" of="$raw_disk" bs=1m count=1 conv=notrunc
sync
written_head=$(dd if="$raw_disk" bs=1m count=1 | sha256)
if [[ "$written_head" != "$expected_head" ]]; then
    echo "The SD card initial boot region does not match the source." >&2
    exit 1
fi

diskutil eject "$disk"
echo "SD card written, verified and ejected."
