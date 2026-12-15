#!/usr/bin/env bash
# Gentoo ARMv6 OpenRC image for Raspberry Pi 1 B+ and Zero W.
# Run as root inside the project's privileged Docker builder, from /work.
set -Eeuo pipefail
export LC_ALL=C
cd /work
ROOT_DIR=/work
OUT="$ROOT_DIR/output"
mkdir -p "$OUT"
WORK=$(mktemp -d /tmp/gentoo-rpi.XXXXXXXX)
ROOT="$WORK/root"
BOOT_LOOP=""
ROOT_LOOP=""
IMAGE="$OUT/Gentoo-RaspberryPi-ARMv6-OpenRC.img"
STAGE_BASE="${STAGE_BASE:-https://distfiles.gentoo.org/releases/arm/autobuilds}"
STAGE_FALLBACK='20261209T233046Z/stage3-armv6j_hardfp-openrc-20261209T233046Z.tar.xz'
STAGE_OVERRIDE="${STAGE_OVERRIDE:-}"
IMAGE_SIZE_MB="${IMAGE_SIZE_MB:-6144}"
cleanup() {
  rc=$?
  trap - EXIT
  set +e
  for m in run dev/pts dev sys proc; do
    if mountpoint -q "$ROOT/$m"; then umount -R "$ROOT/$m"; fi
  done
  if mountpoint -q "$ROOT/boot"; then umount "$ROOT/boot"; fi
  if mountpoint -q "$ROOT"; then umount "$ROOT"; fi
  if [[ -n "$BOOT_LOOP" ]]; then losetup -d "$BOOT_LOOP"; fi
  if [[ -n "$ROOT_LOOP" ]]; then losetup -d "$ROOT_LOOP"; fi
  rm -rf "$WORK"
  exit "$rc"
}
trap cleanup EXIT
trap 'echo "ERROR at line $LINENO: $BASH_COMMAND" >&2' ERR
[[ $EUID -eq 0 ]] || { echo 'Run as root (privileged container)' >&2; exit 1; }
[[ "$IMAGE_SIZE_MB" =~ ^[0-9]+$ ]] && (( IMAGE_SIZE_MB >= 2048 )) || { echo 'IMAGE_SIZE_MB must be >=2048' >&2; exit 1; }
mkdir -p "$ROOT" "$WORK/downloads"

# Index entries contain timestamped directories. If the index is unavailable,
# use the exact known-good path supplied for this project.
if [[ -n "$STAGE_OVERRIDE" ]]; then
  STAGE="$STAGE_OVERRIDE"
else
  if curl -fLsS --retry 3 "$STAGE_BASE/latest-stage3-armv6j_hardfp-openrc.txt" -o "$WORK/downloads/latest.txt"; then
    STAGE=$(awk '$1 !~ /^#/ && $1 ~ /(^|\/)stage3-armv6j_hardfp-openrc[^/]*\.tar\.xz$/ {print $1; exit}' "$WORK/downloads/latest.txt")
  else
    STAGE=""
  fi
  if [[ -z "$STAGE" ]]; then
    echo "WARNING: no valid Stage 3 entry; falling back to $STAGE_FALLBACK" >&2
    STAGE="$STAGE_FALLBACK"
  fi
