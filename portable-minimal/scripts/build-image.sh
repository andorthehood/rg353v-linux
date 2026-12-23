#!/usr/bin/env bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output_dir="$project_dir/build"
builder_image=anbernic-rg353v-builder:latest
build_volume=anbernic-rg353v-linux-build

if (( $# != 1 )); then
    echo "Usage: $0 path/to/ArkOS_RG353V.img[.xz]" >&2
    exit 1
fi

donor_path=$(cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")
if [[ ! -s "$donor_path" || ! -f "$donor_path" || ! -r "$donor_path" ]]; then
    echo "ArkOS donor must be a readable image file: $donor_path" >&2
    exit 1
fi
case "$donor_path" in
    *.img) donor_format=raw ;;
    *.img.xz) donor_format=xz ;;
    *) echo "Supply an ArkOS .img or .img.xz file." >&2; exit 1 ;;
esac

docker_arguments=(
    --rm --platform linux/arm64 --privileged
    --mount "type=bind,source=$project_dir/scripts,target=/work/scripts,readonly"
    --mount "type=bind,source=$output_dir,target=/output"
    --mount "type=volume,source=$build_volume,target=/work/build"
    --mount "type=bind,source=$donor_path,target=/input/arkos-donor,readonly"
)
boot_profile=${BOOT_PROFILE:-mainline-v2}
case "$boot_profile" in
    mainline-v1|mainline-v2) ;;
    *) echo "Unknown boot profile: $boot_profile" >&2; exit 1 ;;
esac
mkdir -p "$output_dir"
docker build --platform linux/arm64 -t "$builder_image" "$project_dir"

# Keep the rootfs and the sources on a Linux filesystem, which supports the
# ownership and device nodes needed by debootstrap and the kernel build.
docker run "${docker_arguments[@]}" \
    -e "DONOR_FORMAT=$donor_format" \
    -e "BOOT_PROFILE=$boot_profile" \
    -e "JOBS=${JOBS:-6}" \
    "$builder_image" bash -ec '
        exec 9>/work/build/.build.lock
        flock -x 9
        /work/scripts/build-rootfs.sh
        export ARKOS_IMAGE=/input/arkos-donor
        if [[ "$DONOR_FORMAT" == xz ]]; then
            ARKOS_IMAGE=$(mktemp /work/build/arkos-donor.XXXXXX)
            trap '\''rm -f -- "$ARKOS_IMAGE"'\'' EXIT
            xz -dc /input/arkos-donor > "$ARKOS_IMAGE"
        fi
        /work/scripts/assemble-stock-compatible-image.sh
    '
