#!/usr/bin/env bash
set -euo pipefail

# Let Ctrl+C interrupt the child preflight or input reader without stopping
# the console wrapper, which keeps the result visible and avoids auto-retry.
trap ':' INT QUIT

wait_on_screen() {
    while :; do
        sleep infinity || true
    done
}

while :; do
    printf '\033[2J\033[HRG353V Linux Installer\n\n'
    echo 'Checking installer payload and internal storage...'
    if /usr/local/sbin/rg353v-install --console; then
        printf '\033[2J\033[HRG353V Linux Installer\n\nInstallation complete and verified.\n\n'
        echo 'Press POWER to shut down.'
        echo 'When the green LED turns off, remove the installer SD card and power on.'
        wait_on_screen
    fi

    printf '\nInstallation stopped. No further writes will be attempted without confirmation.\n'
    echo 'Press START to retry the checks, or POWER to shut down.'
    if ! /usr/local/libexec/rg353v-wait-for-start; then
        echo 'START input is unavailable or cancelled. Restart with this SD card to retry.'
        wait_on_screen
    fi
done
