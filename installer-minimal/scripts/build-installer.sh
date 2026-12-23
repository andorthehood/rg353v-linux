#!/usr/bin/env bash
set -euo pipefail

build_dir=${BUILD_DIR:-/work/build}
output_dir=${OUTPUT_DIR:-/output}
donor=/input/arkos-donor
header_bytes=1048576

exec 9>"$build_dir/.build.lock"
flock -x 9
/work/scripts/build-rootfs.sh

work_dir=$(mktemp -d "$build_dir/installer.XXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT

export ARKOS_IMAGE="$donor"
case "${DONOR_FORMAT:?Set DONOR_FORMAT to raw or xz}" in
    raw) ;;
    xz)
        ARKOS_IMAGE="$work_dir/arkos-donor.img"
        xz -dc "$donor" > "$ARKOS_IMAGE"
        ;;
    *) echo "Unknown donor format: $DONOR_FORMAT" >&2; exit 1 ;;
esac

# Assemble the internal image from the unmodified Debian root filesystem.
OUTPUT_DIR="$work_dir" IMAGE_NAME=rg353v-internal.img \
    ROOTFS_DIR="$build_dir/rootfs" /work/scripts/assemble-stock-compatible-image.sh
internal_image="$work_dir/rg353v-internal.img"

image_root_ids() {
    local image=$1 geometry start sectors partuuid filesystem_uuid
    geometry=$(sfdisk --json "$image" | python3 -c '
import json
import sys

table = json.load(sys.stdin)["partitiontable"]
if table["label"] != "gpt" or table["sectorsize"] != 512 or len(table["partitions"]) != 4:
    sys.exit("Expected a four-partition GPT image.")
root = table["partitions"][3]
print(root["start"], root["size"], root["uuid"].lower())
')
    read -r start sectors partuuid <<< "$geometry"
    filesystem_uuid=$(blkid -p -O "$((start * 512))" -S "$((sectors * 512))" \
        -s UUID -o value "$image")
    [[ -n "$partuuid" && -n "$filesystem_uuid" ]] || return 1
    printf '%s %s\n' "$partuuid" "$filesystem_uuid"
}

internal_ids=$(image_root_ids "$internal_image")
read -r internal_partuuid internal_uuid <<< "$internal_ids"
image_bytes=$(stat -c %s "$internal_image")
if (( image_bytes <= header_bytes || image_bytes % header_bytes != 0 )); then
    echo 'Invalid internal image size.' >&2
    exit 1
fi

# Work on a private copy so installer packages and payload never enter the
# shared clean rootfs or the internal image.
staging="$work_dir/rootfs"
mkdir -p "$staging"
cp -a --reflink=auto "$build_dir/rootfs/." "$staging/"

payload="$staging/opt/rg353v-installer"
install -d -m 0755 "$payload"
dd if="$internal_image" of="$payload/head.bin" bs=1M count=1 status=none
dd if="$internal_image" bs=4M iflag=skip_bytes skip="$header_bytes" status=none | \
    xz -T2 -3 > "$payload/body.img.xz"
body_sha256=$(dd if="$internal_image" bs=4M iflag=skip_bytes skip="$header_bytes" status=none | \
    sha256sum | cut -d ' ' -f1)
decoded_body_sha256=$(xz -dc "$payload/body.img.xz" | sha256sum | cut -d ' ' -f1)
if [[ "$decoded_body_sha256" != "$body_sha256" || $(stat -c %s "$payload/head.bin") != "$header_bytes" ]]; then
    echo 'Internal installer payload verification failed.' >&2
    exit 1
fi

printf '%s\n' "$image_bytes" "$body_sha256" "$internal_partuuid" "$internal_uuid" > "$payload/payload.info"
(
    cd -- "$payload"
    sha256sum head.bin body.img.xz payload.info > SHA256SUMS
    sha256sum -c SHA256SUMS
)

export DEBIAN_FRONTEND=noninteractive
cp -L /etc/resolv.conf "$staging/etc/resolv.conf"
chroot "$staging" apt-get update
chroot "$staging" apt-get install -y --no-install-recommends fdisk xz-utils
chroot "$staging" apt-get clean
rm -rf -- "$staging/var/lib/apt/lists"/*
rm -f -- "$staging/etc/resolv.conf"
touch "$staging/etc/resolv.conf"

install -D -m 0755 /work/installer/rg353v-install.sh "$staging/usr/local/sbin/rg353v-install"
cc -std=c11 -O2 -Wall -Wextra -Werror /work/installer/wait-for-start.c -o "$work_dir/rg353v-wait-for-start"
install -D -m 0755 "$work_dir/rg353v-wait-for-start" "$staging/usr/local/libexec/rg353v-wait-for-start"
install -D -m 0755 /work/installer/rg353v-installer-console.sh "$staging/usr/local/sbin/rg353v-installer-console"
install -D -m 0644 /work/installer/rg353v-installer.service "$staging/etc/systemd/system/rg353v-installer.service"
chroot "$staging" systemctl --root=/ disable getty@tty1.service
chroot "$staging" systemctl --root=/ mask getty@tty1.service
chroot "$staging" systemctl --root=/ enable rg353v-installer.service

OUTPUT_DIR="$output_dir" IMAGE_NAME=rg353v-installer-minimal.img \
    ROOTFS_DIR="$staging" /work/scripts/assemble-stock-compatible-image.sh
installer_ids=$(image_root_ids "$output_dir/rg353v-installer-minimal.img")
read -r installer_partuuid installer_uuid <<< "$installer_ids"
if [[ "$installer_partuuid" == "$internal_partuuid" || "$installer_uuid" == "$internal_uuid" ]]; then
    echo 'Installer SD and internal image have duplicate root filesystem identities.' >&2
    exit 1
fi
