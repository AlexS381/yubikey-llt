#!/usr/bin/env bash
# ==============================================================================
# Project:     YubiKey-LLT (YubiKey Linux Login Tool)
# Author:      AlexS381 & AI Assistant
# Description: Enable YubiKey FIDO2 + PIN authentication (pam_u2f) for sudo
#              and for the login / lock screen.
# Usage:       ./Yubiko_login_install.sh   (from a terminal, WITHOUT sudo)
#
# Design notes
# - The graphical part runs as the normal user. Only the small "root helper"
#   at the bottom of this file runs as root, through sudo.
# - The PAM line is "sufficient": YubiKey + PIN OR the usual password.
# - PAM edits are surgical: the line is wrapped between two marker comments
#   and the uninstall removes exactly that block, nothing else.
# - Keys are stored in a central file (/etc/Yubico/u2f_keys), readable at the
#   login screen even with an encrypted home directory.
# ==============================================================================

set -o pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
LANG_DIR="$SCRIPT_DIR/lang"

# --- INTEGRITY CHECK CONFIGURATION ---
GITHUB_USER="AlexS381"
GITHUB_REPO="yubikey-llt"
REMOTE_SIG_URL="https://raw.githubusercontent.com/$GITHUB_USER/$GITHUB_REPO/main/yubikey_signature.txt"
REMOTE_SIG_PAGE="https://github.com/$GITHUB_USER/$GITHUB_REPO/blob/main/yubikey_signature.txt"

PAM_DIR="/etc/pam.d"
AUTHFILE="/etc/Yubico/u2f_keys"
U2F_ORIGIN="pam://yubikey-llt"
PAM_BEGIN="# yubikey-llt: begin"
PAM_END="# yubikey-llt: end"
PAM_LINE="auth sufficient pam_u2f.so authfile=$AUTHFILE cue origin=$U2F_ORIGIN appid=$U2F_ORIGIN pinverification=1"
# Line written by the first version of this tool, without markers.
LEGACY_PAM_LINE="auth sufficient pam_u2f.so cue pinverification=1"
BACKUP_DIR="/var/backups/yubikey-llt"
UDEV_RULE="/etc/udev/rules.d/70-yubikey-llt.rules"
LEGACY_UDEV_RULE="/etc/udev/rules.d/70-yubikey-greeter.rules"

# The only PAM services this tool is allowed to modify.
ALLOWED_SERVICES="sudo gdm-password lightdm sddm cosmic-greeter cinnamon-screensaver"
# Lock screens that have their own PAM file, configured together with the login screen.
LOCK_SERVICES="cinnamon-screensaver"

# ==============================================================================
# ROOT HELPER
# The only code that runs as root. Invoked by this same script as:
#   sudo bash <this script> --root <action> [arguments]
# Every action validates its arguments and changes nothing if a check fails.
# ==============================================================================

die() { echo "ERROR: $*" >&2; exit 1; }

is_allowed_service() { [[ " $ALLOWED_SERVICES " == *" $1 "* ]]; }

pam_module_installed() {
    find /usr/lib /usr/lib64 /lib /lib64 -maxdepth 3 -name pam_u2f.so 2>/dev/null | grep -q .
}

# Copy a file to the backup folder. The first copy ever is kept as .orig.
backup_file() {
    local f=$1 name
    name=$(basename "$f")
    install -d -m 700 "$BACKUP_DIR" || die "cannot create $BACKUP_DIR"
    [[ -e "$BACKUP_DIR/$name.orig" ]] || cp -p "$f" "$BACKUP_DIR/$name.orig" || die "backup failed: $f"
    cp -p "$f" "$BACKUP_DIR/$name.$(date +%Y%m%d-%H%M%S.%N)" || die "backup failed: $f"
}

# Overwrite the content of $2 with $1, keeping owner, mode and SELinux label of $2.
write_in_place() {
    cat "$1" > "$2" || die "cannot write $2"
}

