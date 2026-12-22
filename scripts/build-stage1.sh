#!/usr/bin/env bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_dir="$project_dir/build"
builder_image=anbernic-rg353v-builder:stage1
build_volume=anbernic-rg353v-stage1-build

mkdir -p "$output_dir"
docker build --platform linux/arm64 -t "$builder_image" "$project_dir"

# Keep the rootfs and the sources on a Linux filesystem, which supports the
# ownership and device nodes needed by debootstrap and the kernel build.
docker run --rm --platform linux/arm64 --privileged \
    --mount "type=bind,source=$project_dir/scripts,target=/work/scripts,readonly" \
    --mount "type=bind,source=$output_dir,target=/output" \
    --mount "type=volume,source=$build_volume,target=/work/build" \
    -e "JOBS=${JOBS:-6}" \
    "$builder_image" bash -ec '
        if [[ ! -s /work/build/u-boot-rockchip.bin ]]; then
            /work/scripts/build-uboot.sh
        fi
        /work/scripts/build-rootfs.sh
        /work/scripts/assemble-image.sh
    '