fi
[[ "$STAGE" =~ ^[A-Za-z0-9_./-]+$ && "$STAGE" != /* && "$STAGE" != *..* && "$STAGE" == *stage3-armv6j_hardfp-openrc*.tar.xz ]] || {
  echo "Invalid Stage 3 path: $STAGE" >&2; exit 1;
}
echo "Stage 3: $STAGE_BASE/$STAGE"
curl -fLsS --retry 3 "$STAGE_BASE/$STAGE" -o "$WORK/downloads/stage3.tar.xz"
curl -fLsS --retry 3 "$STAGE_BASE/$STAGE.DIGESTS" -o "$WORK/downloads/stage3.DIGESTS"
# Gentoo DIGESTS contains separate BLAKE2B and SHA512 sections.
# Both hashes have 128 hexadecimal characters, so identify the algorithm
# from the section heading instead of guessing from digest length.
python3 - "$WORK/downloads/stage3.DIGESTS" "$WORK/downloads/stage3.tar.xz" "${STAGE##*/}" <<'PYCODE'
import hashlib
import re
import sys
from pathlib import Path

digests_path, archive_path, archive_name = sys.argv[1:]
section = None
expected = {}
for raw in Path(digests_path).read_text(encoding="utf-8").splitlines():
    line = raw.strip()
    if line.startswith("#"):
        heading = line.lstrip("# ").upper()
        if "BLAKE2B" in heading:
            section = "blake2b"
        elif "SHA512" in heading or "SHA-512" in heading:
            section = "sha512"
        else:
            section = None
        continue
    match = re.fullmatch(r"([0-9a-fA-F]{128})\s+\*?(.+)", line)
    if match and section and Path(match.group(2)).name == archive_name:
        expected[section] = match.group(1).lower()

if "sha512" not in expected:
    raise SystemExit("Missing SHA512 entry for selected Stage 3 in DIGESTS")

hashers = {"sha512": hashlib.sha512()}
if "blake2b" in expected:
    hashers["blake2b"] = hashlib.blake2b()
with open(archive_path, "rb") as archive:
    for chunk in iter(lambda: archive.read(1024 * 1024), b""):
        for hasher in hashers.values():
            hasher.update(chunk)
for algorithm, hasher in hashers.items():
    actual = hasher.hexdigest()
    if actual != expected[algorithm]:
        raise SystemExit(f"Stage 3 {algorithm.upper()} mismatch: expected {expected[algorithm]}, got {actual}")
    print(f"Stage 3 {algorithm.upper()} verified")
PYCODE
curl -fLsS --retry 3 https://gentoo.osuosl.org/snapshots/portage-latest.tar.bz2 -o "$WORK/downloads/portage.tar.bz2"
git clone -q --depth 1 https://github.com/raspberrypi/firmware.git "$WORK/firmware"

truncate -s "${IMAGE_SIZE_MB}M" "$IMAGE"
DISK_ID=$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')
printf 'label: dos\nlabel-id: 0x%s\nunit: sectors\n\nstart=2048, size=524288, type=c, bootable\nstart=526336, type=83\n' "$DISK_ID" | sfdisk "$IMAGE"
# Map partitions by byte offset instead of relying on /dev/loopXpN nodes.
# Partition 1 starts at sector 2048 and occupies 524288 sectors.
# Partition 2 starts at sector 526336 and extends to the end of the image.
SECTOR_SIZE=512
BOOT_OFFSET=$((2048 * SECTOR_SIZE))
BOOT_BYTES=$((524288 * SECTOR_SIZE))
ROOT_OFFSET=$((526336 * SECTOR_SIZE))
ROOT_BYTES=$((IMAGE_SIZE_MB * 1024 * 1024 - ROOT_OFFSET))
BOOT_LOOP=$(losetup --find --show --offset "$BOOT_OFFSET" --sizelimit "$BOOT_BYTES" "$IMAGE")
ROOT_LOOP=$(losetup --find --show --offset "$ROOT_OFFSET" --sizelimit "$ROOT_BYTES" "$IMAGE")
echo "Boot partition loop: $BOOT_LOOP (offset $BOOT_OFFSET)"
echo "Root partition loop: $ROOT_LOOP (offset $ROOT_OFFSET)"
mkfs.fat -F 32 -n boot "$BOOT_LOOP"
mkfs.ext4 -F -L root "$ROOT_LOOP"
mount "$ROOT_LOOP" "$ROOT"
mkdir -p "$ROOT/boot"
mount "$BOOT_LOOP" "$ROOT/boot"
tar --xattrs --xattrs-include='*' --numeric-owner -xJpf "$WORK/downloads/stage3.tar.xz" -C "$ROOT"
mkdir -p "$ROOT/var/db/repos/gentoo"
tar -xjpf "$WORK/downloads/portage.tar.bz2" --strip-components=1 -C "$ROOT/var/db/repos/gentoo"
cp -a "$WORK/firmware/boot/." "$ROOT/boot/"
mkdir -p "$ROOT/lib/modules"
cp -a "$WORK/firmware/modules/." "$ROOT/lib/modules/"
[[ -s "$ROOT/boot/kernel.img" ]] || { echo 'ARMv6 kernel.img missing' >&2; exit 1; }
# Keep all matching upstream modules; do not delete directories by wildcard.
cp "$ROOT_DIR/config/config.txt" "$ROOT/boot/config.txt"
printf '\nkernel=kernel.img\n' >> "$ROOT/boot/config.txt"
mkdir -p "$ROOT/etc/portage"
cp "$ROOT_DIR/config/make.conf" "$ROOT/etc/portage/make.conf"
printf 'console=serial0,115200 console=tty1 root=PARTUUID=%s-02 rootfstype=ext4 rootwait fsck.repair=yes net.ifnames=0\n' "$DISK_ID" > "$ROOT/boot/cmdline.txt"
cat > "$ROOT/etc/fstab" <<EOF
proc /proc proc defaults 0 0
PARTUUID=${DISK_ID}-01 /boot vfat defaults 0 2
PARTUUID=${DISK_ID}-02 / ext4 defaults,noatime 0 1
EOF
printf 'hostname="gentoo-rpi"\n' > "$ROOT/etc/conf.d/hostname"
cat > "$ROOT/etc/hosts" <<'EOF'
127.0.0.1 localhost
::1 localhost
127.0.1.1 gentoo-rpi.localdomain gentoo-rpi
EOF
mkdir -p "$ROOT/etc/runlevels/boot" "$ROOT/etc/runlevels/default"
bash "$ROOT_DIR/scripts/install-firmware.sh" "$ROOT" "$WORK"
bash "$ROOT_DIR/scripts/configure-firstboot.sh" "$ROOT"
bash "$ROOT_DIR/scripts/install-arm-packages.sh" "$ROOT"
cat > "$ROOT/boot/SETUP.txt" <<'EOF'
BEFORE FIRST BOOT: on a trusted Linux computer run 'openssl passwd -6'.
Put the single-line $6$... hash into root-password.sha512 on the FAT partition.
The OpenRC firstboot service applies it and deletes that file.
Optional: copy wifi.conf.example to wifi.conf and enter SSID/PSK.
NOTE: bare Stage 3 may lack wpa_supplicant and DHCP client; firmware alone
cannot bring Wi-Fi online. Install those packages before relying on Wi-Fi.
SSH is disabled by default.
EOF
cat > "$ROOT/boot/wifi.conf.example" <<'EOF'
SSID=YourSSID
PSK=YourPassword
EOF
if [[ -f "$ROOT/etc/inittab" ]]; then
  sed -i -E '/^[sf]0:.*agetty/s/^/#/' "$ROOT/etc/inittab"
  printf '%s\n' 'f0:12345:respawn:/sbin/agetty -L 115200 ttyAMA0 vt100' >> "$ROOT/etc/inittab"
fi
for p in boot/kernel.img boot/start.elf boot/cmdline.txt etc/fstab etc/init.d/rpi-firstboot; do
  [[ -e "$ROOT/$p" ]] || { echo "Missing $p" >&2; exit 1; }
done
sync
for m in run dev/pts dev sys proc; do
  if mountpoint -q "$ROOT/$m"; then umount -R "$ROOT/$m"; fi
done
umount "$ROOT/boot"
umount "$ROOT"
losetup -d "$BOOT_LOOP"
BOOT_LOOP=""
losetup -d "$ROOT_LOOP"
ROOT_LOOP=""
xz -T 0 -3 -v "$IMAGE"
echo 'Image ready:'
ls -lh "$IMAGE.xz"