root_install_packages() {
    local family=$1
    case "$family" in
        debian)
            export DEBIAN_FRONTEND=noninteractive
            apt-get update && apt-get install -y libpam-u2f pamu2fcfg yubikey-manager
            ;;
        fedora)
            dnf install -y pam-u2f pamu2fcfg yubikey-manager
            ;;
        arch)
            pacman -S --needed --noconfirm pam-u2f yubikey-manager
            ;;
        *)
            die "unknown distribution family: $family"
            ;;
    esac || die "package installation failed (on Arch, try 'sudo pacman -Syu' first)"
    pam_module_installed || die "pam_u2f.so not found after installation"
    command -v pamu2fcfg >/dev/null || die "pamu2fcfg not found after installation"
    echo "packages ok"
}

# Only needed by the COSMIC greeter, which reads the key as an unprivileged user.
root_setup_udev() {
    getent group plugdev >/dev/null || die "group plugdev does not exist"
    echo 'KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="1050", MODE="0660", GROUP="plugdev", TAG+="uaccess"' > "$UDEV_RULE" \
        || die "cannot write $UDEV_RULE"
    if id cosmic-greeter >/dev/null 2>&1; then
        usermod -aG plugdev cosmic-greeter || die "usermod failed"
    fi
    udevadm control --reload-rules && udevadm trigger --subsystem-match=hidraw
    echo "udev ok"
}

root_remove_udev() {
    local f changed=0
    for f in "$UDEV_RULE" "$LEGACY_UDEV_RULE"; do
        if [[ -f "$f" ]]; then rm -f "$f" && changed=1; fi
    done
    # The cosmic-greeter user is left in the plugdev group on purpose:
    # it may have been there before this tool was used.
    if [[ $changed -eq 1 ]]; then
        udevadm control --reload-rules && udevadm trigger --subsystem-match=hidraw
    fi
    echo "udev removed"
}

# Save a line produced by pamu2fcfg into the central key file.
#   mode=replace: the line becomes the user's only entry   (user:cred...)
#   mode=append:  adds a backup key to the existing entry   (:cred...)
root_save_key() {
    local user=$1 mode=$2 line=$3 current tmp
    [[ -n "$user" ]] && id -u "$user" >/dev/null 2>&1 || die "unknown user: $user"
    [[ "$line" =~ ^[A-Za-z0-9+/=,:._*-]+$ ]] || die "invalid key data"

    install -d -m 755 /etc/Yubico || die "cannot create /etc/Yubico"
    if [[ ! -f "$AUTHFILE" ]]; then
        install -m 644 /dev/null "$AUTHFILE" || die "cannot create $AUTHFILE"
    fi
    current=$(awk -F: -v u="$user" '$1 == u' "$AUTHFILE")

    case "$mode" in
        replace)
            [[ "$line" == "$user:"* ]] || die "key data does not belong to $user"
            ;;
        append)
            [[ -n "$current" ]] || die "no main key registered for $user"
            [[ "$line" == :* ]] || die "invalid backup key data"
            line="$current$line"
            ;;
        *)
            die "unknown mode: $mode"
            ;;
    esac

    tmp=$(mktemp) || die "mktemp failed"
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp" || { rm -f "$tmp"; die "cannot read $AUTHFILE"; }
    printf '%s\n' "$line" >> "$tmp"
    [[ -s "$AUTHFILE" ]] && backup_file "$AUTHFILE"
    write_in_place "$tmp" "$AUTHFILE"
    rm -f "$tmp"
    chown root:root "$AUTHFILE" && chmod 644 "$AUTHFILE"
    echo "key saved"
}

root_remove_key() {
    local user=$1 tmp
    [[ -f "$AUTHFILE" ]] || { echo "no key file"; return 0; }
    [[ -n "$user" ]] || die "missing user"
    tmp=$(mktemp) || die "mktemp failed"
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp" || { rm -f "$tmp"; die "cannot read $AUTHFILE"; }
    backup_file "$AUTHFILE"
    write_in_place "$tmp" "$AUTHFILE"
    rm -f "$tmp"
    echo "keys removed for $user"
}

