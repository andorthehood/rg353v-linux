FROM debian:trixie-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    bc bison build-essential ca-certificates cpio curl debootstrap debian-archive-keyring \
    device-tree-compiler dosfstools e2fsprogs fdisk file flex git kmod \
    dwarves libelf-dev libgnutls28-dev libncurses-dev libssl-dev lz4 mtools patch pkg-config \
    python3 python3-dev python3-pyelftools python3-setuptools python3-jsonschema python3-yaml \
    rsync swig u-boot-tools uuid-runtime wget xz-utils zstd \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /work
