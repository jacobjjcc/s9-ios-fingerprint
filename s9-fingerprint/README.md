# Galaxy S9 fingerprint reader on iOS 16.5

This makes the fingerprint reader of the Exynos Galaxy S9 (SM-G960F) work in iOS 16.5 on
[Scion's kernel](https://github.com/Scion-Project/scion-kernel) (a fork of HakiOS). It is an add-on to that project, not a
complete port or a ready-made install.

What it adds:

- **Kernel driver:** starts the phone's secure OS (Kinibi), powers the reader and talks to Samsung's own fingerprint software.
- **Touch ID page in Settings:** save a finger, delete it, switch unlocking on or off.
- **Lock screen:** rest the saved finger on the reader to open the phone.
- **Touch ID pop-up for apps:** apps that ask for a finger get iOS's own pop-up.
- **Fingerprint app:** a step-by-step test of the reader, with a log you can copy.

## What works

| | |
|---|---|
| Reader feels, saves and recognises a finger | Seen on a phone |
| Finger opens the lock screen | Seen on a phone |
| Finger is still saved after a restart | **Known problem.** A possible fix is in this code but not confirmed on a phone |
| Pop-up for apps | Seen in an emulator with a made-up reader only |

This copy was separated from a larger port. The separated version compiles and links into a kernel (tried without
the Wi-Fi driver, which needs a separate download) and passes its self-tests, but
**it has not been run on a phone in this form.** One finger can be saved at a time.

## What you need

- A Galaxy S9 **SM-G960F** (Exynos). Snapdragon models won't work.
- scion-kernel at commit `bea823c77310f2227d8b2947cc954e6790623d8d` (9 December 2026). The patches do **not** fit the newer
  versions from late December, where some files were moved.
- Scion's [starlte](https://github.com/Scion-Project/scion-starlte) device files, and everything Scion's own build needs. Its
  default S9 settings have most of what the reader depends on: storage (`ufs=3`), Bluetooth's driver (the reader's reset pin is on
  the same chip) and the screen driver (`panel=1`). You add `panel_sleep=1` yourself in step 3: it tells the reader when the screen
  is off.
- On Linux, GNU awk (`gawk`). With `mawk`, Ubuntu's default, the kernel build fails in `init_sysent.c`.

### Samsung's files (not included)

These belong to Samsung, so they are not here, and please don't upload them. The driver reads them from **your own phone's VENDOR
partition**, in `/vendor/app/mcRegistry/`. You don't have to copy anything. Just don't wipe or replace VENDOR.

| File | What it is |
|---|---|
| `ffffffffd0000000000000000000000e.tlbin` | the reader's secure driver |
| `ffffffff00000000000000000000002e.tlbin` | the fingerprint application |
| `08130000000000000000000000000000.tlbin` | the gatekeeper, needed to save a finger |
| `FFFFFFFF000000000000000000000001.drbin` | start-up driver |
| `ffffffffd0000000000000000000000a.tlbin` | start-up driver (crypto) |
| `ffffffffd00000000000000000000016.tlbin` | start-up driver (key manager) |
| `ffffffffd00000000000000000000045.drbin` | start-up driver |

If they are missing, they are in the VENDOR partition of Samsung's stock firmware for your own model. The code was written against
G960FXXUHFVG4. The names in the driver ending in `60` and `3e` are only for its developer tests (`tee_probe=3` and `4`).

## Build it

1. Get Scion's kernel at the right version, with its S9 files and its kernel tree:
   ```sh
   git clone https://github.com/Scion-Project/scion-kernel && cd scion-kernel
   git checkout bea823c77310f2227d8b2947cc954e6790623d8d
   git clone https://github.com/Scion-Project/scion-starlte devices/starlte
   git -C devices/starlte checkout ed8ee70146a311e196085aaf62a0c598cd65fa77
   xnu/apply.sh
   ```
2. Add this code. It checks that everything fits before it changes anything:
   ```sh
   bash /path/to/this/folder/apply.sh .
   ```
3. Build the kernel, then the iOS side and the image as Scion describes (`xnu/README.md` and the starlte README):
   ```sh
   make starlte_defconfig
   sed -i 's/^# CONFIG_PANEL_SLEEP is not set/CONFIG_PANEL_SLEEP=1/' .config
   grep PANEL_SLEEP .config            # must say CONFIG_PANEL_SLEEP=1
   grep HAKIOS_EXYNOS_TEE .config      # must say CONFIG_HAKIOS_EXYNOS_TEE=y
   xnu-deps/setup.sh
   tools/make-kernel.sh -j4
   ```
   `userland/build.sh` then builds and installs the app and the three libraries. The kernel and the iOS side have to be from the
   same build.

The self-test runs on any computer with a C compiler: `tools/exynos-tee-bio-test.sh`.

## Use it

1. Use a proper S9 battery, and back up first. A failed test can restart the phone.
2. Set a passcode in Settings. Without one the finger does nothing at the lock screen.
3. Open **Settings > Touch ID** and add a fingerprint.
4. Lock the phone and enter the passcode once. You need to do this after every restart too.
5. From then on, wake the screen and rest your finger on the reader.

If it doesn't work, run the test in the Fingerprint app and read its log.

## Good to know

- **Security:** the S9 has no Secure Enclave. While a finger may unlock the phone, a copy of the passcode-protected keys stays in the
  kernel's memory, so a locked phone is a bit less protected than with the passcode alone. Details are in
  [fingerprint-unlock.md](files/docs/fingerprint-unlock.md).
- **Your finger's data:** it is sealed by the phone's secure OS in `/private/var/hakios-fp-finger`, with the reader's calibration in
  `/private/var/hakios-fp-calibration`. Never share those two files.
- **Protected storage (RPMB):** it is only ever read. Writes are refused in two places. EFS is not touched.
- `touchid_demo=1` is a made-up reader for emulators that says yes by itself. **Never use it on a phone.**

## What is where

| Path | What it is |
|---|---|
| `apply.sh` | puts everything into a scion-kernel folder |
| `files/drivers/soc/exynos/` | the kernel driver (`hakios.exynos_tee.c`), the messages it sends (`hakios.exynos_tee_bio.h`), storage reads (`hakios.exynos_srpmb.h`) and the interface for apps (`hakios.fptest.h`) |
| `files/userland/src/` | the Fingerprint app, the Touch ID page (`touchid_settings.m`) and the pop-up (`inject_coreauthd.m`) |
| `patches/01` to `03` | small changes to Scion's Bluetooth, storage, screen and core drivers |
| `patches/04` | the lock screen, and building the iOS side |
| `patches/xnu-finger-unlock.patch` | the rules for when a finger may unlock |

## Credits and licence

Built on [Scion](https://github.com/Scion-Project/scion-kernel) and [HakiOS](https://github.com/oosexgang/hakios-xnu-kernel). Hardware
facts were read from Samsung's published GPL kernel source; no code from it was copied. Kernel code is under the APSL 2.0 and the rest
under MIT: see [LICENSE](LICENSE). Not connected with Samsung or Apple.