# Remove our block (and the legacy unmarked line) from a PAM file. No backup, no checks:
# used internally on a temporary copy.
strip_block() {
    awk -v b="$PAM_BEGIN" -v e="$PAM_END" -v legacy="$LEGACY_PAM_LINE" '
        $0 == b { skip = 1; next }
        skip && $0 == e { skip = 0; next }
        skip { next }
        $0 == legacy { next }
        { print }
    ' "$1"
}

root_pam_add() {
    local svc=$1 f tmp_clean tmp_new begins ends
    is_allowed_service "$svc" || die "service not allowed: $svc"
    f="$PAM_DIR/$svc"
    [[ -f "$f" ]] || die "file not found: $f"
    pam_module_installed || die "pam_u2f.so is not installed"

    begins=$(grep -cxF "$PAM_BEGIN" "$f")
    ends=$(grep -cxF "$PAM_END" "$f")
    [[ "$begins" == "$ends" ]] || die "$f has unbalanced yubikey-llt markers: fix it by hand"

    tmp_clean=$(mktemp) && tmp_new=$(mktemp) || die "mktemp failed"
    strip_block "$f" > "$tmp_clean"

    if grep -q 'pam_u2f\.so' "$tmp_clean"; then
        rm -f "$tmp_clean" "$tmp_new"
        die "$f already contains a pam_u2f line not created by this tool: nothing changed"
    fi

    # Insert our block right before the line that pulls in the main password stack,
    # so that checks placed above it (pam_nologin, "user != root", ...) stay in force.
    if ! awk -v b="$PAM_BEGIN" -v l="$PAM_LINE" -v e="$PAM_END" '
        !done && ($0 ~ /^[ \t]*@include[ \t]+common-auth([ \t]|$)/ ||
                  $0 ~ /^[ \t]*auth[ \t]+(include|substack)[ \t]+(common-auth|system-auth|password-auth|system-login|system-local-login)([ \t]|$)/) {
            print b; print l; print e; done = 1
        }
        { print }
        END { exit (done ? 0 : 3) }
    ' "$tmp_clean" > "$tmp_new"; then
        rm -f "$tmp_clean" "$tmp_new"
        die "no main auth line found in $f: nothing changed"
    fi

    if cmp -s "$tmp_new" "$f"; then
        rm -f "$tmp_clean" "$tmp_new"
        echo "already configured: $f"
        return 0
    fi

    backup_file "$f"
    write_in_place "$tmp_new" "$f"
    rm -f "$tmp_clean" "$tmp_new"
    grep -qxF "$PAM_LINE" "$f" || die "verification failed: $f"
    echo "configured: $f"
}

root_pam_remove() {
    local svc=$1 f tmp begins ends
    is_allowed_service "$svc" || die "service not allowed: $svc"
    f="$PAM_DIR/$svc"
    [[ -f "$f" ]] || { echo "not present: $f"; return 0; }
    if ! grep -qxF "$PAM_BEGIN" "$f" && ! grep -qxF "$LEGACY_PAM_LINE" "$f"; then
        echo "not configured: $f"
        return 0
    fi
    begins=$(grep -cxF "$PAM_BEGIN" "$f")
    ends=$(grep -cxF "$PAM_END" "$f")
    [[ "$begins" == "$ends" ]] || die "$f has unbalanced yubikey-llt markers: fix it by hand"

    tmp=$(mktemp) || die "mktemp failed"
    strip_block "$f" > "$tmp" || { rm -f "$tmp"; die "cannot read $f"; }
    backup_file "$f"
    write_in_place "$tmp" "$f"
    rm -f "$tmp"
    if grep -qxF "$PAM_BEGIN" "$f" || grep -qxF "$LEGACY_PAM_LINE" "$f"; then
        die "verification failed: $f"
    fi
    echo "removed from: $f"
}

