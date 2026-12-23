#!/usr/bin/env bash
set -euo pipefail

# Build a complete SD image with the ArkOS-compatible vendor bootloader and
# our mainline kernel and Debian rootfs. The donor is read only; no block
# devices are accessed.
donor=${ARKOS_IMAGE:?Set ARKOS_IMAGE to an extracted RG353V ArkOS .img file}
build_dir=${BUILD_DIR:-/work/build}
output_dir=${OUTPUT_DIR:-/output}
image_name=${IMAGE_NAME:-rg353v-portable-minimal.img}
if [[ ! "$image_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.img$ ]]; then
    echo "Invalid image filename: $image_name" >&2
    exit 1
fi
boot_profile=${BOOT_PROFILE:-mainline-v2}
case "$boot_profile" in
    mainline-v1|mainline-v2) default_config=extlinux-$boot_profile.conf ;;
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
rootfs=${ROOTFS_DIR:-$build_dir/rootfs}
if [[ ! -d "$rootfs" ]]; then
    echo "Missing root filesystem directory: $rootfs" >&2
    exit 1
fi
rootfs=$(realpath "$rootfs")
kernel_dtb="$rootfs/boot/dtbs/rockchip/rk3566-anbernic-rg353v.dtb"
if [[ "$donor" == "$output_dir/$image_name" ]]; then
    echo 'The donor must be different from the output image.' >&2
    exit 1
fi
for path in "$rootfs/boot/Image" "$rootfs/boot/initrd.img" "$kernel_dtb"; do
    if [[ ! -s "$path" ]]; then
        echo "Missing required mainline boot artifact: $path" >&2
        exit 1
    fi
done

tmp_dir=$(mktemp -d "$build_dir/stock-compatible.XXXXXX")
output_tmp=$(mktemp "$output_dir/.$image_name.XXXXXX")
trap 'rm -rf -- "$tmp_dir"; rm -f -- "$output_tmp"' EXIT

donor_table="$tmp_dir/donor-gpt.json"
new_table="$tmp_dir/new-gpt.txt"
sfdisk --json "$donor" > "$donor_table"

# Preserve the loader partition descriptors and boot partition geometry.
# P4 keeps its starting sector and type/name and receives a new Debian
# filesystem and partition UUID.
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

# Extract the donor board DTB for its tested PWM brightness table. This keeps
# mtools away from the original donor and works without mounting anything.
source_boot="$tmp_dir/source-boot.fat"
dd if="$donor" of="$source_boot" bs=512 skip="$boot_start" count="$boot_size" status=none
donor_dtb="$tmp_dir/rk3566-OC.dtb"
mcopy -i "$source_boot" ::/rk3566-OC.dtb "$donor_dtb"

model=$(fdtget "$donor_dtb" / model)
if [[ "$model" != *RG353V* ]]; then
    echo "Donor device tree is not an RG353V board: $model" >&2
    exit 1
fi

root_img="$tmp_dir/root.ext4"
root_uuid=$(uuidgen)
truncate -s 2784M "$root_img"
mkfs.ext4 -F -L rootfs -U "$root_uuid" -m 0 -d "$rootfs" "$root_img"

# Keep the generic rootfs unchanged while giving each assembled filesystem
# its own unambiguous root identity, even with both SD and eMMC present.
fstab="$tmp_dir/fstab"
awk -v source="UUID=$root_uuid" '
    $1 !~ /^#/ && $2 == "/" { $1 = source; roots++ }
    { print }
    END { if (roots != 1) exit 1 }
' "$rootfs/etc/fstab" > "$fstab"
debugfs -w -R 'rm /etc/fstab' "$root_img"
debugfs -w -R "write \"$fstab\" /etc/fstab" "$root_img"
debugfs -R 'cat /etc/fstab' "$root_img" > "$tmp_dir/fstab-readback"
cmp "$fstab" "$tmp_dir/fstab-readback"
e2fsck -fn "$root_img"
root_bytes=$(stat -c %s "$root_img")
if (( root_bytes == 0 || root_bytes % sector_size != 0 )); then
    echo 'Debian root filesystem image is not sector aligned.' >&2
    exit 1
fi
root_sectors=$((root_bytes / sector_size))
printf ', size=%s\n' "$root_sectors" >> "$new_table"

boot_files="$tmp_dir/boot-files"
mkdir -p "$boot_files/extlinux"
cp "$rootfs/boot/Image" "$boot_files/Image"
cp -L "$rootfs/boot/initrd.img" "$boot_files/initrd.img"
cp "$kernel_dtb" "$boot_files/rg353v-mainline-v1.dtb"

# The upstream RG353V DTB defaults to the V1 NV3051D panel. Build a V2
# ST7703 variant with the same LCD supply, as in the upstream RG353PS DTB.
mainline_v2_dtb="$boot_files/rg353v-mainline-v2.dtb"
panel=/dsi@fe060000/panel@0
cp "$kernel_dtb" "$mainline_v2_dtb"
panel_supply=$(fdtget -t x "$mainline_v2_dtb" "$panel" vdd-supply)
fdtput -t s "$mainline_v2_dtb" "$panel" compatible anbernic,rg353v-panel-v2
fdtput -t x "$mainline_v2_dtb" "$panel" vcc-supply "$panel_supply"
fdtput -t x "$mainline_v2_dtb" "$panel" iovcc-supply "$panel_supply"
fdtput -d "$mainline_v2_dtb" "$panel" vdd-supply

# Use the tested vendor PWM brightness curve on the V2 panel.
vendor_brightness_levels=$(fdtget -t u "$donor_dtb" /backlight brightness-levels)
read -r -a brightness_levels <<< "$vendor_brightness_levels"
default_brightness=$(fdtget -t u "$donor_dtb" /backlight default-brightness-level)
fdtput -t u "$mainline_v2_dtb" /backlight brightness-levels "${brightness_levels[@]}"
fdtput -t u "$mainline_v2_dtb" /backlight default-brightness-level "$default_brightness"

cat > "$boot_files/extlinux/extlinux-mainline-v1.conf" <<EOF
LABEL Debian
  LINUX /Image
  INITRD /initrd.img
  FDT /rg353v-mainline-v1.dtb
  APPEND root=PARTUUID=$root_partuuid rootfstype=ext4 rootwait rw console=ttyS2,1500000n8 console=tty0 consoleblank=0 loglevel=7 logo.nologo systemd.show_status=1
EOF

cat > "$boot_files/extlinux/extlinux-mainline-v2.conf" <<EOF
LABEL Debian
  LINUX /Image
  INITRD /initrd.img
  FDT /rg353v-mainline-v2.dtb
  APPEND root=PARTUUID=$root_partuuid rootfstype=ext4 rootwait rw console=ttyS2,1500000n8 console=tty0 consoleblank=0 quiet loglevel=3 logo.nologo systemd.show_status=false systemd.restore_state=0
EOF
cp "$boot_files/extlinux/$default_config" "$boot_files/extlinux/extlinux.conf"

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

# Preserve the donor bootloader and resource region without overwriting GPT metadata.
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
