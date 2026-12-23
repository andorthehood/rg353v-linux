#!/usr/bin/env bash
set -euo pipefail

# Build a complete SD image from a stock-compatible RG353V ArkOS image and
# our Debian rootfs. The donor is read only; no block devices are accessed.
donor=${ARKOS_IMAGE:?Set ARKOS_IMAGE to an extracted RG353V ArkOS .img file}
build_dir=${BUILD_DIR:-/work/build}
output_dir=${OUTPUT_DIR:-/output}
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
image_name=rg353v-stage1-stock-compatible.img
boot_profile=${BOOT_PROFILE:-legacy}
case "$boot_profile" in
    legacy) default_config=extlinux-legacy.conf ;;
    mainline-v1) default_config=extlinux-mainline.conf ;;
    mainline-v2) default_config=extlinux-mainline-v2.conf ;;
    *) echo "Unknown boot profile: $boot_profile" >&2; exit 1 ;;
esac
sector_size=512
boot_start=32768
loader_start=64
mib=1048576

if [[ ! -f "$donor" || ! -r "$donor" ]]; then
    echo "ArkOS donor must be a readable raw disk image: $donor" >&2
    exit 1
fi
mkdir -p "$build_dir" "$output_dir"
donor=$(realpath "$donor")
build_dir=$(realpath "$build_dir")
output_dir=$(realpath "$output_dir")
if [[ "$donor" == "$output_dir/$image_name" ]]; then
    echo 'The donor must be different from the output image.' >&2
    exit 1
fi

tmp_dir=$(mktemp -d "$build_dir/stock-compatible.XXXXXX")
output_tmp=$(mktemp "$output_dir/.$image_name.XXXXXX")
trap 'rm -rf -- "$tmp_dir"; rm -f -- "$output_tmp"' EXIT

donor_table="$tmp_dir/donor-gpt.json"
new_table="$tmp_dir/new-gpt.txt"
sfdisk --json "$donor" > "$donor_table"

# Keep the original loader partition descriptors and boot partition geometry.
# P4 keeps its starting sector and type/name, but receives a new filesystem
# and partition UUID. The donor's old root and games are never copied.
root_partuuid=$(uuidgen | tr '[:upper:]' '[:lower:]')
geometry=$(python3 - "$donor_table" "$new_table" "$root_partuuid" <<'PY'
import json
import sys

table_path, output_path, root_uuid = sys.argv[1:]
with open(table_path) as source:
    table = json.load(source)["partitiontable"]

partitions = table["partitions"]
if table["label"] != "gpt" or table["sectorsize"] != 512 or len(partitions) < 4:
    sys.exit("Expected a 512-byte-sector ArkOS GPT image with at least four partitions.")

first, second, boot, root = partitions[:4]
if (boot["start"] != 32768 or first["start"] < 64
        or first["start"] + first["size"] > second["start"]
        or second["start"] + second["size"] > boot["start"]
        or boot["start"] + boot["size"] > root["start"]):
    sys.exit("Donor does not have the expected RG353V reserved loader and boot layout.")


def entry(partition, uuid=None, include_size=True):
    fields = [f'start={partition["start"]}']
    if include_size:
        fields.append(f'size={partition["size"]}')
    fields.extend((f'type={partition["type"]}', f'uuid={uuid or partition["uuid"]}'))
    for field in ("name", "attrs"):
        if field in partition:
            fields.append(f'{field}={json.dumps(partition[field])}')
    return ", ".join(fields)


with open(output_path, "w") as output:
    output.write("label: gpt\nunit: sectors\n\n")
    for partition in (first, second, boot):
        output.write(entry(partition) + "\n")
    output.write(entry(root, uuid=root_uuid, include_size=False))

print(boot["size"], root["start"])
PY
)
read -r boot_size root_start <<< "$geometry"

if (( $(stat -c %s "$donor") < (boot_start + boot_size) * sector_size )); then
    echo 'Donor boot partition extends beyond the source image.' >&2
    exit 1