root_main() {
    [[ $EUID -eq 0 ]] || die "the root helper must run as root"
    local action=${1:-}
    shift || true
    case "$action" in
        install-packages) root_install_packages "${1:-}" ;;
        setup-udev)       root_setup_udev ;;
        remove-udev)      root_remove_udev ;;
        save-key)         root_save_key "${1:-}" "${2:-}" "${3:-}" ;;
        remove-key)       root_remove_key "${1:-}" ;;
        pam-add)          root_pam_add "${1:-}" ;;
        pam-remove)       root_pam_remove "${1:-}" ;;
        *)                die "unknown action: $action" ;;
    esac
}

# ==============================================================================
# USER INTERFACE (runs as the normal user)
# ==============================================================================

# --- Default English strings (overridden by lang/lang_xx.sh) ---
MSG_TITLE="YubiKey-LLT"
MSG_MENU_TEXT="Choose an action:"
MSG_MENU_COLUMN="Action"
OPT_INSTALL="Install and configure"
OPT_BACKUP_KEY="Add a backup key"
OPT_REINSTALL="Register the key again"
OPT_STATUS="Check status"
OPT_RESTORE="Restore (uninstall)"
OPT_EXIT="Exit"
MSG_NEED_ZENITY="zenity is not installed. Install it first (apt, dnf or pacman install zenity)."
MSG_RUN_AS_USER="Run this script as a normal user, without sudo. It asks for your password in the terminal when needed."
MSG_NEED_TERMINAL="Start this script from a terminal: the YubiKey PIN is typed there."
MSG_OS_UNSUPPORTED="Unsupported operating system:"
MSG_CONFIRM_INSTALL="This installs pam-u2f, registers your YubiKey and enables it for sudo. The login screen is configured only after a successful test. Your password keeps working. Continue?"
MSG_SUDO_TERMINAL="Type your password in the terminal to continue."
MSG_SUDO_FAIL="Could not get administrator rights (sudo)."
MSG_PKG_INSTALLING="Installing packages..."
MSG_PKG_FAIL="Package installation failed. Nothing was changed in the system configuration."
MSG_UDEV_CONFIG="Configuring hardware permissions (udev)..."
MSG_UDEV_FAIL="Could not configure the udev rule for the login screen."
MSG_REGISTER_HINT="Look at the terminal: type the FIDO2 PIN of your YubiKey when asked, then touch the key when it blinks."
MSG_REGISTER_TERMINAL="Type the FIDO2 PIN of your YubiKey, then touch the key when it blinks."
MSG_REGISTER_FAIL="Key registration failed. Check that the YubiKey is plugged in and has a FIDO2 PIN (set it with: ykman fido access change-pin)."
MSG_SAVE_KEY_FAIL="Could not save the key."
MSG_PAM_MODIFY="Updating the PAM configuration..."
MSG_PAM_FAIL="Could not update the PAM configuration. The file was left unchanged."
MSG_TEST_INTRO="Now let's test sudo. Look at the terminal: type the YubiKey PIN and touch the key."
MSG_TEST_TERMINAL="Test: sudo should ask for the YubiKey PIN, then for a touch."
MSG_TEST_QUESTION="Did sudo ask for the YubiKey PIN and a touch, and did it succeed?"
MSG_TEST_FAILED="The YubiKey line for sudo was removed. Your system is as it was before."
MSG_DM_QUESTION="sudo works with the YubiKey. Enable it for the login and lock screen too?"
MSG_DM_NONE="No supported login screen was found. Only sudo was configured."
MSG_SUCCESS="Done."
MSG_FINAL_TIPS="Your password still works as an alternative. Add a backup key from the menu in case you lose this one."
MSG_NO_KEY_YET="Register your main key first (Install and configure)."
MSG_CONFIRM_REINSTALL="Register the key again? The keys currently registered for this user will be replaced."
MSG_CONFIRM_RESTORE="Remove the YubiKey configuration from sudo and the login screen? Backups stay in /var/backups/yubikey-llt."
MSG_REMOVE_KEYS_QUESTION="Also delete the keys registered for this user?"
MSG_RESTORE_DONE="YubiKey configuration removed."
MSG_RESTORE_FAIL="Restore did not complete."
MSG_DETAILS="Details:"
MSG_INTEGRITY_TITLE="Integrity check"
MSG_CHECKING="Fetching the official hash from GitHub..."
MSG_HASH_LOCAL="Local hash (this file): "
MSG_HASH_REMOTE="Online hash (GitHub):  "
MSG_HASH_OK="The hashes match: this is the official version."
MSG_HASH_MISMATCH="WARNING: the hashes do NOT match. This file differs from the official version (modified, corrupted or outdated)."
MSG_HASH_OFFLINE="not available (no connection or file not found): online check impossible"
MSG_VERIFY_YOURSELF="For maximum safety, compare the local hash above yourself with the one published on GitHub:"
MSG_PRESS_ENTER="Press Enter to continue..."
MSG_PROCEED_ANYWAY="Do you want to continue anyway? [y/N]"
MSG_YES_KEY="y"
MSG_ABORTED="Stopped. Nothing was changed."
STATUS_PAM_MODULE="pam_u2f module"
STATUS_KEYS="Keys registered for"
STATUS_INSTALLED="installed"
STATUS_MISSING="not installed"
STATUS_ENABLED="enabled"
STATUS_DISABLED="not enabled"

