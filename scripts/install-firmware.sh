#!/usr/bin/env bash
# Obtain real Raspberry Pi firmware binaries from signed-indexed Debian packages,
# avoiding GitHub source-tree symlinks which appeared as 23-byte text files.
set -Eeuo pipefail
ROOT=${1:?root required}; WORK=${2:?work required}
DEST="$ROOT/usr/lib/firmware"
mkdir -p "$DEST/brcm" "$DEST/rtlwifi"
ARCHIVE=https://archive.raspberrypi.com/debian
SUITE=bookworm
TMP=$(mktemp -d "$WORK/fw.XXXX")
# Raspberry Pi archive Packages index provides SHA256 of each .deb.
curl -fLsS --retry 3 "$ARCHIVE/dists/$SUITE/main/binary-armhf/Packages.gz" | gzip -dc > "$TMP/Packages"
for pkg in firmware-brcm80211 bluez-firmware; do
  stanza=$(awk -v RS= -v p="$pkg" '$1=="Package:" && $2==p {print;exit}' "$TMP/Packages")
  filename=$(printf '%s\n' "$stanza" | sed -n 's/^Filename: //p' | head -1)
  digest=$(printf '%s\n' "$stanza" | sed -n 's/^SHA256: //p' | head -1)
  [[ -n "$filename" && "$digest" =~ ^[0-9a-fA-F]{64}$ ]] || { echo "Missing package metadata: $pkg" >&2; exit 1; }
  curl -fLsS --retry 3 "$ARCHIVE/$filename" -o "$TMP/$pkg.deb"
  echo "$digest  $TMP/$pkg.deb" | sha256sum -c -
  mkdir -p "$TMP/$pkg"
  (cd "$TMP/$pkg" && ar x "../$pkg.deb" && tar -xf data.tar.*)
  for dir in lib/firmware usr/lib/firmware; do
    if [[ -d "$TMP/$pkg/$dir" ]]; then
      cp -a "$TMP/$pkg/$dir/." "$DEST/"
    fi
  done
done
# Check actual target firmware content, not just existence of a symlink.
# Firmware may be supplied under cypress/ with a brcm/ symlink.
for suffix in bin clm_blob; do
  generic="$DEST/brcm/brcmfmac43430-sdio.$suffix"
  if [[ ! -s "$generic" ]]; then
    src=$(find "$DEST" -type f \( -name "cyfmac43430-sdio.$suffix" -o -name "brcmfmac43430-sdio.raspberrypi,model-zero-w.$suffix" \) -print -quit)
    [[ -n "$src" ]] || { echo "Missing real 43430 $suffix firmware" >&2; exit 1; }
    cp -L "$src" "$generic"
  fi
  board="$DEST/brcm/brcmfmac43430-sdio.raspberrypi,model-zero-w.$suffix"
  if [[ ! -s "$board" ]]; then
    ln -sfn "brcmfmac43430-sdio.$suffix" "$board"
  fi
done
# Guard against tiny textual symlink targets downloaded as if binaries.
for f in "$DEST/brcm/brcmfmac43430-sdio.bin" "$DEST/brcm/brcmfmac43430-sdio.clm_blob"; do
  [[ $(stat -Lc %s "$f") -gt 1024 ]] || { echo "Invalid tiny firmware: $f" >&2; exit 1; }
done
[[ -s "$DEST/brcm/brcmfmac43430-sdio.raspberrypi,model-zero-w.txt" || -s "$DEST/brcm/brcmfmac43430-sdio.txt" ]] || {
  echo 'Missing Zero W NVRAM configuration' >&2; exit 1;
}
# Linux rtl8xxxu needs this firmware for USB 0bda:8179.
curl -fLsS --retry 3 \
  'https://raw.githubusercontent.com/wkennington/linux-firmware/master/rtlwifi/rtl8188eufw.bin' \
  -o "$DEST/rtlwifi/rtl8188eufw.bin"
[[ $(stat -c %s "$DEST/rtlwifi/rtl8188eufw.bin") -gt 4096 ]] || exit 1
# Raspberry Pi OS firmware packages contain symlinks for many other Pi boards.
# Some refer to firmware alternatives not shipped in these two packages.
# Those unrelated links must not abort a Pi 1 B+ / Zero W image build.
# Remove ONLY broken symlinks; retain valid links and all regular files.
BROKEN=$(find "$DEST" -xtype l -print)
if [[ -n "$BROKEN" ]]; then
  echo 'Removing dangling symlinks from unrelated Raspberry Pi models:'
  printf '%s\n' "$BROKEN"
  find "$DEST" -xtype l -delete
fi

# The target Zero W links must still resolve to actual firmware.
for f in \
  "$DEST/brcm/brcmfmac43430-sdio.bin" \
  "$DEST/brcm/brcmfmac43430-sdio.clm_blob"; do
  [[ -s "$f" ]] || { echo "ERROR: target firmware broken: $f" >&2; exit 1; }
done
[[ -z $(find "$DEST" -xtype l -print -quit) ]] || {
  echo 'ERROR: dangling firmware symlinks remain' >&2; exit 1;
}
printf 'Firmware validation OK\n'
