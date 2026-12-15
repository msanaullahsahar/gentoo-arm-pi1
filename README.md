# Gentoo ARMv6 OpenRC Raspberry Pi image builder (experimental)

Targets Raspberry Pi 1 Model B+ and Raspberry Pi Zero W. Creates a 6 GiB
MBR image with 256 MiB FAT32 boot partition and ext4 root partition.

## Build

Push this project to GitHub, then run **Build Gentoo ARMv6 Raspberry Pi image**
under Actions. The job registers ARM QEMU with `binfmt_misc`, builds the Ubuntu
Docker environment, creates the disk image, then chroots into the ARMv6 Stage 3
and runs Portage to compile/install `wpa_supplicant` and `iw` before compression.
The workflow uploads an Actions artifact and creates an **experimental prerelease**.

The build can take a long time. Its complete QEMU/Portage build has not yet been
validated on GitHub Actions. It is deliberately configured to fail if the ARM
chroot or wireless package installation fails.

## Before first boot

Root is locked until you provision a password hash. On a trusted Linux host:

```sh
openssl passwd -6
```

Place the resulting one-line `$6$...` value in `root-password.sha512` on the
FAT boot partition. The OpenRC first-boot service installs the hash and deletes
the file. Do not commit passwords or hashes to Git.

For wireless, create `wifi.conf` on the FAT boot partition:

```ini
SSID=YourSSID
PSK=YourPassword
```

On boot, the provisioning service creates `/etc/wpa_supplicant/wpa_supplicant.conf`,
uses the pre-enabled OpenRC service, and deletes the plaintext boot credential file.
The image uses `net.ifnames=0`, so Wi-Fi is expected at `wlan0`. `dhcpcd`
is retained from Stage 3 and handles IP addressing. This setup targets WPA2-PSK
with an 8-63 character passphrase; it is not an enterprise Wi-Fi setup.

## Security and caveats

- SSH is not enabled by default.
- Raspberry Pi Zero W firmware is installed from Raspberry Pi OS Debian
  packages with SHA256 verification; the actual binary is checked for size.
- Raspberry Pi firmware and Gentoo Portage sources are currently mutable;
  pin source revisions before stable releases.
- Build success does not guarantee boot, Wi-Fi, or Bluetooth on both models.
- No credentials are embedded in the public GitHub image.