# Load a language file WITHOUT executing it: only lines of the form
#   MSG_NAME="text"   (also OPT_ and STATUS_)
# are read, and the text may not contain $, ` or ".
load_lang() {
    local code file line re
    code=${LC_ALL:-${LC_MESSAGES:-${LANG:-en}}}
    code=${code%%_*}
    code=${code%%.*}
    file="$LANG_DIR/lang_${code}.sh"
    [[ -f "$file" ]] || file="$LANG_DIR/lang_en.sh"
    [[ -f "$file" ]] || return 0
    re='^((MSG|OPT|STATUS)_[A-Z0-9_]+)="([^"`$]*)"[[:space:]]*$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        if [[ "$line" =~ $re ]]; then
            printf -v "${BASH_REMATCH[1]}" '%s' "${BASH_REMATCH[3]}"
        fi
    done < "$file"
}

# Escape text for zenity (Pango markup).
esc() {
    local s=$1
    s=${s//&/&amp;}
    s=${s//</&lt;}
    s=${s//>/&gt;}
    printf '%s' "$s"
}

ui_info()  { zenity --info     --title="$MSG_TITLE" --width=480 --text="$1" 2>/dev/null; }
ui_error() { zenity --error    --title="$MSG_TITLE" --width=480 --text="$1" 2>/dev/null; }
ui_ask()   { zenity --question --title="$MSG_TITLE" --width=480 --text="$1" 2>/dev/null; }

# Show an error with the last lines of the log.
ui_error_log() {
    ui_error "$1"$'\n\n'"$MSG_DETAILS"$'\n'"$(esc "$(tail -n 12 "$LOG_FILE" 2>/dev/null)")"
}

# ==============================================================================
# INTEGRITY CHECK (runs at every start, in the terminal, before the menu)
# Computes the SHA-256 of this script and compares it with the official hash
# published on GitHub (yubikey_signature.txt). Both are printed on screen:
#   green = they match; red = local file differs from the official version.
# If they differ, or GitHub cannot be reached, the user is asked whether to
# continue (default: no). The user is also invited to compare the hash by hand
# on the GitHub page: a tampered script could fake this output, the manual
# comparison cannot be faked.
# ==============================================================================

check_integrity() {
    local local_hash remote_hash="" tmp green="" red="" yellow="" bold="" reset="" answer
    if [[ -t 1 ]]; then
        green=$'\e[1;32m'; red=$'\e[1;31m'; yellow=$'\e[1;33m'; bold=$'\e[1m'; reset=$'\e[0m'
    fi

    local_hash=$(sha256sum "$SCRIPT_PATH" | awk '{ print $1 }')

    echo
    echo "${bold}=== $MSG_INTEGRITY_TITLE ===${reset}"
    echo "$MSG_CHECKING"
    tmp=$(mktemp)
    if curl -fsSL --proto '=https' --connect-timeout 5 --max-time 15 -o "$tmp" "$REMOTE_SIG_URL" 2>/dev/null; then
        remote_hash=$(tr -d '[:space:]' < "$tmp")
    fi
    rm -f "$tmp"

    if [[ -z "$remote_hash" ]]; then
        echo "$MSG_HASH_LOCAL  $local_hash"
        echo "$MSG_HASH_REMOTE  ${yellow}$MSG_HASH_OFFLINE${reset}"
    elif [[ "$local_hash" == "$remote_hash" ]]; then
        echo "$MSG_HASH_LOCAL  ${green}$local_hash${reset}"
        echo "$MSG_HASH_REMOTE  ${green}$remote_hash${reset}"
        echo "${green}$MSG_HASH_OK${reset}"
    else
        echo "$MSG_HASH_LOCAL  ${red}$local_hash${reset}"
        echo "$MSG_HASH_REMOTE  $remote_hash"
        echo "${red}$MSG_HASH_MISMATCH${reset}"
    fi
    echo
    echo "$MSG_VERIFY_YOURSELF"
    echo "  $REMOTE_SIG_PAGE"
    echo

    if [[ -n "$remote_hash" && "$local_hash" == "$remote_hash" ]]; then
        read -r -p "$MSG_PRESS_ENTER " _
        return 0
    fi
    read -r -p "$MSG_PROCEED_ANYWAY " answer
    case "${answer,,}" in
        "${MSG_YES_KEY,,}"|y|yes) return 0 ;;
        *) echo "$MSG_ABORTED"; exit 1 ;;
    esac
}

show_menu() {
    zenity --list --title="$MSG_TITLE" --text="$MSG_MENU_TEXT" \
        --column="$MSG_MENU_COLUMN" --hide-header --width=480 --height=380 \
        "$OPT_INSTALL" "$OPT_BACKUP_KEY" "$OPT_REINSTALL" "$OPT_STATUS" "$OPT_RESTORE" "$OPT_EXIT" \
        2>/dev/null
}

# Run the root helper. Output goes to $LOG_FILE.
as_root() {
    # shellcheck disable=SC2024  # the log file belongs to the user on purpose
    sudo -- bash "$SCRIPT_PATH" --root "$@" >>"$LOG_FILE" 2>&1
}

# Run a command while showing a pulsating progress dialog; returns the command's exit code.
with_progress() {
    local text=$1 rc_file rc
    shift
    rc_file=$(mktemp)
    { "$@"; echo $? > "$rc_file"; } | zenity --progress --pulsate --auto-close --no-cancel \
        --title="$MSG_TITLE" --text="$text" --width=480 2>/dev/null
    rc=$(cat "$rc_file" 2>/dev/null)
    rm -f "$rc_file"
    return "${rc:-1}"
}

# Ask for the sudo password once, in the terminal, before any dialog that needs it.
ensure_sudo() {
    echo
    echo ">>> $MSG_SUDO_TERMINAL"
    if ! sudo -v; then
        ui_error "$MSG_SUDO_FAIL"
        return 1
    fi
}

detect_system() {
    local id like x
    [[ -r /etc/os-release ]] || return 1
    id=$(. /etc/os-release && echo "${ID:-}")
    like=$(. /etc/os-release && echo "${ID_LIKE:-}")
    OS_ID=$id
    FAMILY=""
    for x in $id $like; do
        case "$x" in
            debian|ubuntu) FAMILY=debian; break ;;
            fedora)        FAMILY=fedora; break ;;
            arch)          FAMILY=arch;   break ;;
        esac
    done
    [[ -n "$FAMILY" ]]
}