fi

# Extract the FAT partition to a temporary regular file. This keeps mtools
# away from the original donor and works without mounting anything.
source_boot="$tmp_dir/source-boot.fat"
source_files="$tmp_dir/source-files"
mkdir -p "$source_files"
dd if="$donor" of="$source_boot" bs=512 skip="$boot_start" count="$boot_size" status=none
mcopy -i "$source_boot" ::/Image "$source_files/Image"
mcopy -i "$source_boot" ::/rk3566-OC.dtb "$source_files/rk3566-OC.dtb"
legacy_dtb="$source_files/rk3566-OC.dtb"

model=$(fdtget "$legacy_dtb" / model)
if [[ "$model" != *RG353V* ]]; then
    echo "Donor device tree is not an RG353V board: $model" >&2
    exit 1
fi

# Stage 1 boots the vendor kernel directly to Debian, so storage, ext4 and
# the framebuffer must work without the donor's original initramfs/modules.
python3 - "$source_files/Image" <<'PY'
import gzip
import pathlib
import re
import sys

image = pathlib.Path(sys.argv[1]).read_bytes()
if image[56:60] != b"ARM\x64":
    sys.exit("Donor /Image is not a raw ARM64 Linux kernel.")

version = re.search(rb"Linux version [^\x00\n]{1,256}", image)
if version is None:
    sys.exit("Could not identify the donor kernel version.")
print("Donor kernel:", version.group().decode(errors="replace"))

start = image.find(b"IKCFG_ST")
end = image.find(b"IKCFG_ED", start)
if start < 0 or end < 0:
    sys.exit("The vendor kernel does not expose an embedded config to verify direct boot.")

config = gzip.decompress(image[start + 8:end]).decode().splitlines()
required = (
    "MMC_BLOCK", "MMC_DW_ROCKCHIP", "EFI_PARTITION", "EXT4_FS",
    "DEVTMPFS", "DEVTMPFS_MOUNT", "DRM_ROCKCHIP", "DRM_FBDEV_EMULATION",
    "FRAMEBUFFER_CONSOLE", "VT_CONSOLE", "USB_HID",
)
missing = [symbol for symbol in required if f"CONFIG_{symbol}=y" not in config]
if missing:
    sys.exit("Missing built-in direct-boot drivers: " + ", ".join(missing))
PY

# Assemble the same rootfs and corrected vendor DTB as the validated in-place
# conversion, but use fresh UUIDs for the new SD image. All files are staged.
legacy_output="$tmp_dir/legacy"
root_uuid=$(uuidgen)
BUILD_DIR="$build_dir" OUTPUT_DIR="$legacy_output" LEGACY_DTB="$legacy_dtb" \
    ROOT_UUID="$root_uuid" ROOT_PARTUUID="$root_partuuid" \
    "$script_dir/assemble-legacy-rootfs.sh"

root_img="$legacy_output/rg353v-stage1-rootfs.ext4"
root_bytes=$(stat -c %s "$root_img")
if (( root_bytes == 0 || root_bytes % sector_size != 0 )); then
    echo 'Debian root filesystem image is not sector aligned.' >&2
    exit 1
fi
root_sectors=$((root_bytes / sector_size))
printf ', size=%s\n' "$root_sectors" >> "$new_table"

boot_files="$tmp_dir/boot-files"
mkdir -p "$boot_files/extlinux"
cp "$source_files/Image" "$boot_files/Image"
cp "$legacy_output/legacy-boot/rk3566-stage1-clean.dtb" "$boot_files/"
cp "$legacy_output/legacy-boot/$default_config" "$boot_files/extlinux/extlinux.conf"
cp "$legacy_output/legacy-boot/extlinux-legacy.conf" "$boot_files/extlinux/"
# Keep both mainline panel variants and the legacy fallback available.
cp "$legacy_output/legacy-boot/Image-mainline" "$boot_files/"
cp "$legacy_output/legacy-boot/initrd-mainline.img" "$boot_files/"
cp "$legacy_output/legacy-boot/rg353v-mainline.dtb" "$boot_files/"
cp "$legacy_output/legacy-boot/rg353v-mainline-v2.dtb" "$boot_files/"
cp "$legacy_output/legacy-boot/extlinux-mainline.conf" "$boot_files/extlinux/"
cp "$legacy_output/legacy-boot/extlinux-mainline-v2.conf" "$boot_files/extlinux/"

