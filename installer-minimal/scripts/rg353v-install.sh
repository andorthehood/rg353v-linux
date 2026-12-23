#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

payload_dir=/opt/rg353v-installer
mib=1048576
sector_size=512
uuid_pattern='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'

fail() {
    echo "Error: $*" >&2
    exit 1
}

check_only=false
console_mode=false
case $# in
    0) ;;
    1)
        case $1 in
            --check) check_only=true ;;
            --console) console_mode=true ;;
            *) fail 'Usage: sudo rg353v-install [--check|--console]' ;;
        esac ;;
    *) fail 'Usage: sudo rg353v-install [--check|--console]' ;;
esac
[[ $EUID == 0 ]] || fail 'Run this installer with sudo.'

# Serialize installations and keep preflight checks out of an active write.
# Descriptor 9 stays open until the script exits, including the final sync.
exec 9>>/run/lock/rg353v-install.lock
if [[ $check_only == true ]]; then
    flock -n -s 9 || fail 'An installation is already in progress.'
else
    flock -n -x 9 || fail 'An installation or preflight check is already in progress.'
fi

# Require a real RG353V and the dedicated SD installation environment.
model=$(tr -d '\0' < /proc/device-tree/model)
compatible=$(tr '\0' '\n' < /proc/device-tree/compatible)
grep -Fxq anbernic,rg353v <<< "$compatible" || fail "Unsupported device: $model"
source_partition=$(readlink -f "$(findmnt -rn -o SOURCE /)")
[[ $source_partition =~ ^/dev/mmcblk[0-9]+p4$ ]] || fail 'The installer root must be on the SD card.'
source_disk=${source_partition%p4}
source_sys=/sys/class/block/${source_disk##*/}
[[ $(< "$source_sys/device/type") == SD ]] || fail 'The installer root is not on an SD card.'

# Only consider whole MMC user-area devices; their boot/RPMB devices do
# not have a name of this form. Refuse an ambiguous target.
targets=()
for path in /sys/class/block/mmcblk*; do
    name=${path##*/}
    if [[ $name =~ ^mmcblk[0-9]+$ && -r $path/device/type && $(< "$path/device/type") == MMC ]]; then
        targets+=("/dev/$name")
    fi
done
(( ${#targets[@]} == 1 )) || fail 'Expected exactly one internal eMMC user-area device.'
target=${targets[0]}
target_name=${target##*/}
target_sys=/sys/class/block/$target_name
target_root=${target}p4
[[ $target != "$source_disk" && -b $target ]] || fail 'The internal eMMC is not a separate block device.'

check_power() {
    local battery_file=/sys/class/power_supply/rk817-battery/capacity
    local charger_file=/sys/class/power_supply/rk817-charger/online
    local charger_online=0

    [[ -r $battery_file ]] || fail 'Could not read the battery charge level.'
    battery=$(< "$battery_file")
    [[ $battery =~ ^[0-9]+$ ]] && (( battery <= 100 )) || fail 'Invalid battery charge reading.'

    if [[ -r $charger_file ]]; then
        charger_online=$(< "$charger_file")
    fi
    charger_connected=false
    if [[ $charger_online =~ ^[0-9]+$ ]] && (( charger_online > 0 )); then
        charger_connected=true
    fi
    if (( battery < 60 )) && [[ $charger_connected == false ]]; then
        fail "Battery is $battery%. Connect the DC charger or charge to at least 60%."
    fi
}

check_target() {
    [[ $(< "$target_sys/device/type") == MMC && $(< "$target_sys/removable") == 0 ]] ||
        fail 'The target is not internal eMMC.'
    [[ $(blockdev --getro "$target") == 0 ]] || fail 'The target is read-only.'
    [[ $(blockdev --getss "$target") == "$sector_size" ]] || fail 'The target does not have 512-byte logical sectors.'
    target_bytes=$(blockdev --getsize64 "$target")
    (( target_bytes >= image_bytes && target_bytes % sector_size == 0 )) || fail 'The target cannot fit the image.'

    # Verify the eMMC is not configured to boot from a separate hardware
    # boot partition. The vendor image only supplies the user-area loader.
    card_name=$(basename "$(readlink -f "$target_sys/device")")
    ext_csd_path=/sys/kernel/debug/${card_name%%:*}/$card_name/ext_csd
    [[ -r $ext_csd_path ]] && ext_csd=$(tr -d '[:space:]' < "$ext_csd_path") &&
        [[ ${#ext_csd} == 1024 && $ext_csd =~ ^[[:xdigit:]]+$ ]] ||
        fail 'Could not verify the eMMC boot partition configuration.'
    boot_config=${ext_csd:358:2}
    boot_selection=$(( (16#$boot_config >> 3) & 7 ))
    [[ $boot_selection == 0 || $boot_selection == 7 ]] ||
        fail 'The eMMC is configured to boot from a hardware boot partition.'

    for path in "$target_sys" "$target_sys"/"$target_name"p*; do
        [[ -f $path/dev ]] || continue
        device_id=$(< "$path/dev")
        if awk -v device="$device_id" '$3 == device { found=1 } END { exit !found }' /proc/self/mountinfo; then
            fail "$target or one of its partitions is mounted."
        fi
        if compgen -G "$path/holders/*" >/dev/null; then
            fail "$target or one of its partitions is in use by another block device."
        fi
    done
    while read -r swap_device _; do
        [[ $swap_device == /dev/* ]] || continue
        swap_device=$(readlink -f "$swap_device")
        if [[ $swap_device == "$target" || $swap_device == "$target"p* ]]; then
            fail "$target or one of its partitions is in use as swap."
        fi
    done < /proc/swaps

    check_power
}

# Validate the exact payload files and manifest before touching the eMMC.
cd "$payload_dir"
for file in head.bin body.img.xz payload.info SHA256SUMS; do
    [[ -f $file && -r $file ]] || fail "Missing payload file: $file"
done
manifest_files=$(awk '{ print $2 }' SHA256SUMS | sort)
[[ $manifest_files == $'body.img.xz\nhead.bin\npayload.info' ]] || fail 'Unexpected payload checksum manifest.'
sha256sum --strict -c SHA256SUMS
head_sha=$(sha256sum head.bin)
head_sha=${head_sha%% *}
mapfile -t image_info < payload.info
(( ${#image_info[@]} == 4 )) || fail 'Invalid payload metadata.'
image_bytes=${image_info[0]}
body_sha=${image_info[1],,}
root_partuuid=${image_info[2],,}
root_uuid=${image_info[3],,}
[[ $image_bytes =~ ^[1-9][0-9]{6,11}$ ]] || fail 'Invalid image size.'
[[ $body_sha =~ ^[[:xdigit:]]{64}$ && $root_partuuid =~ $uuid_pattern && $root_uuid =~ $uuid_pattern ]] ||
    fail 'Invalid payload digest or filesystem identifiers.'
(( image_bytes >= 2 * mib && image_bytes % mib == 0 )) || fail 'Image size is not MiB aligned.'
[[ $(stat -c %s head.bin) == "$mib" ]] || fail 'The payload head is not one MiB.'
body_bytes=$((image_bytes - mib))
body_blocks=$((body_bytes / mib))
declared_body_bytes=$(xz --robot --list body.img.xz | awk -F '\t' '$1 == "totals" { print $5 }')
[[ $declared_body_bytes == "$body_bytes" ]] || fail 'The uncompressed body size is incorrect.'
source_partuuid=$(lsblk -dnro PARTUUID "$source_partition")
source_uuid=$(blkid -p -s UUID -o value "$source_partition")
[[ $source_partuuid =~ $uuid_pattern && $source_uuid =~ $uuid_pattern ]] || fail 'Invalid installer root identifiers.'
[[ ${source_partuuid,,} != "$root_partuuid" && ${source_uuid,,} != "$root_uuid" ]] ||
    fail 'The installer SD and payload have duplicate root identifiers.'

check_target
echo 'Validating the uncompressed payload.'
actual_body_sha=$(xz -dc body.img.xz | sha256sum)
[[ ${actual_body_sha%% *} == "$body_sha" ]] || fail 'The uncompressed body checksum does not match.'

printf 'Device: %s\nInstaller SD: %s\nInternal eMMC: %s (%s bytes)\nBattery: %s%%\nImage: %s bytes\n' \
    "$model" "$source_disk" "$target" "$target_bytes" "$battery" "$image_bytes"
if [[ $charger_connected == true ]]; then
    echo 'External power detected.'
else
    echo 'Running on battery power.'
fi
if [[ $check_only == true ]]; then
    echo 'All preflight checks passed.'
    exit 0
fi

[[ -t 0 && -t 1 ]] || fail 'Installation requires an interactive terminal.'
if [[ $console_mode == true ]]; then
    printf '\033[2J\033[HRG353V Linux Installer\n\n'
    echo 'Installing will erase Android and all data on the internal storage.'
    if [[ $charger_connected == true ]]; then
        echo 'Keep the charger connected throughout installation.'
    fi
    echo 'Press START to confirm installation.'
    /usr/local/libexec/rg353v-wait-for-start || fail 'Installation cancelled or START input unavailable.'
else
    echo "This will erase the Android installation and all data on $target."
    read -r -p 'Type ERASE ANDROID to proceed: ' confirmation
    [[ $confirmation == 'ERASE ANDROID' ]] || fail 'Installation cancelled.'
fi
check_target
sha256sum --strict -c SHA256SUMS

# During the write, prevent an ordinary power-button shutdown and ignore
# terminal interrupt signals. The inhibitor reports readiness only after
# logind has granted the lock, and exits when our pipe closes.
trap '' INT QUIT
coproc POWER_GUARD {
    exec systemd-inhibit --what=handle-power-key:shutdown:sleep --mode=block \
        --who='RG353V installer' --why='Writing the internal eMMC' \
        sh -c 'printf "ready\n"; cat >/dev/null'
}
guard_pid=${POWER_GUARD_PID:-}
guard_input=${POWER_GUARD[1]:-}
guard_output=${POWER_GUARD[0]:-}
release_power_guard() {
    if [[ -n $guard_input ]]; then
        exec {guard_input}>&-
    fi
    if [[ -n $guard_pid ]]; then
        for _ in {1..20}; do
            if ! kill -0 "$guard_pid" 2>/dev/null; then
                wait "$guard_pid" 2>/dev/null || true
                return
            fi
            sleep 0.1
        done
        kill "$guard_pid" 2>/dev/null || true
    fi
}
trap release_power_guard EXIT
if [[ -z $guard_output ]] || ! read -r -t 10 guard_ready <&"$guard_output" || [[ $guard_ready != ready ]]; then
    fail 'Could not inhibit shutdown. No installation writes have been made.'
fi
check_power

# Remove both old GPT headers before copying the verified image body.
# Its primary GPT and first-stage loader are published only after readback.
echo "Writing Debian to $target. Do not power off the device."
dd if=/dev/zero of="$target" bs=512 count=2048 seek=$((target_bytes / sector_size - 2048)) conv=notrunc,fsync status=none
dd if=/dev/zero of="$target" bs=1M count=1 conv=notrunc,fsync status=none
xz -dc body.img.xz | dd of="$target" bs=1M seek=1 count="$body_blocks" iflag=fullblock conv=notrunc,fsync status=progress

echo 'Verifying the written image body.'
written_body_sha=$(dd if="$target" bs=1M skip=1 count="$body_blocks" iflag=fullblock status=progress | sha256sum)
[[ ${written_body_sha%% *} == "$body_sha" ]] || fail 'The eMMC image body checksum does not match.'

current_head_sha=$(sha256sum head.bin)
[[ ${current_head_sha%% *} == "$head_sha" ]] || fail 'The payload head changed during installation.'
dd if=head.bin of="$target" bs=1M count=1 conv=notrunc,fsync status=none
written_head_sha=$(dd if="$target" bs=1M count=1 iflag=fullblock status=none | sha256sum)
[[ ${written_head_sha%% *} == "$head_sha" ]] || fail 'The eMMC image head checksum does not match.'

# The image is smaller than the eMMC. Move the GPT backup header to the
# physical end, then fill the remaining usable area with partition 4.
echo 'Extending the Debian root partition to use the internal storage.'
sfdisk --lock=yes --relocate gpt-bak-std "$target"
blockdev --rereadpt "$target"
udevadm settle
[[ -b $target_root ]] || fail 'The new root partition did not appear.'
partition_layout() {
    local table=$1
    awk -v root="$target_root" '/^\/dev\// {
        if ($1 == root) sub(/size=[[:space:]]*[0-9]+,[[:space:]]*/, "")
        print
    }' <<< "$table"
}
before_table=$(sfdisk --dump "$target")
before_layout=$(partition_layout "$before_table")
[[ $(wc -l <<< "$before_layout") == 4 ]] || fail 'The new disk does not have four partitions.'
partuuid=$(sfdisk --part-uuid "$target" 4)
filesystem_uuid=$(blkid -p -s UUID -o value "$target_root")
[[ ${partuuid,,} == "$root_partuuid" && ${filesystem_uuid,,} == "$root_uuid" ]] ||
    fail 'The new root partition identifiers do not match the payload.'

last_lba=$(awk '$1 == "last-lba:" { print $2 }' <<< "$before_table")
root_start=$(< "/sys/class/block/${target_root##*/}/start")
expanded_sectors=$((last_lba - root_start + 1))
printf 'size=%s\n' "$expanded_sectors" | sfdisk --lock=yes --wipe never --wipe-partitions never -N 4 "$target"
blockdev --rereadpt "$target"
udevadm settle
sfdisk --verify "$target"
after_table=$(sfdisk --dump "$target")
[[ $(partition_layout "$after_table") == "$before_layout" ]] || fail 'Unexpected partition metadata change.'
last_lba=$(awk '$1 == "last-lba:" { print $2 }' <<< "$after_table")
root_start=$(< "/sys/class/block/${target_root##*/}/start")
root_sectors=$(blockdev --getsz "$target_root")
(( root_start + root_sectors - 1 == last_lba )) || fail 'The root partition did not expand to the last usable sector.'

# The image was verified unmounted. Check the ext4 filesystem, expand it,
# and verify the resulting filesystem and unchanged identifier.
fsck_status=0
e2fsck -pf "$target_root" || fsck_status=$?
(( fsck_status == 0 || fsck_status == 1 )) || fail 'The root filesystem check failed.'
resize2fs "$target_root"
e2fsck -fn "$target_root"
filesystem_uuid=$(blkid -p -s UUID -o value "$target_root")
[[ ${filesystem_uuid,,} == "$root_uuid" ]] || fail 'The root filesystem UUID changed during expansion.'
sync
release_power_guard
trap - EXIT

echo 'Installation complete and verified. Power off, remove the installer SD card, then start the RG353V.'