detect_dm() {
    local unit="" p
    if [[ -e /etc/systemd/system/display-manager.service ]]; then
        unit=$(basename "$(readlink -f /etc/systemd/system/display-manager.service)" .service)
    fi
    if [[ -z "$unit" ]]; then
        for p in cosmic-greeter gdm gdm3 sddm lightdm; do
            if pgrep -x "$p" >/dev/null 2>&1; then unit=$p; break; fi
        done
    fi
    case "$unit" in
        gdm|gdm3)       DM_PAM="gdm-password" ;;
        lightdm)        DM_PAM="lightdm" ;;
        sddm)           DM_PAM="sddm" ;;
        cosmic-greeter) DM_PAM="cosmic-greeter" ;;
        *)              DM_PAM="" ;;
    esac
    [[ -n "$DM_PAM" && ! -f "$PAM_DIR/$DM_PAM" ]] && DM_PAM=""
    DM_NAME=$unit
}

user_has_key() {
    [[ -r "$AUTHFILE" ]] && awk -F: -v u="$CURRENT_USER" '$1 == u { found = 1 } END { exit !found }' "$AUTHFILE"
}

# Register a key with pamu2fcfg (in the terminal) and save it.  $1 = replace | append
register_key() {
    local mode=$1 out
    local args=(-u "$CURRENT_USER" -o "$U2F_ORIGIN" -i "$U2F_ORIGIN" -N)
    [[ "$mode" == "append" ]] && args+=(-n)

    ui_info "$MSG_REGISTER_HINT"
    echo
    echo ">>> $MSG_REGISTER_TERMINAL"
    if ! out=$(pamu2fcfg "${args[@]}") || [[ -z "$out" ]]; then
        ui_error "$MSG_REGISTER_FAIL"
        return 1
    fi
    ensure_sudo || return 1
    if ! as_root save-key "$CURRENT_USER" "$mode" "$out"; then
        ui_error_log "$MSG_SAVE_KEY_FAIL"
        return 1
    fi
}

