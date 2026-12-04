# YubiKey-LLT (YubiKey Linux Login Tool)

An interactive tool that enables YubiKey authentication (FIDO2, with or without PIN) for `sudo`, polkit and the login and lock screen on several Linux distributions, using [pam-u2f](https://github.com/Yubico/pam-u2f).

## Features

- **Guided steps.** Every operation runs in the terminal with numbered steps: insert the key, type the PIN, touch the key, key registered. Technical output (package manager, `pamu2fcfg`, ...) goes to `/var/log/yubikey-llt/yubikey-llt.log` (readable by root only); the screen shows only the steps and, on error, the path of the log.
- **PIN required or not, your choice.** At the first registration the tool asks whether the FIDO2 PIN must be typed every time (default: yes). The choice can be changed later from the menu (**Enable / disable the PIN**). The status shows it in green (PIN required) or yellow (key alone). See [PIN](#pin).
- **FIDO2 PIN handling.** If the key has no PIN and the PIN is required, the tool sets one (`fido2-token`, or `ykman` with the syntax of the installed version). Before each PIN request it shows the attempts left. After 3 wrong PINs in a row it asks to remove and insert the key again. Below 3 attempts left it shows a warning in red: after 8 wrong PINs in total the PIN is blocked for good and only a FIDO2 reset can unblock it, deleting all registrations on the key.
- **Three access modes** (same mode for `sudo`, polkit and the login screen), described below.
- **Tested, all-or-nothing changes.** Every change of mode or PIN is tested right away by a real `sudo` call. If the test fails, if any file cannot be written, or if the operation is interrupted (Ctrl+C, terminal closed), every file is put back as it was. A success message appears only when every step succeeded.
- **Safe file writes.** PAM files, the key file and the state file are replaced atomically (temporary copy with the same owner, permissions and SELinux label, synced to disk, then renamed), so a full disk or a crash never leaves a half-written file.
- **Installation status.** At every start the tool shows what is configured. The first line gives the overall state: **Complete** (green), **Incomplete** (yellow) or **Not installed**; the items still missing are shown in yellow below it. It also warns when `sudo` and the login screen use different settings, when `pam_u2f` is missing while the YubiKey lines are active, and when automatic login is enabled. When the installation is incomplete (for example: `sudo` active, login screen not active), the tool offers to complete it, in a window when the graphical interface is available, otherwise in the terminal. Packages left installed after an uninstall do not count as a started installation.
- **Surgical PAM edits.** The YubiKey lines are placed between two markers, right before the line that loads the main password stack, so the checks above it (for example `pam_nologin` or "root cannot log in on GDM") stay in force. Only that block is ever changed or removed, and the tool checks that removing it takes away exactly those lines. Every modified file is copied to `/var/backups/yubikey-llt/` first; the first copy is kept as `<name>.orig`.
- **Central key file.** Keys are stored in `/etc/Yubico/u2f_keys`, readable at the login screen even with an encrypted home directory. The origin is fixed (`pam://yubikey-llt`), so renaming the computer does not invalidate the keys.
- **Real backup keys.** The serial number of every registered YubiKey is recorded: the same key cannot be registered again as its own backup. Without a real backup key, mode 2 and 3 need a confirmation typed out in full, and the status shows "no backup key" in red.
- **Users without a key are not affected.** Users with a registered key are members of the `yubikey-llt` group, and the YubiKey lines apply only to them. Other users keep using their password, in every mode. The tool checks the group after every change.
- **Clean uninstall.** Removes the YubiKey lines, optionally the registered keys, and optionally (default: no) the packages that the installation added. Packages that were already installed are never removed, and nothing is removed if other packages would have to go with them.
- **Emergency restore from a live system**, described below.

## How it works

The diagrams in [docs/FLOWCHART.md](docs/FLOWCHART.md) show each operation step by step: startup and menu, installation, change of access mode, PIN on/off, emergency restore and uninstall.

## Access modes

| Mode | What is asked | Without the key |
| --- | --- | --- |
| 1 (YubiKey or password), default | the key (touch, plus the PIN when enabled), or the account password instead | the password is asked |
| 2 (YubiKey and password) | the key (touch, plus the PIN when enabled), then the account password as well | access denied, even with the right password |
| 3 (YubiKey only) | the key (touch, plus the PIN when enabled); the password is not accepted | access denied |

A new installation always starts in mode 1 (YubiKey or password). Mode 2 (YubiKey and password) and mode 3 (YubiKey only) are chosen from the menu (**Change access mode**); the tool shows an explicit warning and asks for confirmation (default: no).

A backup key (a second, different YubiKey) is strongly recommended before mode 2 or 3. Without it, for you or for another user with a key, the switch is still possible, but the tool shows a red warning (if the only key breaks or is lost, the only way out is the emergency restore from a live USB, plus the disk passphrase if the disk is encrypted) and asks you to type **ACCEPT** (in Italian: **ACCETTO**; ACCEPT works in every language) instead of a simple yes/no. The status then shows "no backup key" in red. The tool always shows the mode number together with its description, for example "mode 2 (YubiKey and password)".

The mode applies to:

- `sudo`, tested at every change;
- `sudo -i`, on distributions where it uses its own PAM file (`/etc/pam.d/sudo-i`);
- polkit (`/etc/pam.d/polkit-1`): `pkexec`, `run0` and the administrator windows of the desktop;
- the login screen (GDM, LightDM, SDDM, COSMIC) and the Cinnamon lock screen.

**Important for mode 2 (YubiKey and password) and mode 3 (YubiKey only).** The text console (`Ctrl+Alt+F3`) is not a way out: the password lets you log in there, but `sudo` still requires the key, so the change cannot be undone from the console. Without a working key, the only way out is the emergency restore from a live system.

**What still accepts the password alone**, in every mode: the text console and SSH login, `su` with the root password (if root has a password), lock screens other than the ones listed above (for example KDE Plasma), and polkit or `sudo -i` when their PAM file is missing from `/etc/pam.d` or has an unknown layout (the tool lists them before switching mode).

## PIN

| Setting | What is asked | Status |
| --- | --- | --- |
| PIN required (default, recommended) | FIDO2 PIN and touch of the key | green |
| PIN not required | touch of the key only | yellow |

Without the PIN, the key alone is enough. In mode 1 (YubiKey or password) and mode 3 (YubiKey only) this means that anyone who has the key, for example because it was left plugged into the computer, can log in and use `sudo`. The tool says so when you choose it, and in the status. In mode 2 the password is still needed.

The setting is the same for the whole system. It is stored both in the PAM lines (`pinverification=1` or `0`) and in the key file (the `+pin` flag of each key), because `pam_u2f` asks for the PIN when either of them requires it: the tool changes both together, so keys registered with the PIN keep working without it and vice versa, with no new registration. Turning the PIN back on asks you to insert each of your keys to make sure it has a PIN; other users with a key must have a PIN on their keys too.

## Emergency restore (from a live system)

If you can no longer authenticate because the key is lost or broken in mode 2 (YubiKey and password) or mode 3 (YubiKey only):

1. Start the computer from a live USB of any supported distribution. If the blocked system is hibernated, start it normally and shut it down first.
2. Copy this tool to the live system and run it from a terminal. The live system is detected automatically and only the emergency restore is offered.
3. Choose the partition of the blocked system from the list. Encrypted partitions (LUKS) ask for the disk passphrase; LVM volumes and btrfs subvolumes (`@`, `root`) are handled. The tool shows the system found (for example "Ubuntu 24.04 LTS") and asks you to confirm it.
4. The tool lists the files with YubiKey lines, and also the PAM files that are damaged (empty or without authentication lines). Choose **Remove the YubiKey lines** (recommended; damaged files are rebuilt from their latest backup) or **Put back the original copies** from `/var/backups/yubikey-llt` (copies from before the first installation: they can be old).
5. If every file was fixed, the partition is unmounted: restart without the live USB and log in with your password. If any file could not be fixed, the tool says which ones, does **not** say "done", leaves the partition mounted and shows the commands to fix them by hand.

## Supported distributions

| Distribution | Package manager | Login screen |
| --- | --- | --- |
| Ubuntu, Zorin OS, Debian | apt | GDM (`gdm-password`), LightDM |
| Pop!_OS (COSMIC) | apt | `cosmic-greeter` |
| Linux Mint | apt | LightDM + Cinnamon lock screen |
| Fedora | dnf | GDM, SDDM |
| Arch Linux, CachyOS | pacman | GDM, SDDM, LightDM |

Derivatives are detected through `ID_LIKE` in `/etc/os-release`, so other Ubuntu-, Debian-, Fedora- or Arch-based systems usually work too.

Packages installed: `libpam-u2f`, `pamu2fcfg`, `fido2-tools`, `yubikey-manager` (Debian family); `pam-u2f`, `pamu2fcfg`, `fido2-tools`, `yubikey-manager` (Fedora); `pam-u2f`, `libfido2`, `yubikey-manager` (Arch). `fido2-token` is used to read and set the PIN; `ykman` is used as a fallback, to read the serial number of the keys and to show the key details in the status.

Not covered: the KDE Plasma lock screen and other lock screens with their own PAM file. They keep asking for the password.

Notes:

- On Fedora, if `pam_u2f` is already enabled with `authselect enable-feature with-pam-u2f`, the tool warns that the key may be asked twice. The tool itself never edits the files managed by authselect or pam-auth-update.
- With the key accepted instead of the password (mode 1 and 3), the GNOME keyring or KWallet cannot be unlocked at login and asks for the password afterwards.
- If automatic login is enabled, the login screen asks for nothing at startup; the status warns about it.
- If `sudo` lets your user in without any authentication (`NOPASSWD` in the sudoers file), the tool refuses to change the configuration: the YubiKey could not be tested and would not protect `sudo`.

## Prerequisites

- A user with `sudo` rights.
- A YubiKey with FIDO2 support (two are strongly recommended for mode 2 and 3).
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
| Install / complete the installation | Installs the packages, asks whether the PIN is required, registers the key, enables and tests `sudo` (and `sudo -i`, polkit), then (on confirmation) the login and lock screen. Steps already done are skipped. |
| Add a backup key | Asks to remove the first key and insert the backup key, checks that it is a different YubiKey, then registers it. |
| Register the main key again | Replaces all keys of the user with the inserted key. Available in mode 1 (YubiKey or password) only. |
| Change access mode | Switches between mode 1 (YubiKey or password), mode 2 (YubiKey and password) and mode 3 (YubiKey only), for `sudo`, polkit and the login screen together. Also aligns them when they differ. |
| Enable / disable the PIN | Makes the PIN required or not, for `sudo`, polkit and the login screen together, with the same test and automatic undo as the change of mode. |
| Show status | Installation state (complete, incomplete, not installed), packages, registered keys, `sudo` and login screen with their mode, the PIN setting, and model, serial number and firmware of the inserted YubiKey (when `ykman` is available). |
| Uninstall | Removes the YubiKey lines; optionally the keys and the added packages. |
| Emergency restore (from a live system) | See above. |

The language follows the system language (`LANG`). Italian and English are included; other languages can be added as `lang/lang_xx.sh`. Language files are read, never executed: only lines of the form `NAME="text"` are used, and lines with `$`, backquotes or control characters are ignored.

## Integrity check

Every time it starts, the script computes the SHA-256 hash of `Yubiko_login_install.sh` and downloads the official hash from [`yubikey_signature.txt`](https://github.com/AlexS381/yubikey-llt/blob/main/yubikey_signature.txt) on GitHub. Both are printed in the terminal:

- **both green:** the hashes match, press Enter to continue;
- **local hash in red:** the file differs from the official version (modified, corrupted or outdated), and the script asks whether to continue (default: no);
- **online hash not available:** GitHub could not be reached, and the script asks whether to continue (default: no).

The part that runs as root never runs the downloaded file directly: for every operation, the script and the language files are copied to a new folder owned by root, and the copy runs only if its hash is identical to the one checked at startup. A change made to the file in the meantime is refused.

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
| `/etc/pam.d/sudo`, `/etc/pam.d/sudo-i`, `/etc/pam.d/polkit-1`, `/etc/pam.d/gdm-password`, `/etc/pam.d/lightdm`, `/etc/pam.d/sddm`, `/etc/pam.d/cosmic-greeter`, `/etc/pam.d/cinnamon-screensaver` | PAM files that may receive the YubiKey block (only those present on the system) |
| `/etc/Yubico/u2f_keys` | Registered keys (public data only) |
| `/var/backups/yubikey-llt/` | Backups of every modified file (root only); `rollback.*` folders exist only while a change is in progress, or if putting a file back failed |
| `/var/lib/yubikey-llt/state` | PIN choice during the installation, serial numbers of the registered keys, packages added |
| `/var/log/yubikey-llt/yubikey-llt.log` | Technical log (root only). Versions before 2026-12 wrote `/var/log/yubikey-llt.log`, which can be deleted. |
| `/etc/udev/rules.d/70-yubikey-llt.rules` | Only on Pop!_OS (COSMIC greeter): the key is readable by the `yubikey-llt-greeter` group, which contains only the greeter user |

## Manual recovery

In mode 1 (YubiKey or password) the password always works. From a root shell, or from a live system with the disk mounted, the YubiKey block can also be removed by hand:

```bash
# remove the YubiKey block from a PAM file
sudo sed -i '/^# yubikey-llt: begin$/,/^# yubikey-llt: end$/d' /etc/pam.d/sudo
# or restore the original copy
sudo cp /var/backups/yubikey-llt/sudo.orig /etc/pam.d/sudo
```

Repeat for `sudo-i`, `polkit-1` and the login screen file if they have the block.
