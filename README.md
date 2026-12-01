# YubiKey-LLT (YubiKey Linux Login Tool)

An interactive tool that enables YubiKey authentication (FIDO2 with PIN) for `sudo` and for the login and lock screen on several Linux distributions, using [pam-u2f](https://github.com/Yubico/pam-u2f).

## Features

- **Guided steps.** Every operation runs in the terminal with numbered steps: insert the key, type the PIN, touch the key, key registered. Technical output (package manager, `pamu2fcfg`, ...) goes to `/var/log/yubikey-llt.log`; the screen shows only the steps and, on error, the path of the log.
- **FIDO2 PIN handling.** If the key has no PIN, the tool sets one (`fido2-token`, or `ykman` with the syntax of the installed version). Before each PIN request it shows the attempts left. After 3 wrong PINs in a row it asks to remove and insert the key again. Below 3 attempts left it shows a warning in red: after 8 wrong PINs in total the PIN is blocked for good and only a FIDO2 reset can unblock it, deleting all registrations on the key.
- **Three access modes** (same mode for `sudo` and the login screen), described below.
- **Tested changes.** Every change to `sudo` is tested right away by a real `sudo` call. If the test fails, the previous configuration is put back automatically.
- **Installation status.** At every start the tool shows what is configured. The first line gives the overall state: **Complete** (green), **Incomplete** (yellow) or **Not installed**; the items still missing are shown in yellow below it. When the installation is incomplete (for example: `sudo` active, login screen not active), the tool offers to complete it, in a window when the graphical interface is available, otherwise in the terminal. Packages left installed after an uninstall do not count as a started installation.
- **Surgical PAM edits.** The YubiKey lines are placed between two markers, right before the line that loads the main password stack, so the checks above it (for example `pam_nologin` or "root cannot log in on GDM") stay in force. Only that block is ever changed or removed. Every modified file is copied to `/var/backups/yubikey-llt/` first; the first copy is kept as `<name>.orig`.
- **Central key file.** Keys are stored in `/etc/Yubico/u2f_keys`, readable at the login screen even with an encrypted home directory. The origin is fixed (`pam://yubikey-llt`), so renaming the computer does not invalidate the keys.
- **Users without a key are not affected.** Users with a registered key are members of the `yubikey-llt` group, and the YubiKey lines apply only to them. Other users keep using their password, in every mode.
- **Clean uninstall.** Removes the YubiKey lines, optionally the registered keys, and optionally (default: no) the packages that the installation added. Packages that were already installed are never removed.
- **Emergency restore from a live system**, described below.

## How it works

The diagrams in [docs/FLOWCHART.md](docs/FLOWCHART.md) show each operation step by step: startup and menu, installation, change of access mode, emergency restore and uninstall.

## Access modes

| Mode | What is asked | Without the key |
| --- | --- | --- |
| 1 (YubiKey or password), default | PIN and touch of the key, or the account password instead | the password is asked |
| 2 (YubiKey and password) | PIN and touch of the key, then the account password as well | access denied, even with the right password |
| 3 (YubiKey only) | PIN and touch of the key; the password is not accepted | access denied |

A new installation always starts in mode 1 (YubiKey or password). Mode 2 (YubiKey and password) and mode 3 (YubiKey only) can be chosen from the menu (**Change access mode**) only when a backup key is already registered; the tool shows an explicit warning and asks for confirmation (default: no). The tool always shows the mode number together with its description, for example "mode 2 (YubiKey and password)".

**Important for mode 2 (YubiKey and password) and mode 3 (YubiKey only).** The text console (`Ctrl+Alt+F3`) is not a way out: the password lets you log in there, but `sudo` still requires the key, so the change cannot be undone from the console. Without a working key, the only way out is the emergency restore from a live system.

## Emergency restore (from a live system)

If you can no longer authenticate because the key is lost or broken in mode 2 (YubiKey and password) or mode 3 (YubiKey only):

1. Start the computer from a live USB of any supported distribution.
2. Copy this tool to the live system and run it from a terminal. The live system is detected automatically and only the emergency restore is offered.
3. Choose the partition of the blocked system from the list. Encrypted partitions (LUKS) ask for the disk passphrase; LVM volumes and btrfs subvolumes (`@`, `root`) are handled.
4. Choose **Remove the YubiKey lines** (recommended) or **Put back the original copies** from `/var/backups/yubikey-llt`.
5. The partition is unmounted. Restart without the live USB and log in with your password.

## Supported distributions

| Distribution | Package manager | Login screen |
| --- | --- | --- |
| Ubuntu, Zorin OS, Debian | apt | GDM (`gdm-password`), LightDM |
| Pop!_OS (COSMIC) | apt | `cosmic-greeter` |
| Linux Mint | apt | LightDM + Cinnamon lock screen |
| Fedora | dnf | GDM, SDDM |
| Arch Linux, CachyOS | pacman | GDM, SDDM, LightDM |

Derivatives are detected through `ID_LIKE` in `/etc/os-release`, so other Ubuntu-, Debian-, Fedora- or Arch-based systems usually work too.

Packages installed: `libpam-u2f`, `pamu2fcfg`, `fido2-tools`, `yubikey-manager` (Debian family); `pam-u2f`, `pamu2fcfg`, `fido2-tools`, `yubikey-manager` (Fedora); `pam-u2f`, `libfido2`, `yubikey-manager` (Arch). `fido2-token` is used to read and set the PIN; `ykman` is used as a fallback and to show the key details in the status.

Not covered: the KDE Plasma lock screen and other lock screens with their own PAM file. They keep asking for the password.

## Prerequisites

- A user with `sudo` rights.
- A YubiKey with FIDO2 support.
- `zenity` is used for the menu when it is available in a graphical session; otherwise (for example on a text console) the menu is shown in the terminal. It is not installed by the tool.

## Installation and usage

1. Download the repository, keeping this layout:
   ```
   Yubiko_login_install.sh
   yubikey_signature.txt
   lang/lang_en.sh
   lang/lang_it.sh
   ```
2. (Recommended) Compare the hash by hand, see [Integrity check](#integrity-check).
3. Make the script executable and run it **from a terminal, without sudo**:
   ```bash
   chmod +x Yubiko_login_install.sh
   ./Yubiko_login_install.sh
   ```
   The integrity check is shown first, then the status and the menu. Administrator rights are asked once per operation.
4. Choose **Install / complete the installation** and follow the steps.
5. Choose **Add a backup key** and register a second YubiKey.

Menu:

| Entry | What it does |
| --- | --- |
| Install / complete the installation | Installs the packages, registers the key, enables and tests `sudo`, then (on confirmation) the login and lock screen. Steps already done are skipped. |
| Add a backup key | Asks to remove the first key and insert the backup key, then registers it. |
| Register the main key again | Replaces all keys of the user with the inserted key. Available in mode 1 (YubiKey or password) only. |
| Change access mode | Switches between mode 1 (YubiKey or password), mode 2 (YubiKey and password) and mode 3 (YubiKey only), for `sudo` and the login screen together. |
| Show status | Installation state (complete, incomplete, not installed), packages, registered keys, `sudo` and login screen with their mode, and model, serial number and firmware of the inserted YubiKey (when `ykman` is available). |
| Uninstall | Removes the YubiKey lines; optionally the keys and the added packages. |
| Emergency restore (from a live system) | See above. |

The language follows the system language (`LANG`). Italian and English are included; other languages can be added as `lang/lang_xx.sh`. Language files are read, never executed: only lines of the form `NAME="text"` are used.

## Integrity check

Every time it starts, the script computes the SHA-256 hash of `Yubiko_login_install.sh` and downloads the official hash from [`yubikey_signature.txt`](https://github.com/AlexS381/yubikey-llt/blob/main/yubikey_signature.txt) on GitHub. Both are printed in the terminal:

- **both green:** the hashes match, press Enter to continue;
- **local hash in red:** the file differs from the official version (modified, corrupted or outdated), and the script asks whether to continue (default: no);
- **online hash not available:** GitHub could not be reached, and the script asks whether to continue (default: no).

**Limit of the automatic check.** The automatic check runs inside the script, so it cannot detect a copy in which the check itself has been altered. The manual comparison below does not depend on the script:

```bash
sha256sum Yubiko_login_install.sh
```

and check that the result is identical to the one shown on the GitHub page linked above.

Language files are not covered by the hash: they are read as plain text and never executed.

### For the maintainer: publishing a new version

After every change to the script, regenerate the signature and publish both files together:

```bash
sha256sum Yubiko_login_install.sh | cut -d' ' -f1 > yubikey_signature.txt
git add Yubiko_login_install.sh yubikey_signature.txt
git commit -m "New version"
git push
```

Copies downloaded before an update will show a red hash: users should download the latest version.

## Files used by the tool

| Path | Content |
| --- | --- |
| `/etc/pam.d/sudo`, `/etc/pam.d/gdm-password`, `/etc/pam.d/lightdm`, `/etc/pam.d/sddm`, `/etc/pam.d/cosmic-greeter`, `/etc/pam.d/cinnamon-screensaver` | PAM files that may receive the YubiKey block |
| `/etc/Yubico/u2f_keys` | Registered keys |
| `/var/backups/yubikey-llt/` | Backups of every modified file |
| `/var/lib/yubikey-llt/state` | Installation state (mode, packages added) |
| `/var/log/yubikey-llt.log` | Technical log |
| `/etc/udev/rules.d/70-yubikey-llt.rules` | Only on Pop!_OS (COSMIC greeter) |

## Manual recovery

In mode 1 (YubiKey or password) the password always works. From a root shell, or from a live system with the disk mounted, the YubiKey block can also be removed by hand:

```bash
# remove the YubiKey block from a PAM file
sudo sed -i '/^# yubikey-llt: begin$/,/^# yubikey-llt: end$/d' /etc/pam.d/sudo
# or restore the original copy
sudo cp /var/backups/yubikey-llt/sudo.orig /etc/pam.d/sudo
```