# Ask the user to test sudo in the terminal. Removes the sudo line if the test fails.
test_sudo() {
    ui_info "$MSG_TEST_INTRO"
    echo
    echo ">>> $MSG_TEST_TERMINAL"
    sudo -k
    sudo -v
    if ui_ask "$MSG_TEST_QUESTION"; then
        return 0
    fi
    ensure_sudo && as_root pam-remove sudo
    ui_error "$MSG_TEST_FAILED"
    return 1
}

enable_login_screen() {
    local svc
    if [[ -z "$DM_PAM" ]]; then
        ui_info "$MSG_DM_NONE"
        return 0
    fi
    ui_ask "$MSG_DM_QUESTION ($DM_NAME)" || return 0
    ensure_sudo || return 1
    if ! with_progress "$MSG_PAM_MODIFY" as_root pam-add "$DM_PAM"; then
        ui_error_log "$MSG_PAM_FAIL"
        return 1
    fi
    for svc in $LOCK_SERVICES; do
        [[ -f "$PAM_DIR/$svc" ]] && as_root pam-add "$svc"
    done
    return 0
}

do_install() {
    ui_ask "$MSG_CONFIRM_INSTALL" || return 0
    ensure_sudo || return 1

    if ! with_progress "$MSG_PKG_INSTALLING" as_root install-packages "$FAMILY"; then
        ui_error_log "$MSG_PKG_FAIL"
        return 1
    fi
    if [[ "$DM_PAM" == "cosmic-greeter" ]]; then
        if ! with_progress "$MSG_UDEV_CONFIG" as_root setup-udev; then
            ui_error_log "$MSG_UDEV_FAIL"
            return 1
        fi
    fi

    register_key replace || return 1

    ensure_sudo || return 1
    if ! with_progress "$MSG_PAM_MODIFY" as_root pam-add sudo; then
        ui_error_log "$MSG_PAM_FAIL"
        return 1
    fi

    test_sudo || return 1
    enable_login_screen || return 1
    ui_info "$MSG_SUCCESS"$'\n\n'"$MSG_FINAL_TIPS"
}

