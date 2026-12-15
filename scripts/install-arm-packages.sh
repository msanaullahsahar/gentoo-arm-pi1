#!/usr/bin/env bash
# Execute ARMv6 Portage under binfmt_misc QEMU, using target Stage 3.
set -Eeuo pipefail
ROOT=${1:?root filesystem required}
# QEMU registration is on the host; /proc/sys/fs/binfmt_misc may not be
# mounted inside Docker. Test execution directly instead.
# Ensure the ARMv6 binary actually executes before mounting virtual filesystems.
chroot "$ROOT" /bin/bash -c 'echo "ARMv6 chroot execution OK"' || { echo "QEMU ARM binfmt execution failed" >&2; exit 1; }
mkdir -p "$ROOT/etc/portage/package.use" "$ROOT/var/cache/distfiles" "$ROOT/var/cache/binpkgs" "$ROOT/run" "$ROOT/dev/pts"
cat > "$ROOT/etc/portage/package.use/rpi-wifi" <<'USE'
# Minimal WPA2-Personal support for Raspberry Pi ARMv6
# Disable mesh because it requires AP support.
net-wireless/wpa_supplicant -gui -smartcard -wps -ap -p2p -mesh
USE
# Preserve the existing Stage 3's ABI/profile and build conservatively.
cat >> "$ROOT/etc/portage/make.conf" <<'MAKE'
MAKEOPTS="-j2 -l2"
FEATURES="buildpkg"
MAKE
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"
mount -t proc proc "$ROOT/proc"
mount --rbind /sys "$ROOT/sys"
mount --make-rslave "$ROOT/sys"
mount --rbind /dev "$ROOT/dev"
mount --make-rslave "$ROOT/dev"
mount --bind /run "$ROOT/run"
mount --make-slave "$ROOT/run"
# Repository snapshot is already extracted by build-image.sh.
# No network sync is needed; emerge downloads missing distfiles itself.
chroot "$ROOT" /bin/bash -e -c '
  source /etc/profile
  emerge --verbose --quiet-build --buildpkg --oneshot \
    net-wireless/wpa_supplicant net-wireless/iw
  command -v wpa_supplicant
  command -v wpa_passphrase
  command -v dhcpcd
'
# OpenRC's default runlevel is assembled at boot; enable the service now,
# rather than trying to add it after boot runlevel dependency resolution.
if [[ -x "$ROOT/etc/init.d/wpa_supplicant" ]]; then
  mkdir -p "$ROOT/etc/runlevels/default"
  ln -sfn /etc/init.d/wpa_supplicant "$ROOT/etc/runlevels/default/wpa_supplicant"
fi
# All mounts are released by build-image.sh, even on failure.
