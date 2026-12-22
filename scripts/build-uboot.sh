#!/usr/bin/env bash
set -euo pipefail

# Build the SD-card bootloader for the RG353V and the other RGxx3 boards.
# No storage devices are accessed by this script.
build_dir=${BUILD_DIR:-/work/build}
jobs=${JOBS:-$(nproc)}
cross_compile=${CROSS_COMPILE:-aarch64-linux-gnu-}

uboot_tag=v2025.10
uboot_commit=e50b1e8715011def8aff1588081a2649a2c6cd47
uboot_config=anbernic-rgxx3-rk3566_defconfig

# The RGxx3 build instructions specify these two firmware versions. Fetch
# their historical revisions because newer rkbin commits remove old blobs.
rkbin_url=https://raw.githubusercontent.com/rockchip-linux/rkbin
bl31_commit=c52e4f30dd5b7df96435cd94d0bbfbc629617f83
ddr_commit=ddf03c1d80b33dac72a33c4f732fc5849b47ff99
bl31_name=rk3568_bl31_v1.34.elf
ddr_name=rk3568_ddr_1056MHz_v1.13.bin

mkdir -p "$build_dir"
build_dir=$(realpath "$build_dir")
cache_dir="$build_dir/cache"
mkdir -p "$cache_dir"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/rg353v-uboot.XXXXXX")
output_temp=$(mktemp "$build_dir/.u-boot-rockchip.bin.XXXXXX")
trap 'rm -rf -- "$work_dir"; rm -f -- "$output_temp"' EXIT

fetch_firmware() {
    local url=$1
    local destination=$2
    local checksum=$3
    local temporary="$work_dir/$(basename "$destination")"

    if printf '%s  %s\n' "$checksum" "$destination" | sha256sum --check --status; then
        return
    fi

    curl --fail --location --retry 3 --output "$temporary" "$url"
    printf '%s  %s\n' "$checksum" "$temporary" | sha256sum --check
    install -m 0644 "$temporary" "$destination"
}

fetch_firmware "$rkbin_url/$bl31_commit/bin/rk35/$bl31_name" \
    "$cache_dir/$bl31_name" 04de44722d53baf276bbe0c75fff59da70b0581d0f23d8e292eb79f5e2b16eca
fetch_firmware "$rkbin_url/$ddr_commit/bin/rk35/$ddr_name" \
    "$cache_dir/$ddr_name" 6f165b37640eb876b5f41297bcce6451eb8a86fa56649633d4aca76047136a36

git -c advice.detachedHead=false clone --depth 1 --branch "$uboot_tag" \
    https://github.com/u-boot/u-boot.git "$work_dir/u-boot"
actual_commit=$(git -C "$work_dir/u-boot" rev-parse HEAD)
if [[ "$actual_commit" != "$uboot_commit" ]]; then
    echo "Unexpected U-Boot commit: $actual_commit" >&2
    exit 1
fi

export CROSS_COMPILE="$cross_compile"
export BL31="$cache_dir/$bl31_name"
export ROCKCHIP_TPL="$cache_dir/$ddr_name"

make -C "$work_dir/u-boot" "$uboot_config"
make -C "$work_dir/u-boot" -j"$jobs"

# Combined BootROM/TPL/SPL + U-Boot FIT image, intended for SD offset 32 KiB.
test -s "$work_dir/u-boot/u-boot-rockchip.bin"
install -m 0644 "$work_dir/u-boot/u-boot-rockchip.bin" "$output_temp"
mv -f "$output_temp" "$build_dir/u-boot-rockchip.bin"
printf 'Built %s\n' "$build_dir/u-boot-rockchip.bin"