do_backup_key() {
    if ! user_has_key; then
        ui_error "$MSG_NO_KEY_YET"
        return 1
    fi
    register_key append && ui_info "$MSG_SUCCESS"
}

do_reinstall() {
    ui_ask "$MSG_CONFIRM_REINSTALL" || return 0
    register_key replace || return 1
    ensure_sudo || return 1
    if ! with_progress "$MSG_PAM_MODIFY" as_root pam-add sudo; then
        ui_error_log "$MSG_PAM_FAIL"
        return 1
    fi
    ui_info "$MSG_SUCCESS"
}

do_status() {
    local text svc module keys
    if find /usr/lib /usr/lib64 /lib /lib64 -maxdepth 3 -name pam_u2f.so 2>/dev/null | grep -q .; then
        module=$STATUS_INSTALLED
    else
        module=$STATUS_MISSING
    fi
    keys=0
    if [[ -r "$AUTHFILE" ]]; then
        keys=$(awk -F: -v u="$CURRENT_USER" '$1 == u { print NF - 1 }' "$AUTHFILE")
        keys=${keys:-0}
    fi
    text="$STATUS_PAM_MODULE: $module"$'\n'"$STATUS_KEYS $CURRENT_USER: $keys"$'\n'
    for svc in $ALLOWED_SERVICES; do
        [[ -f "$PAM_DIR/$svc" ]] || continue
        if grep -qxF "$PAM_BEGIN" "$PAM_DIR/$svc"; then
            text+=$'\n'"$svc: $STATUS_ENABLED"
        else
            text+=$'\n'"$svc: $STATUS_DISABLED"
        fi
    done
    ui_info "$(esc "$text")"
}

do_restore() {
    local svc failed=0
    ui_ask "$MSG_CONFIRM_RESTORE" || return 0
    ensure_sudo || return 1
    for svc in $ALLOWED_SERVICES; do
        as_root pam-remove "$svc" || failed=1
    done
    as_root remove-udev || failed=1
    if user_has_key && ui_ask "$MSG_REMOVE_KEYS_QUESTION"; then
        ensure_sudo && as_root remove-key "$CURRENT_USER" || failed=1
    fi
    if [[ $failed -eq 0 ]]; then
        ui_info "$MSG_RESTORE_DONE"
    else
        ui_error_log "$MSG_RESTORE_FAIL"
    fi
}

main() {
    load_lang

    if ! command -v zenity >/dev/null 2>&1; then
        echo "$MSG_NEED_ZENITY" >&2
        exit 1
    fi
    if [[ $EUID -eq 0 ]]; then
        echo "$MSG_RUN_AS_USER" >&2
        ui_error "$MSG_RUN_AS_USER"
        exit 1
    fi
    if [[ ! -t 0 || ! -t 1 ]]; then
        ui_error "$MSG_NEED_TERMINAL"
        exit 1
    fi

    CURRENT_USER=$(id -un)
    LOG_FILE=$(mktemp -t yubikey-llt.XXXXXX)
    trap 'rm -f "$LOG_FILE"' EXIT

    check_integrity

    if ! detect_system; then
        ui_error "$MSG_OS_UNSUPPORTED ${OS_ID:-?}"
        exit 1
    fi
    detect_dm

    local choice
    while true; do
        choice=$(show_menu) || break
        case "$choice" in
            "$OPT_INSTALL")    do_install ;;
            "$OPT_BACKUP_KEY") do_backup_key ;;
            "$OPT_REINSTALL")  do_reinstall ;;
            "$OPT_STATUS")     do_status ;;
            "$OPT_RESTORE")    do_restore ;;
            "$OPT_EXIT"|"")    break ;;
        esac
        : > "$LOG_FILE"
    done
}

# --- START ---
if [[ "${1:-}" == "--root" ]]; then
    shift
    root_main "$@"
    exit $?
fi
main "$@"
