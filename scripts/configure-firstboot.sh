#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=${1:?root filesystem required}
mkdir -p "$ROOT/usr/local/sbin" "$ROOT/etc/init.d" "$ROOT/etc/runlevels/boot" "$ROOT/etc/conf.d"
cat > "$ROOT/usr/local/sbin/rpi-firstboot" <<'SH'
#!/bin/sh
set -u
log() { echo "rpi-firstboot: $*"; }
if [ -s /boot/root-password.sha512 ]; then
  hash=$(head -n 1 /boot/root-password.sha512 | tr -d '\r\n')
  case "$hash" in
    \$6\$*)
      if usermod -p "$hash" root; then
        rm -f /boot/root-password.sha512
        log 'root password installed'
      else
        log 'root password installation failed'
      fi ;;
    *) log 'Invalid SHA512-crypt password hash' ;;
  esac
fi
if [ -f /boot/wifi.conf ]; then
  if ! command -v wpa_passphrase >/dev/null 2>&1; then
    log 'wpa_passphrase missing'
    exit 0
  fi
  ssid=$(sed -n 's/^SSID=//p' /boot/wifi.conf | head -n 1)
  psk=$(sed -n 's/^PSK=//p' /boot/wifi.conf | head -n 1)
  if [ -z "$ssid" ] || [ "${#psk}" -lt 8 ] || [ "${#psk}" -gt 63 ]; then
    log 'Invalid SSID or WPA2 passphrase length (8-63 required)'
    exit 0
  fi
  mkdir -p /etc/wpa_supplicant
  umask 077
  if printf '%s\n' "$psk" | wpa_passphrase "$ssid" > /etc/wpa_supplicant/wpa_supplicant.conf; then
    # Ensure OpenRC launches a single supplicant instance at default runlevel.
    mkdir -p /etc/conf.d
    cat > /etc/conf.d/wpa_supplicant <<'CONF'
wpa_supplicant_args="-B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf"
CONF
    if [ -x /etc/init.d/wpa_supplicant ]; then
      log 'Wi-Fi configured for OpenRC default runlevel'
    fi
    # Remove plaintext credentials after converting to hashed PSK.
    rm -f /boot/wifi.conf
  else
    log 'Failed to generate wpa_supplicant configuration'
  fi
fi
SH
chmod 0755 "$ROOT/usr/local/sbin/rpi-firstboot"
cat > "$ROOT/etc/init.d/rpi-firstboot" <<'SH'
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
SH
chmod 0755 "$ROOT/etc/init.d/rpi-firstboot"
ln -sfn /etc/init.d/rpi-firstboot "$ROOT/etc/runlevels/boot/rpi-firstboot"