boot_img="$tmp_dir/boot.fat"
truncate -s "$((boot_size * sector_size))" "$boot_img"
mkfs.vfat -F 32 -n BOOT "$boot_img"
mcopy -i "$boot_img" -s "$boot_files/"* ::/
fsck.vfat -n "$boot_img"

# Leave space after the root partition for the backup GPT and round the whole
# image to a MiB boundary for the macOS flasher.
disk_img="$tmp_dir/$image_name"
root_end_bytes=$(((root_start + root_sectors) * sector_size))
image_bytes=$((((root_end_bytes + mib - 1) / mib + 16) * mib))
truncate -s "$image_bytes" "$disk_img"
sfdisk "$disk_img" < "$new_table"

# Preserve the donor TPL/SPL, trust/U-Boot and optional resources, but never
# copy the donor's primary or backup GPT metadata into the new GPT.
loader_sectors=$((boot_start - loader_start))
loader_bytes="$tmp_dir/loader-region.bin"
dd if="$donor" of="$loader_bytes" bs=512 skip="$loader_start" count="$loader_sectors" status=none
dd if="$loader_bytes" of="$disk_img" bs=512 seek="$loader_start" conv=notrunc status=none
dd if="$boot_img" of="$disk_img" bs=4M oflag=seek_bytes \
    seek="$((boot_start * sector_size))" conv=notrunc,sparse status=none
dd if="$root_img" of="$disk_img" bs=4M oflag=seek_bytes \
    seek="$((root_start * sector_size))" conv=notrunc,sparse status=none

# Verify GPT structure and descriptors after writing the raw loader region.
sfdisk --verify "$disk_img"
sfdisk --json "$disk_img" > "$tmp_dir/output-gpt.json"
python3 - "$donor_table" "$tmp_dir/output-gpt.json" "$root_partuuid" "$root_sectors" <<'PY'
import json
import sys

source_path, image_path, root_uuid, root_size = sys.argv[1:]
with open(source_path) as source:
    old = json.load(source)["partitiontable"]["partitions"]
with open(image_path) as image:
    new = json.load(image)["partitiontable"]["partitions"]

fields = ("start", "size", "type", "uuid", "name", "attrs")
if len(new) != 4:
    sys.exit("Unexpected partition count in the new stock-compatible image.")
for index, (before, after) in enumerate(zip(old[:3], new[:3]), start=1):
    if any(before.get(field) != after.get(field) for field in fields):
        sys.exit(f"Donor partition {index} metadata was not preserved.")
if (new[3]["uuid"].lower() != root_uuid or new[3]["size"] != int(root_size)
        or any(old[3].get(field) != new[3].get(field)
               for field in ("start", "type", "name", "attrs"))):
    sys.exit("Incorrect Debian root partition metadata.")
PY

dd if="$disk_img" bs=512 skip="$loader_start" count="$loader_sectors" status=none | cmp "$loader_bytes" -
dd if="$disk_img" bs=4M iflag=skip_bytes,count_bytes \
    skip="$((boot_start * sector_size))" count="$((boot_size * sector_size))" status=none | cmp "$boot_img" -
dd if="$disk_img" bs=4M iflag=skip_bytes,count_bytes \
    skip="$((root_start * sector_size))" count="$root_bytes" status=none | cmp "$root_img" -

cp --sparse=always "$disk_img" "$output_tmp"
mv "$output_tmp" "$output_dir/$image_name"
(cd "$output_dir" && sha256sum "$image_name" > "$image_name.sha256")
echo "Stock-compatible image ready: $output_dir/$image_name"
