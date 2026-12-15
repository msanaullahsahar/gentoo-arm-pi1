#!/usr/bin/env bash
# Configure first-boot provisioning in a mounted Gentoo ARMv6 root filesystem.
# Usage: bash scripts/configure-firstboot.sh /path/to/rootfs
set -Eeuo pipefail
ROOT=${1:?root filesystem required}
[[ -d "$ROOT/etc" ]] || { echo "Invalid root filesystem: $ROOT" >&2; exit 1; }

mkdir -p "$ROOT/usr/local/sbin" "$ROOT/etc/init.d" \
  "$ROOT/etc/runlevels/boot" "$ROOT/etc/runlevels/default" \
  "$ROOT/etc/conf.d" "$ROOT/etc/wpa_supplicant"

# Configure OpenRC on the TARGET filesystem, not on the build host.
# This file must exist before OpenRC starts wpa_supplicant on first boot.
cat > "$ROOT/etc/conf.d/wpa_supplicant" <<'WPA_SERVICE_CONFIG'
wpa_supplicant_args="-B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf"
WPA_SERVICE_CONFIG
chmod 0644 "$ROOT/etc/conf.d/wpa_supplicant"

cat > "$ROOT/usr/local/sbin/rpi-firstboot" <<'FIRSTBOOT_SCRIPT'
#!/bin/sh
# Runs in the target Gentoo system at OpenRC boot runlevel.
# Reads optional root-password.sha512 and wifi.conf from FAT /boot.
set -u
log() { printf 'rpi-firstboot: %s\n' "$*"; }

if [ -s /boot/root-password.sha512 ]; then
    hash=$(head -n 1 /boot/root-password.sha512 | tr -d '\r\n')
    case "$hash" in
        \$6\$*)
            if usermod -p "$hash" root; then
                rm -f /boot/root-password.sha512
                log 'Root password installed'
            else
                log 'ERROR: Could not install root password'
            fi
            ;;
        *) log 'ERROR: Invalid root password hash (expected SHA512-crypt $6$...)' ;;
    esac
fi

# An existing nonempty configuration is preserved unless the user explicitly
# supplies a new /boot/wifi.conf.
if [ ! -f /boot/wifi.conf ]; then
    exit 0
fi

if ! command -v wpa_passphrase >/dev/null 2>&1; then
    log 'ERROR: wpa_passphrase is missing; keeping wifi.conf for retry'
    exit 0
fi

# Treat wifi.conf as data, never source it as a shell script.
# Supports plain SSID= and PSK= lines; password may contain '='.
ssid=$(sed -n 's/^SSID=//p' /boot/wifi.conf | head -n 1)
psk=$(sed -n 's/^PSK=//p' /boot/wifi.conf | head -n 1)
if [ -z "$ssid" ] || [ "${#psk}" -lt 8 ] || [ "${#psk}" -gt 63 ]; then
    log 'ERROR: SSID must be nonempty and WPA2 passphrase 8-63 characters; keeping wifi.conf'
    exit 0
fi

mkdir -p /etc/wpa_supplicant
umask 077
# Write atomically; do not truncate an existing working configuration on failure.
tmp=$(mktemp /etc/wpa_supplicant/.wpa_supplicant.conf.XXXXXX) || exit 1
if printf '%s\n' "$psk" | wpa_passphrase "$ssid" > "$tmp"; then
    # wpa_passphrase emits a commented plaintext #psk line. Remove it.
    sed -i '/^[[:space:]]*#psk=/d' "$tmp"
    if [ -s "$tmp" ] && grep -q '^[[:space:]]*psk=' "$tmp"; then
        chmod 0600 "$tmp"
        mv -f "$tmp" /etc/wpa_supplicant/wpa_supplicant.conf
        # The service configuration was preinstalled at image-build time.
        # OpenRC starts wpa_supplicant in the default runlevel after this
        # boot-runlevel service completes. Do not launch a second process.
        if rm -f /boot/wifi.conf; then
            log 'Wi-Fi configuration installed; plaintext boot file removed'
        else
            log 'WARNING: Could not remove plaintext /boot/wifi.conf'
        fi
    else
        rm -f "$tmp"
        log 'ERROR: Generated Wi-Fi configuration invalid; keeping wifi.conf'
    fi
else
    rm -f "$tmp"
    log 'ERROR: wpa_passphrase failed; keeping wifi.conf'
fi
FIRSTBOOT_SCRIPT
chmod 0755 "$ROOT/usr/local/sbin/rpi-firstboot"

cat > "$ROOT/etc/init.d/rpi-firstboot" <<'OPENRC_SERVICE'
#!/sbin/openrc-run
description="Provision root password and Wi-Fi from FAT boot partition"
depend() {
    need localmount
    before wpa_supplicant
}
start() {
    ebegin "Raspberry Pi first-boot provisioning"
    /usr/local/sbin/rpi-firstboot
    eend $?
}
OPENRC_SERVICE
chmod 0755 "$ROOT/etc/init.d/rpi-firstboot"
ln -sfn /etc/init.d/rpi-firstboot "$ROOT/etc/runlevels/boot/rpi-firstboot"

# The QEMU Portage step installs wpa_supplicant later in the build.
# Enable its OpenRC service after installation if it exists; otherwise the
# install-arm-packages.sh script should enable it when emerge completes.
if [[ -x "$ROOT/etc/init.d/wpa_supplicant" ]]; then
    ln -sfn /etc/init.d/wpa_supplicant "$ROOT/etc/runlevels/default/wpa_supplicant"
fi

echo 'First-boot provisioning configured for wlan0 (net.ifnames=0).'
