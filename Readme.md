# YubiKey-LLT (YubiKey Linux Login Tool)

An interactive tool that enables YubiKey authentication (FIDO2 with PIN) for `sudo` and for the login and lock screen on several Linux distributions, using [pam-u2f](https://github.com/Yubico/pam-u2f).

## How it works

- **Key or password, not both.** The tool adds a `sufficient` rule: you can authenticate with YubiKey + PIN, or with your usual password. The YubiKey is a convenient alternative, not a second factor. Anyone who knows your password can still log in.
- **Surgical PAM edits.** The tool adds exactly three lines to each PAM file, between two markers, right before the line that loads the main password stack. Checks placed above it (for example `pam_nologin` or "root cannot log in on GDM") stay in force. Uninstalling removes exactly that block.
- **Tested before the login screen.** `sudo` is configured first and you test it. The login screen is touched only if the test succeeds. If it fails, the `sudo` change is removed automatically.
- **Backups.** Every modified file is copied to `/var/backups/yubikey-llt/` before each change. The first copy ever is kept as `<name>.orig`.
- **Central key file.** Keys are stored in `/etc/Yubico/u2f_keys`, so they are readable at the login screen even with an encrypted home directory. The origin is fixed (`pam://yubikey-llt`), so renaming the computer does not invalidate the keys.
- **Minimal root code.** The menu runs as your user. Only a small helper inside the script runs as root, through `sudo`, and it only accepts a fixed list of actions and PAM files.

## Supported distributions

| Distribution | Package manager | Login screen |
| --- | --- | --- |
| Ubuntu, Zorin OS, Debian | apt | GDM (`gdm-password`), LightDM |
| Pop!_OS (COSMIC) | apt | `cosmic-greeter` |
| Linux Mint | apt | LightDM + Cinnamon lock screen |
| Fedora | dnf | GDM, SDDM |
| Arch Linux, CachyOS | pacman | GDM, SDDM, LightDM |

Derivatives are detected through `ID_LIKE` in `/etc/os-release`, so other Ubuntu-, Debian-, Fedora- or Arch-based systems usually work too.

Not covered: the KDE Plasma lock screen and other lock screens with their own PAM file. They keep asking for the password.

## Prerequisites

- `zenity` (`sudo apt install zenity`, `sudo dnf install zenity`, `sudo pacman -S zenity`)
- A user with `sudo` rights
- A YubiKey with FIDO2 support **and a FIDO2 PIN already set**. To set it: `ykman fido access change-pin` (from the `yubikey-manager` package, which the tool installs).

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
   The integrity check is shown first, then the menu appears in a window. The password and the YubiKey PIN are typed in the terminal.
4. Choose **Install and configure** and follow the instructions.
5. Choose **Add a backup key** and register a second YubiKey. Without it, losing the key means falling back to the password.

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

## FIDO2 PIN warning

After 8 wrong PIN attempts the FIDO2 application of the YubiKey is locked and must be reset. A reset deletes **all** FIDO2 credentials on the key, including passkeys for websites.

## Uninstalling

Use **Restore (uninstall)** from the menu. It removes the YubiKey block from every PAM file it manages and, if you choose, deletes your registered keys.

## Manual recovery

If something goes wrong and you cannot use `sudo`, the password still works thanks to the `sufficient` rule. If you need to undo the change by hand (from a root shell, a TTY with `Ctrl+Alt+F3`, or a live USB with the disk mounted):

```bash
# remove the YubiKey block from a PAM file
sudo sed -i '/^# yubikey-llt: begin$/,/^# yubikey-llt: end$/d' /etc/pam.d/sudo
# or restore the original copy
sudo cp /var/backups/yubikey-llt/sudo.orig /etc/pam.d/sudo
```

Files the tool may modify: `/etc/pam.d/sudo`, `/etc/pam.d/gdm-password`, `/etc/pam.d/lightdm`, `/etc/pam.d/sddm`, `/etc/pam.d/cosmic-greeter`, `/etc/pam.d/cinnamon-screensaver`, `/etc/Yubico/u2f_keys`, and on Pop!_OS `/etc/udev/rules.d/70-yubikey-llt.rules`.
