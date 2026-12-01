#!/usr/bin/env bash
# ==============================================================================
# Project:     YubiKey-LLT (YubiKey Linux Login Tool)
# Author:      AlexS381 & AI Assistant
# Description: Enable YubiKey FIDO2 + PIN authentication (pam_u2f) for sudo
#              and for the login / lock screen.
# Usage:       ./Yubiko_login_install.sh   (from a terminal, WITHOUT sudo)
#
# Structure
# - User part: integrity check, status summary, menu (zenity or terminal).
# - Root part: every operation runs as root through a single sudo call
#   ("--root-ui <action> <user> <language>") and talks to the user in the
#   terminal with numbered steps. Technical output goes to the log file.
# - PAM edits are surgical: the YubiKey lines are wrapped between two marker
#   comments and only that block is ever changed or removed.
# - Access modes (same mode for sudo and the login screen):
#     1 = YubiKey OR password   2 = YubiKey AND password   3 = YubiKey only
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

# --- SYSTEM PATHS ---
PAM_DIR="/etc/pam.d"
AUTHFILE="/etc/Yubico/u2f_keys"
BACKUP_DIR="/var/backups/yubikey-llt"
STATE_DIR="/var/lib/yubikey-llt"
STATE_FILE="$STATE_DIR/state"
LOG_FILE="/var/log/yubikey-llt.log"
UDEV_RULE="/etc/udev/rules.d/70-yubikey-llt.rules"
LEGACY_UDEV_RULE="/etc/udev/rules.d/70-yubikey-greeter.rules"

# --- PAM ---
U2F_ORIGIN="pam://yubikey-llt"
U2F_OPTS="authfile=$AUTHFILE cue origin=$U2F_ORIGIN appid=$U2F_ORIGIN pinverification=1"
PAM_BEGIN="# yubikey-llt: begin"
PAM_END="# yubikey-llt: end"
# Line written by the first version of this tool, without markers.
LEGACY_PAM_LINE="auth sufficient pam_u2f.so cue pinverification=1"
# The only PAM services this tool modifies on the running system.
ALLOWED_SERVICES="sudo gdm-password lightdm sddm cosmic-greeter cinnamon-screensaver"
# Lock screens with their own PAM file, configured together with the login screen.
LOCK_SERVICES="cinnamon-screensaver"
# Users with a registered key are members of this group; the PAM block applies only to them.
KEY_GROUP="yubikey-llt"

# ==============================================================================
# TEXTS - English defaults, overridden by lang/lang_xx.sh
# ==============================================================================
MSG_TITLE="YubiKey-LLT"
MSG_MENU_TEXT="Choose an action. The operation continues in the terminal."
MSG_MENU_COLUMN="Action"
MSG_MENU_PROMPT="Choose a number:"
OPT_INSTALL="Install / complete the installation"
OPT_BACKUP_KEY="Add a backup key"
OPT_REINSTALL="Register the main key again"
OPT_MODE="Change access mode"
OPT_STATUS="Show status"
OPT_RESTORE="Uninstall"
OPT_EMERGENCY="Emergency restore (from a live system)"
OPT_EXIT="Exit"
MSG_YN_DEFAULT_YES="[Y/n]"
MSG_YN_DEFAULT_NO="[y/N]"
MSG_YES_KEY="y"
MSG_PRESS_ENTER="Press Enter to continue..."
MSG_BACK_TO_MENU="Press Enter to go back to the menu..."
MSG_ABORTED="Stopped. Nothing was changed."
MSG_CANCELLED="Operation cancelled."
MSG_RETRY="Try again?"
MSG_LOG_HINT="Technical details are in the log:"
MSG_RUN_AS_USER="Run this script as a normal user, without sudo. It asks for administrator rights when needed."
MSG_NEED_TERMINAL="Start this script from a terminal: PIN and confirmations are typed there."
MSG_OS_UNSUPPORTED="Unsupported operating system:"
MSG_SUDO_FAILED="Administrator rights (sudo) were not granted. In mode 2 (YubiKey and password) and mode 3 (YubiKey only) sudo requires the YubiKey."
MSG_ROOT_ONLY="This part must run as root."
MSG_UNKNOWN_USER="Unknown user:"

MSG_INTEGRITY_TITLE="Integrity check"
MSG_CHECKING="Fetching the official hash from GitHub..."
MSG_HASH_LOCAL="Local hash (this file): "
MSG_HASH_REMOTE="Online hash (GitHub):  "
MSG_HASH_OK="The hashes match: this is the official version."
MSG_HASH_MISMATCH="WARNING: the hashes do NOT match. This file differs from the official version (modified, corrupted or outdated)."
MSG_HASH_OFFLINE="not available (no connection or file not found): online check impossible"
MSG_VERIFY_YOURSELF="For maximum safety, compare the local hash above yourself with the one published on GitHub:"
MSG_PROCEED_ANYWAY="Do you want to continue anyway?"

MSG_STATUS_TITLE="Current status"
MSG_STATUS_INSTALL="Installation"
MSG_STATUS_COMPLETE="Complete"
MSG_STATUS_NOT_INSTALLED="Not installed"
MSG_STATUS_PARTIAL="Incomplete"
MSG_STATUS_PACKAGES="Packages (pam-u2f)"
MSG_STATUS_KEYS="Registered keys for"
MSG_STATUS_SUDO="sudo"
MSG_STATUS_LOGIN="Login screen"
MSG_STATUS_ACTIVE="active"
MSG_STATUS_INACTIVE="not active"
MSG_STATUS_INSTALLED="installed"
MSG_STATUS_MISSING="not installed"
MSG_STATUS_NO_DM="no supported login screen found"
MSG_STATUS_MODE="mode"
MSG_MODE_NAME_1="YubiKey or password"
MSG_MODE_NAME_2="YubiKey and password"
MSG_MODE_NAME_3="YubiKey only"
MSG_STATUS_KEY_INSERTED="Inserted YubiKey"
MSG_STATUS_NO_KEY_INSERTED="none"
MSG_STATUS_MODEL="Model"
MSG_STATUS_SERIAL="Serial number"
MSG_STATUS_FIRMWARE="Firmware"
MSG_INCOMPLETE="The installation is NOT complete."
MSG_COMPLETE_NOW="Complete the installation now?"
MSG_INCOMPLETE_FIRST="Complete the installation first (menu: Install / complete the installation)."
MSG_LIVE_DETECTED="Live system detected: only the emergency restore is available here."
MSG_LIVE_START="Start the emergency restore now?"

MSG_STEP="Step"
MSG_INSTALL_TITLE="Installation"
MSG_STEP_PACKAGES="Installing the required packages"
MSG_PACKAGES_PRESENT="All required packages are already installed."
MSG_PACKAGES_INSTALLING="Installing:"
MSG_PACKAGES_OK="Packages installed."
MSG_PACKAGES_FAIL="Package installation failed. Nothing else was changed."
MSG_STEP_UDEV="Hardware permissions for the login screen (udev)"
MSG_UDEV_NOT_NEEDED="Not needed on this system."
MSG_UDEV_OK="udev rule installed."
MSG_UDEV_FAIL="Could not install the udev rule."
MSG_STEP_KEY="Registering the YubiKey"
MSG_KEY_ALREADY="Keys already registered for this user:"
MSG_STEP_SUDO="Enabling the YubiKey for sudo"
MSG_SUDO_ALREADY="sudo is already configured in"
MSG_STEP_LOGIN="Enabling the YubiKey for the login and lock screen"
MSG_LOGIN_ALREADY="The login screen is already configured."
MSG_LOGIN_QUESTION="sudo works with the YubiKey. Enable it for the login and lock screen too?"
MSG_LOGIN_SKIPPED="Login screen not configured. You can do it later from the menu (Install / complete the installation)."
MSG_LOGIN_NONE="No supported login screen was found: only sudo is configured."
MSG_LOGIN_OK="Login and lock screen configured:"
MSG_INSTALL_DONE="Installation complete."
MSG_BACKUP_SUGGEST="Recommended: add a backup key from the menu, in case you lose this one."
MSG_PAM_FAIL="Could not update the PAM file. The file was left unchanged:"

MSG_INSERT_KEY="Insert the YubiKey..."
MSG_KEY_DETECTED="YubiKey detected."
MSG_KEY_NOT_DETECTED="No YubiKey detected."
MSG_REMOVE_KEY="Remove the YubiKey..."
MSG_KEY_REMOVED="YubiKey removed."
MSG_ONLY_ONE_KEY="More than one key is inserted: leave only one."
MSG_ENTER_PIN="Type the FIDO2 PIN of the YubiKey when asked below."
MSG_TOUCH_KEY="Then touch the YubiKey when it blinks."
MSG_KEY_REGISTERED="Key registered"
MSG_REGISTER_FAIL="Key registration failed."
MSG_SAVE_KEY_FAIL="Could not save the key."
MSG_PIN_RETRIES="PIN attempts left:"
MSG_PIN_LOW_WARNING="WARNING: after 8 wrong PINs in total the PIN is blocked for good. Unblocking it requires a FIDO2 reset, which deletes ALL registrations on the key (this computer and websites)."
MSG_PIN_BLOCKED="The PIN of this YubiKey is blocked. Only a FIDO2 reset can unblock it, and the reset deletes all registrations on the key."
MSG_PIN_WRONG="Wrong PIN."
MSG_PIN_REPLUG="3 wrong PINs in a row: the key refuses further attempts until it is removed and inserted again."
MSG_PIN_NOT_SET="This YubiKey has no FIDO2 PIN. A PIN is required."
MSG_PIN_SET_NOW="Set the PIN now?"
MSG_PIN_SET_HINT="Choose a PIN of at least 4 characters and type it twice below."
MSG_PIN_SET_OK="PIN set."
MSG_PIN_SET_FAIL="Could not set the PIN."
MSG_PIN_NO_TOOL="Neither fido2-token nor ykman is available to set the PIN."
MSG_OP_FAILED="The operation failed."

MSG_TEST_TITLE="sudo test"
MSG_TEST_INTRO="sudo will now ask for authentication, exactly as it will from now on."
MSG_TEST_OK="sudo test passed."
MSG_TEST_FAIL="sudo test failed."
MSG_TEST_QUESTION_MODE1="Did sudo ask for the YubiKey PIN and a touch (and not for the password)?"
MSG_ROLLBACK_DONE="The previous configuration of sudo was restored."

MSG_BACKUP_TITLE="Add a backup key"
MSG_NEED_MAIN_KEY="Register the main key first."
MSG_BACKUP_REMOVE_FIRST="Remove the first key and insert the backup key."
MSG_BACKUP_DONE="Backup key added. Registered keys:"
MSG_REREG_TITLE="Register the main key again"
MSG_REREG_CONFIRM="All keys registered for this user will be replaced by the key you insert now. Continue?"
MSG_REREG_MODE_BLOCK="In mode 2 (YubiKey and password) or 3 (YubiKey only) the keys cannot be replaced: switch to mode 1 (YubiKey or password) first."
MSG_REREG_DONE="Key registered again. Register a backup key again too."

MSG_MODE_TITLE="Change access mode"
MSG_MODE_CURRENT="Current mode:"
MSG_MODE_1="1. YubiKey OR password: PIN and touch of the key, or the account password instead. If the key is missing or fails, the password is asked."
MSG_MODE_2="2. YubiKey AND password: PIN and touch of the key first, then the account password as well. Without the key, access is denied even with the right password."
MSG_MODE_3="3. YubiKey only: PIN and touch of the key. The password is not accepted. Without the key, access is denied."
MSG_MODE_APPLIES="The mode applies to sudo and to the login and lock screen together."
MSG_MODE_CHOOSE="Choose the mode (1, 2 or 3), or Enter to cancel:"
MSG_MODE_SAME="This is already the current mode."
MSG_MODE_NEED_BACKUP="Mode 2 (YubiKey and password) and mode 3 (YubiKey only) require a backup key already registered (at least 2 keys). Add one from the menu first."
MSG_MODE_WARN_TITLE="READ CAREFULLY"
MSG_MODE_WARN_1="Without a working YubiKey you will not be able to use sudo, and you will not be able to log in from the login screen."
MSG_MODE_WARN_2="The text console (Ctrl+Alt+F3) is NOT a way out: it accepts the password to log in, but sudo still requires the key, so you cannot undo the change from there."
MSG_MODE_WARN_3="The only way out without a key is the emergency restore: start the computer from a live USB, run this script and choose Emergency restore."
MSG_MODE_WARN_USERS="These users have no registered key: for them sudo and the login screen keep asking for the password only:"
MSG_MODE_CONFIRM="Do you want to switch to this mode?"
MSG_MODE_TEST_FIRST="The mode is applied to sudo first and tested. If the test fails it is undone automatically."
MSG_MODE_DONE="Access mode changed to"

MSG_RESTORE_TITLE="Uninstall"
MSG_RESTORE_CONFIRM="Remove the YubiKey configuration from sudo and from the login screen? Backups stay in /var/backups/yubikey-llt."
MSG_RESTORE_PAM_OK="YubiKey lines removed from:"
MSG_REMOVE_KEYS_QUESTION="Also delete the keys registered for this user?"
MSG_KEYS_REMOVED="Registered keys deleted."
MSG_REMOVE_PACKAGES_QUESTION="Do you want to remove the installed packages too?"
MSG_REMOVE_PACKAGES_LIST="Packages added by the installation:"
MSG_REMOVE_PACKAGES_NONE="No packages were added by the installation: nothing to remove."
MSG_PACKAGES_REMOVED="Packages removed."
MSG_PACKAGES_REMOVE_FAIL="Could not remove the packages."
MSG_RESTORE_DONE="Uninstall complete. The password works as before."
MSG_RESTORE_FAIL="Uninstall did not complete."

MSG_EMERG_TITLE="Emergency restore"
MSG_EMERG_NOT_LIVE="This works only from a live system: start the computer from a live USB, run this script there and choose Emergency restore."
MSG_EMERG_LIST="Partitions found:"
MSG_EMERG_CHOOSE="Number of the partition with the blocked system (Enter to cancel):"
MSG_EMERG_NONE="No suitable partition found."
MSG_EMERG_LUKS="Encrypted partition (LUKS): type the disk passphrase."
MSG_EMERG_LUKS_FAIL="Could not unlock the partition."
MSG_EMERG_LVM_CHOOSE="Logical volumes found. Number of the system volume:"
MSG_EMERG_MOUNT_FAIL="Could not mount the partition."
MSG_EMERG_NOT_ROOT="This partition does not contain a Linux system (/etc/pam.d not found)."
MSG_EMERG_FOUND="System found. Files with YubiKey lines:"
MSG_EMERG_NOTHING="No YubiKey lines found in this system."
MSG_EMERG_ACTION="What to do?"
MSG_EMERG_OPT_REMOVE="1. Remove the YubiKey lines (recommended)"
MSG_EMERG_OPT_ORIG="2. Put back the original copies from /var/backups/yubikey-llt"
MSG_EMERG_OPT_CANCEL="3. Cancel"
MSG_EMERG_NO_BACKUPS="No original copy found in /var/backups/yubikey-llt of that system"
MSG_EMERG_DONE="Done. Restart without the live USB and log in with your password."
MSG_EMERG_UNMOUNTED="Partition unmounted."

# Language code from the environment (it, en, ...).
lang_code() {
    local code=${LC_ALL:-${LC_MESSAGES:-${LANG:-en}}}
    code=${code%%_*}
    code=${code%%.*}
    [[ "$code" =~ ^[a-z]{2,3}$ ]] || code="en"
    echo "$code"
}

# Load a language file WITHOUT executing it: only lines of the form
#   MSG_NAME="text"   (also OPT_)
# are read, and the text may not contain $, ` or ".
load_lang() {
    local code=$1 file line re
    [[ "$code" =~ ^[a-z]{2,3}$ ]] || code="en"
    file="$LANG_DIR/lang_${code}.sh"
    [[ -f "$file" ]] || file="$LANG_DIR/lang_en.sh"
    [[ -f "$file" ]] || return 0
    re='^((MSG|OPT)_[A-Z0-9_]+)="([^"`$]*)"[[:space:]]*$'
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        if [[ "$line" =~ $re ]]; then
            printf -v "${BASH_REMATCH[1]}" '%s' "${BASH_REMATCH[3]}"
        fi
    done < "$file"
}

# ==============================================================================
# TERMINAL OUTPUT
# ==============================================================================
C_GREEN="" C_RED="" C_YELLOW="" C_BOLD="" C_RESET=""
init_colors() {
    if [[ -t 1 ]]; then
        C_GREEN=$'\e[1;32m'; C_RED=$'\e[1;31m'; C_YELLOW=$'\e[1;33m'; C_BOLD=$'\e[1m'; C_RESET=$'\e[0m'
    fi
}
say()   { echo "    $*"; }
ok()    { echo "    ${C_GREEN}✓ $*${C_RESET}"; }
warn()  { echo "    ${C_YELLOW}! $*${C_RESET}"; }
err()   { echo "    ${C_RED}✗ $*${C_RESET}"; }
alert() { echo "    ${C_RED}$*${C_RESET}"; }
title() { echo; echo "${C_BOLD}=== $* ===${C_RESET}"; }
step()  { echo; echo "${C_BOLD}[$MSG_STEP $1/$2] $3${C_RESET}"; }
log_hint() { say "$MSG_LOG_HINT $LOG_FILE"; }

# ask_yn "question" Y|N  -> 0 = yes. The capital letter is the default.
ask_yn() {
    local q=$1 def=$2 ans suffix
    if [[ "$def" == "Y" ]]; then suffix=$MSG_YN_DEFAULT_YES; else suffix=$MSG_YN_DEFAULT_NO; fi
    read -r -p "    $q $suffix " ans </dev/tty || ans=""
    ans=${ans,,}
    if [[ -z "$ans" ]]; then
        [[ "$def" == "Y" ]]
        return
    fi
    [[ "$ans" == "${MSG_YES_KEY,,}" || "$ans" == "y" || "$ans" == "yes" || "$ans" == "s" || "$ans" == "si" || "$ans" == "sì" ]]
}

pause() { read -r -p "    $1 " _ </dev/tty || true; }

# Technical output goes to the log, never on screen.
log_line() { echo "[$(date '+%F %T')] $*" >> "$LOG_FILE" 2>/dev/null; }
log_run()  { log_line "\$ $*"; "$@" >> "$LOG_FILE" 2>&1; }

# ==============================================================================
# SYSTEM DETECTION (read-only, used by both parts)
# ==============================================================================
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

is_live() {
    grep -qE '(boot=casper|boot=live|rd\.live\.image|root=live:|archisobasedir|archisolabel|archisosearchuuid)' /proc/cmdline 2>/dev/null && return 0
    [[ "$(findmnt -no FSTYPE / 2>/dev/null)" =~ ^(overlay|squashfs|aufs|tmpfs)$ ]]
}

pam_module_installed() {
    find /usr/lib /usr/lib64 /lib /lib64 -maxdepth 3 -name pam_u2f.so 2>/dev/null | grep -q .
}

# Number of credentials registered for a user in the central key file.
key_count() {
    local n=0
    [[ -r "$AUTHFILE" ]] && n=$(awk -F: -v u="$1" '$1 == u { print NF - 1 }' "$AUTHFILE" | head -n 1)
    echo "${n:-0}"
}

# Mode of the YubiKey block in a PAM file: 0 = none, 1, 2 or 3.
pam_file_mode() {
    local f=$1 block
    if [[ ! -r "$f" ]]; then echo 0; return; fi
    if ! grep -qxF "$PAM_BEGIN" "$f"; then
        if grep -qxF "$LEGACY_PAM_LINE" "$f"; then echo 1; else echo 0; fi
        return
    fi
    block=$(awk -v b="$PAM_BEGIN" -v e="$PAM_END" '$0 == b { on = 1; next } $0 == e { on = 0 } on' "$f")
    if grep -q 'pam_deny\.so' <<<"$block"; then
        echo 3
    elif grep -qE '^[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_u2f\.so' <<<"$block"; then
        echo 2
    else
        echo 1
    fi
}

current_mode() { pam_file_mode "$PAM_DIR/sudo"; }

login_mode() {
    if [[ -z "$DM_PAM" ]]; then echo 0; else pam_file_mode "$PAM_DIR/$DM_PAM"; fi
}

# State file: KEY=value lines, read with awk, never executed.
state_get() {
    local file=${2:-$STATE_FILE}
    [[ -r "$file" ]] || return 0
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$file"
}

# Model, firmware and serial number of the inserted YubiKeys, read with ykman.
# Skipped when ykman is not installed.
print_key_info() {
    local out line model fw serial
    command -v ykman >/dev/null 2>&1 || return 0
    out=$(timeout 10 ykman list 2>/dev/null)
    if [[ -z "$out" ]]; then
        say "$MSG_STATUS_KEY_INSERTED: $MSG_STATUS_NO_KEY_INSERTED"
        return 0
    fi
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        model=${line%% \[*}
        model=${model%% (*}
        fw="" serial=""
        [[ "$line" =~ \(([0-9]+\.[0-9]+\.[0-9]+)\) ]] && fw=${BASH_REMATCH[1]}
        [[ "$line" =~ Serial:[[:space:]]*([0-9]+) ]] && serial=${BASH_REMATCH[1]}
        say "$MSG_STATUS_KEY_INSERTED:"
        say "    $MSG_STATUS_MODEL: $model"
        [[ -n "$serial" ]] && say "    $MSG_STATUS_SERIAL: $serial"
        [[ -n "$fw" ]] && say "    $MSG_STATUS_FIRMWARE: $fw"
    done <<<"$out"
    return 0
}

# Mode number followed by its description, e.g. "mode 1 (YubiKey or password)".
mode_label() {
    local n=$1 name=""
    case "$n" in
        1) name=$MSG_MODE_NAME_1 ;;
        2) name=$MSG_MODE_NAME_2 ;;
        3) name=$MSG_MODE_NAME_3 ;;
    esac
    if [[ -n "$name" ]]; then echo "$MSG_STATUS_MODE $n ($name)"; else echo "$MSG_STATUS_MODE $n"; fi
}

# Prints the status summary. The first line is the overall installation state:
# complete, not installed or incomplete. Sets STATUS_INCOMPLETE=1 when the
# installation was started but is unfinished.
# The installation counts as started only when a key is registered or sudo /
# login screen is active: a state file holding only the list of packages kept
# after an uninstall does not count.
print_status() {
    local user=$1 keys mode lmode started=0 pkgs
    keys=$(key_count "$user")
    mode=$(current_mode)
    lmode=$(login_mode)
    if pam_module_installed; then pkgs=1; else pkgs=0; fi
    [[ "$keys" -gt 0 || "$mode" -gt 0 || "$lmode" -gt 0 ]] && started=1
    STATUS_INCOMPLETE=0
    if [[ $started -eq 1 ]]; then
        if [[ $pkgs -eq 0 || "$keys" -eq 0 || "$mode" -eq 0 ]] || [[ -n "$DM_PAM" && "$lmode" -eq 0 ]]; then
            STATUS_INCOMPLETE=1
        fi
    fi

    title "$MSG_STATUS_TITLE"
    if [[ $started -eq 0 ]]; then say "$MSG_STATUS_INSTALL: $MSG_STATUS_NOT_INSTALLED"
    elif [[ $STATUS_INCOMPLETE -eq 1 ]]; then say "$MSG_STATUS_INSTALL: ${C_YELLOW}$MSG_STATUS_PARTIAL${C_RESET}"
    else say "$MSG_STATUS_INSTALL: ${C_GREEN}$MSG_STATUS_COMPLETE${C_RESET}"; fi
    if [[ $pkgs -eq 1 ]]; then say "$MSG_STATUS_PACKAGES: ${C_GREEN}$MSG_STATUS_INSTALLED${C_RESET}"
    else say "$MSG_STATUS_PACKAGES: ${C_YELLOW}$MSG_STATUS_MISSING${C_RESET}"; fi
    if [[ "$keys" -gt 0 ]]; then say "$MSG_STATUS_KEYS $user: ${C_GREEN}$keys${C_RESET}"
    else say "$MSG_STATUS_KEYS $user: ${C_YELLOW}0${C_RESET}"; fi
    if [[ "$mode" -gt 0 ]]; then say "$MSG_STATUS_SUDO: ${C_GREEN}$MSG_STATUS_ACTIVE, $(mode_label "$mode")${C_RESET}"
    else say "$MSG_STATUS_SUDO: ${C_YELLOW}$MSG_STATUS_INACTIVE${C_RESET}"; fi
    if [[ -z "$DM_PAM" ]]; then say "$MSG_STATUS_LOGIN: $MSG_STATUS_NO_DM"
    elif [[ "$lmode" -gt 0 ]]; then say "$MSG_STATUS_LOGIN ($DM_NAME): ${C_GREEN}$MSG_STATUS_ACTIVE, $(mode_label "$lmode")${C_RESET}"
    else say "$MSG_STATUS_LOGIN ($DM_NAME): ${C_YELLOW}$MSG_STATUS_INACTIVE${C_RESET}"; fi
    print_key_info
}

# Asks whether to complete an unfinished installation: in a zenity window when
# the graphical interface is available, otherwise in the terminal.
ask_complete_now() {
    if has_display; then
        zenity --question --title="$MSG_TITLE" --width=420 \
            --text="$MSG_STATUS_INSTALL: $MSG_STATUS_PARTIAL\n\n$MSG_COMPLETE_NOW" 2>/dev/null
        return
    fi
    echo
    ask_yn "$MSG_COMPLETE_NOW" Y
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
    local local_hash remote_hash="" tmp
    local_hash=$(sha256sum "$SCRIPT_PATH" | awk '{ print $1 }')

    title "$MSG_INTEGRITY_TITLE"
    say "$MSG_CHECKING"
    tmp=$(mktemp)
    if curl -fsSL --proto '=https' --connect-timeout 5 --max-time 15 -o "$tmp" "$REMOTE_SIG_URL" 2>/dev/null; then
        remote_hash=$(tr -d '[:space:]' < "$tmp")
    fi
    rm -f "$tmp"

    if [[ -z "$remote_hash" ]]; then
        say "$MSG_HASH_LOCAL  $local_hash"
        say "$MSG_HASH_REMOTE  ${C_YELLOW}$MSG_HASH_OFFLINE${C_RESET}"
    elif [[ "$local_hash" == "$remote_hash" ]]; then
        say "$MSG_HASH_LOCAL  ${C_GREEN}$local_hash${C_RESET}"
        say "$MSG_HASH_REMOTE  ${C_GREEN}$remote_hash${C_RESET}"
        ok "$MSG_HASH_OK"
    else
        say "$MSG_HASH_LOCAL  ${C_RED}$local_hash${C_RESET}"
        say "$MSG_HASH_REMOTE  $remote_hash"
        alert "$MSG_HASH_MISMATCH"
    fi
    echo
    say "$MSG_VERIFY_YOURSELF"
    say "  $REMOTE_SIG_PAGE"
    echo

    if [[ -n "$remote_hash" && "$local_hash" == "$remote_hash" ]]; then
        pause "$MSG_PRESS_ENTER"
        return 0
    fi
    if ! ask_yn "$MSG_PROCEED_ANYWAY" N; then
        say "$MSG_ABORTED"
        exit 1
    fi
}

# ==============================================================================
# ROOT PART - file operations
# ==============================================================================

fail() { echo "ERROR: $*" >&2; return 1; }

# Copy a file to a backup folder. The first copy ever is kept as .orig.
backup_file() {
    local f=$1 dir=${2:-$BACKUP_DIR} name
    name=$(basename "$f")
    install -d -m 700 "$dir" || return 1
    [[ -e "$dir/$name.orig" ]] || cp -p "$f" "$dir/$name.orig" || return 1
    cp -p "$f" "$dir/$name.$(date +%Y%m%d-%H%M%S.%N)"
}

# Overwrite the content of $2 with $1, keeping owner, mode and SELinux label of $2.
write_in_place() { cat "$1" > "$2"; }

# Print a PAM file without the YubiKey block (and without the legacy line).
strip_block() {
    awk -v b="$PAM_BEGIN" -v e="$PAM_END" -v legacy="$LEGACY_PAM_LINE" '
        $0 == b { skip = 1; next }
        skip && $0 == e { skip = 0; next }
        skip { next }
        $0 == legacy { next }
        { print }
    ' "$1"
}

markers_balanced() {
    [[ "$(grep -cxF "$PAM_BEGIN" "$1")" == "$(grep -cxF "$PAM_END" "$1")" ]]
}

# The YubiKey block for a mode. The first line skips the block for users
# who are not in the KEY_GROUP group (users without a registered key), so
# they keep authenticating with the password only, in every mode.
#   1: sufficient          -> key, or the rest of the stack (password)
#   2: required            -> key, then the password as well
#   3: sufficient + deny   -> key, nothing else is accepted
pam_block() {
    echo "$PAM_BEGIN"
    case "$1" in
        1) echo "auth [success=ignore default=1] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth sufficient pam_u2f.so $U2F_OPTS" ;;
        2) echo "auth [success=ignore default=1] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth required pam_u2f.so $U2F_OPTS" ;;
        3) echo "auth [success=ignore default=2] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth sufficient pam_u2f.so $U2F_OPTS"
           echo "auth requisite pam_deny.so" ;;
    esac
    echo "$PAM_END"
}

# Keep the KEY_GROUP group in line with the key file: members = users with
# at least one registered key.
sync_key_group() {
    local u members
    getent group "$KEY_GROUP" >/dev/null || log_run groupadd -r "$KEY_GROUP" || return 1
    if [[ -r "$AUTHFILE" ]]; then
        awk -F: 'NF > 1 && $2 != "" { print $1 }' "$AUTHFILE" | while read -r u; do
            id -u "$u" >/dev/null 2>&1 || continue
            id -nG "$u" | tr ' ' '\n' | grep -qx "$KEY_GROUP" || log_run gpasswd -a "$u" "$KEY_GROUP"
        done
    fi
    members=$(getent group "$KEY_GROUP" | cut -d: -f4 | tr ',' ' ')
    for u in $members; do
        [[ "$(key_count "$u")" -gt 0 ]] || log_run gpasswd -d "$u" "$KEY_GROUP"
    done
    return 0
}

# Write the block for <mode> into a PAM file, replacing any previous block.
# The block goes right before the line that loads the main password stack, so
# that checks placed above it (pam_nologin, "user != root", ...) stay in force.
pam_set_mode() {
    local f=$1 mode=$2 backup_dir=${3:-$BACKUP_DIR} tmp_clean tmp_new tmp_block
    [[ "$mode" =~ ^[123]$ ]] || { fail "invalid mode: $mode"; return 1; }
    [[ -f "$f" ]] || { fail "file not found: $f"; return 1; }
    markers_balanced "$f" || { fail "$f has unbalanced yubikey-llt markers"; return 1; }

    tmp_clean=$(mktemp) && tmp_new=$(mktemp) && tmp_block=$(mktemp) || { fail "mktemp failed"; return 1; }
    strip_block "$f" > "$tmp_clean"
    if grep -q 'pam_u2f\.so' "$tmp_clean"; then
        rm -f "$tmp_clean" "$tmp_new" "$tmp_block"
        fail "$f already contains a pam_u2f line not created by this tool"
        return 1
    fi
    pam_block "$mode" > "$tmp_block"
    if ! awk -v blockfile="$tmp_block" '
        BEGIN { while ((getline l < blockfile) > 0) blk = blk l "\n" }
        !done && ($0 ~ /^[ \t]*@include[ \t]+common-auth([ \t]|$)/ ||
                  $0 ~ /^[ \t]*auth[ \t]+(include|substack)[ \t]+(common-auth|system-auth|password-auth|system-login|system-local-login)([ \t]|$)/) {
            printf "%s", blk; done = 1
        }
        { print }
        END { exit (done ? 0 : 3) }
    ' "$tmp_clean" > "$tmp_new"; then
        rm -f "$tmp_clean" "$tmp_new" "$tmp_block"
        fail "no main auth line found in $f"
        return 1
    fi
    rm -f "$tmp_clean" "$tmp_block"
    if cmp -s "$tmp_new" "$f"; then
        rm -f "$tmp_new"
        return 0
    fi
    backup_file "$f" "$backup_dir" || { rm -f "$tmp_new"; fail "backup failed: $f"; return 1; }
    write_in_place "$tmp_new" "$f" || { rm -f "$tmp_new"; fail "cannot write $f"; return 1; }
    rm -f "$tmp_new"
    [[ "$(pam_file_mode "$f")" == "$mode" ]] || { fail "verification failed: $f"; return 1; }
    log_line "PAM $f -> mode $mode"
}

# Remove the YubiKey block from a PAM file.
pam_remove() {
    local f=$1 backup_dir=${2:-$BACKUP_DIR} tmp
    [[ -f "$f" ]] || return 0
    [[ "$(pam_file_mode "$f")" != "0" ]] || return 0
    markers_balanced "$f" || { fail "$f has unbalanced yubikey-llt markers"; return 1; }
    tmp=$(mktemp) || return 1
    strip_block "$f" > "$tmp" || { rm -f "$tmp"; return 1; }
    backup_file "$f" "$backup_dir" || { rm -f "$tmp"; fail "backup failed: $f"; return 1; }
    write_in_place "$tmp" "$f" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    [[ "$(pam_file_mode "$f")" == "0" ]] || { fail "verification failed: $f"; return 1; }
    log_line "PAM $f -> removed"
}

# State file (root).
state_set() {
    local key=$1 value=$2 file=${3:-$STATE_FILE} tmp
    install -d -m 755 "$(dirname "$file")" || return 1
    [[ -f "$file" ]] || install -m 644 /dev/null "$file" || return 1
    tmp=$(mktemp) || return 1
    awk -F= -v k="$key" '$1 != k' "$file" > "$tmp"
    printf '%s=%s\n' "$key" "$value" >> "$tmp"
    write_in_place "$tmp" "$file"
    rm -f "$tmp"
}

# Save a line produced by pamu2fcfg into the central key file.
#   replace: the line becomes the user's only entry (user:cred...)
#   append:  adds a backup key to the existing entry (:cred...)
save_key() {
    local user=$1 mode=$2 line=$3 current tmp
    [[ "$line" =~ ^[A-Za-z0-9+/=,:._*-]+$ ]] || { fail "invalid key data"; return 1; }
    install -d -m 755 "$(dirname "$AUTHFILE")" || return 1
    [[ -f "$AUTHFILE" ]] || install -m 644 /dev/null "$AUTHFILE" || return 1
    current=$(awk -F: -v u="$user" '$1 == u' "$AUTHFILE")
    case "$mode" in
        replace) [[ "$line" == "$user:"* ]] || { fail "key data does not belong to $user"; return 1; } ;;
        append)  [[ -n "$current" && "$line" == :* ]] || { fail "invalid backup key data"; return 1; }
                 line="$current$line" ;;
        *)       fail "unknown mode: $mode"; return 1 ;;
    esac
    tmp=$(mktemp) || return 1
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp"
    printf '%s\n' "$line" >> "$tmp"
    if [[ -s "$AUTHFILE" ]]; then backup_file "$AUTHFILE" || { rm -f "$tmp"; return 1; }; fi
    write_in_place "$tmp" "$AUTHFILE" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    chown root:root "$AUTHFILE" && chmod 644 "$AUTHFILE"
    log_line "key file: $mode for $user"
    sync_key_group
}

remove_keys() {
    local user=$1 tmp
    [[ -f "$AUTHFILE" ]] || return 0
    tmp=$(mktemp) || return 1
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp"
    backup_file "$AUTHFILE" || { rm -f "$tmp"; return 1; }
    write_in_place "$tmp" "$AUTHFILE"
    rm -f "$tmp"
    log_line "key file: removed $user"
    sync_key_group
}

# --- Packages ---
required_packages() {
    case "$FAMILY" in
        debian) echo "libpam-u2f pamu2fcfg fido2-tools yubikey-manager" ;;
        fedora) echo "pam-u2f pamu2fcfg fido2-tools yubikey-manager" ;;
        arch)   echo "pam-u2f libfido2 yubikey-manager" ;;
    esac
}

pkg_installed() {
    case "$FAMILY" in
        debian) dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed' ;;
        fedora) rpm -q "$1" >/dev/null 2>&1 ;;
        arch)   pacman -Q "$1" >/dev/null 2>&1 ;;
        *)      return 1 ;;
    esac
}

pkg_install() {
    case "$FAMILY" in
        debian) DEBIAN_FRONTEND=noninteractive log_run apt-get update &&
                DEBIAN_FRONTEND=noninteractive log_run apt-get install -y "$@" ;;
        fedora) log_run dnf install -y "$@" ;;
        arch)   log_run pacman -S --needed --noconfirm "$@" ;;
        *)      return 1 ;;
    esac
}

pkg_remove() {
    case "$FAMILY" in
        debian) DEBIAN_FRONTEND=noninteractive log_run apt-get remove -y "$@" ;;
        fedora) log_run dnf remove -y "$@" ;;
        arch)   log_run pacman -R --noconfirm "$@" ;;
        *)      return 1 ;;
    esac
}

# --- udev (only for the COSMIC greeter, which reads the key as an unprivileged user) ---
setup_udev() {
    getent group plugdev >/dev/null || { fail "group plugdev does not exist"; return 1; }
    echo 'KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="1050", MODE="0660", GROUP="plugdev", TAG+="uaccess"' > "$UDEV_RULE" || return 1
    if id cosmic-greeter >/dev/null 2>&1; then log_run usermod -aG plugdev cosmic-greeter || return 1; fi
    log_run udevadm control --reload-rules && log_run udevadm trigger --subsystem-match=hidraw
}

remove_udev() {
    local f changed=0
    for f in "$UDEV_RULE" "$LEGACY_UDEV_RULE"; do
        if [[ -f "$f" ]]; then rm -f "$f" && changed=1; fi
    done
    # The cosmic-greeter user stays in plugdev: it may have been there before.
    if [[ $changed -eq 1 ]]; then
        log_run udevadm control --reload-rules && log_run udevadm trigger --subsystem-match=hidraw
    fi
    return 0
}

# ==============================================================================
# ROOT PART - YubiKey handling
# ==============================================================================

# Number of FIDO devices connected.
fido_count() {
    local n=0 f
    if command -v fido2-token >/dev/null 2>&1; then
        n=$(fido2-token -L 2>/dev/null | grep -c '^/dev/')
    else
        for f in /sys/class/hidraw/hidraw*/device/uevent; do
            [[ -r "$f" ]] && grep -qi '^HID_ID=0003:00001050:' "$f" && n=$((n + 1))
        done
        [[ $n -gt 1 ]] && n=1
    fi
    echo "${n:-0}"
}

first_fido_device() {
    command -v fido2-token >/dev/null 2>&1 || return 0
    fido2-token -L 2>/dev/null | grep '^/dev/' | head -n 1 | cut -d: -f1
}

# wait_for_key [quiet]: "quiet" prints nothing when the key is already inserted.
wait_for_key() {
    local i
    while true; do
        if [[ "$(fido_count)" -gt 0 ]]; then
            [[ "${1:-}" == "quiet" ]] || ok "$MSG_KEY_DETECTED"
            return 0
        fi
        say "$MSG_INSERT_KEY"
        for ((i = 0; i < 60; i++)); do
            sleep 1
            if [[ "$(fido_count)" -gt 0 ]]; then sleep 1; ok "$MSG_KEY_DETECTED"; return 0; fi
        done
        warn "$MSG_KEY_NOT_DETECTED"
        ask_yn "$MSG_RETRY" Y || return 1
    done
}

wait_for_removal() {
    local i
    while true; do
        [[ "$(fido_count)" -eq 0 ]] && { ok "$MSG_KEY_REMOVED"; return 0; }
        say "$MSG_REMOVE_KEY"
        for ((i = 0; i < 60; i++)); do
            sleep 1
            [[ "$(fido_count)" -eq 0 ]] && { ok "$MSG_KEY_REMOVED"; return 0; }
        done
        ask_yn "$MSG_RETRY" Y || return 1
    done
}

# ykman major version (0 if not installed).
ykman_major() {
    local v
    command -v ykman >/dev/null 2>&1 || { echo 0; return; }
    v=$(ykman --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n 1)
    v=${v%%.*}
    echo "${v:-0}"
}

# Sets PIN_SET (yes / no / unknown) and PIN_RETRIES (number or empty).
read_pin_info() {
    local dev out line
    PIN_SET=unknown
    PIN_RETRIES=""
    if command -v fido2-token >/dev/null 2>&1; then
        dev=$(first_fido_device)
        [[ -n "$dev" ]] || return 0
        out=$(fido2-token -I "$dev" 2>>"$LOG_FILE") || return 0
        if grep -qw 'noclientPin' <<<"$out"; then PIN_SET=no
        elif grep -qw 'clientPin' <<<"$out"; then PIN_SET=yes; fi
        PIN_RETRIES=$(sed -n 's/^pin retries: *\([0-9][0-9]*\).*/\1/p' <<<"$out" | head -n 1)
    elif [[ "$(ykman_major)" -gt 0 ]]; then
        out=$(ykman fido info 2>>"$LOG_FILE") || return 0
        line=$(grep -i 'pin' <<<"$out" | head -n 1)
        if grep -qi 'not set' <<<"$line"; then
            PIN_SET=no
        elif [[ -n "$line" ]]; then
            PIN_SET=yes
            PIN_RETRIES=$(grep -oE '[0-9]+' <<<"$line" | head -n 1)
        fi
    fi
    [[ "$PIN_SET" == "no" ]] && PIN_RETRIES=""
    return 0
}

# Make sure the inserted key has a FIDO2 PIN; offer to set it.
ensure_pin() {
    local dev major
    read_pin_info
    [[ "$PIN_SET" == "no" ]] || return 0
    warn "$MSG_PIN_NOT_SET"
    ask_yn "$MSG_PIN_SET_NOW" Y || return 1
    say "$MSG_PIN_SET_HINT"
    dev=$(first_fido_device)
    if [[ -n "$dev" ]]; then
        log_line "\$ fido2-token -S $dev"
        fido2-token -S "$dev" </dev/tty || { err "$MSG_PIN_SET_FAIL"; return 1; }
    else
        major=$(ykman_major)
        if [[ "$major" -ge 4 ]]; then
            log_line "\$ ykman fido access change-pin"
            ykman fido access change-pin </dev/tty || { err "$MSG_PIN_SET_FAIL"; return 1; }
        elif [[ "$major" -ge 1 ]]; then
            log_line "\$ ykman fido set-pin"
            ykman fido set-pin </dev/tty || { err "$MSG_PIN_SET_FAIL"; return 1; }
        else
            err "$MSG_PIN_NO_TOOL"
            return 1
        fi
    fi
    read_pin_info
    if [[ "$PIN_SET" == "no" ]]; then err "$MSG_PIN_SET_FAIL"; return 1; fi
    ok "$MSG_PIN_SET_OK"
}

# Show the PIN attempts left; returns 1 if the PIN is blocked.
show_pin_retries() {
    read_pin_info
    [[ -n "$PIN_RETRIES" ]] || return 0
    if [[ "$PIN_RETRIES" -eq 0 ]]; then
        alert "$MSG_PIN_BLOCKED"
        return 1
    fi
    say "$MSG_PIN_RETRIES $PIN_RETRIES"
    [[ "$PIN_RETRIES" -lt 3 ]] && alert "$MSG_PIN_LOW_WARNING"
    return 0
}

# Run a command that asks for the PIN and a touch, with guidance, attempt
# counter and retry. Returns 0 on success.
with_pin_attempts() {
    local consecutive=0 before after
    while true; do
        wait_for_key quiet || return 1
        show_pin_retries || return 1
        before=$PIN_RETRIES
        say "$MSG_ENTER_PIN"
        say "$MSG_TOUCH_KEY"
        if "$@"; then return 0; fi
        read_pin_info
        after=$PIN_RETRIES
        if [[ -n "$before" && -n "$after" && "$after" -lt "$before" ]]; then
            consecutive=$((consecutive + 1))
            err "$MSG_PIN_WRONG"
            if [[ $consecutive -ge 3 ]]; then
                warn "$MSG_PIN_REPLUG"
                wait_for_removal || return 1
                consecutive=0
            fi
        else
            err "$MSG_OP_FAILED"
            log_hint
        fi
        ask_yn "$MSG_RETRY" Y || return 1
    done
}

REG_OUT=""
REG_MODE=""
register_cmd() {
    local args=(-u "$TARGET_USER" -o "$U2F_ORIGIN" -i "$U2F_ORIGIN" -N)
    [[ "$REG_MODE" == "append" ]] && args+=(-n)
    log_line "\$ pamu2fcfg ${args[*]}"
    pamu2fcfg "${args[@]}" > "$REG_OUT" 2>>"$LOG_FILE" && [[ -s "$REG_OUT" ]]
}

# Guided registration. $1 = replace | append
register_key() {
    REG_MODE=$1
    REG_OUT=$(mktemp)
    wait_for_key || { rm -f "$REG_OUT"; return 1; }
    if [[ "$(fido_count)" -gt 1 ]]; then
        warn "$MSG_ONLY_ONE_KEY"
        while [[ "$(fido_count)" -gt 1 ]]; do sleep 1; done
    fi
    ensure_pin || { rm -f "$REG_OUT"; return 1; }
    if ! with_pin_attempts register_cmd; then
        err "$MSG_REGISTER_FAIL"
        rm -f "$REG_OUT"
        return 1
    fi
    if ! save_key "$TARGET_USER" "$REG_MODE" "$(head -n 1 "$REG_OUT")" 2>>"$LOG_FILE"; then
        err "$MSG_SAVE_KEY_FAIL"
        log_hint
        rm -f "$REG_OUT"
        return 1
    fi
    rm -f "$REG_OUT"
    ok "$MSG_KEY_REGISTERED"
}

# sudo test run as the target user, exactly as a normal sudo call.
sudo_test_cmd() {
    runuser -u "$TARGET_USER" -- sudo -k
    runuser -u "$TARGET_USER" -- sudo -v </dev/tty
}

# Apply <mode> to sudo, test it, and undo it if the test fails.
# Rollback is always possible: this process already runs as root.
apply_sudo_mode_tested() {
    local mode=$1 previous
    previous=$(current_mode)
    if ! pam_set_mode "$PAM_DIR/sudo" "$mode" 2>>"$LOG_FILE"; then
        err "$MSG_PAM_FAIL $PAM_DIR/sudo"
        log_hint
        return 1
    fi
    title "$MSG_TEST_TITLE"
    say "$MSG_TEST_INTRO"
    if with_pin_attempts sudo_test_cmd; then
        if [[ "$mode" -ne 1 ]] || ask_yn "$MSG_TEST_QUESTION_MODE1" Y; then
            ok "$MSG_TEST_OK"
            return 0
        fi
    fi
    err "$MSG_TEST_FAIL"
    if [[ "$previous" -eq 0 ]]; then
        pam_remove "$PAM_DIR/sudo" 2>>"$LOG_FILE"
    else
        pam_set_mode "$PAM_DIR/sudo" "$previous" 2>>"$LOG_FILE"
    fi
    ok "$MSG_ROLLBACK_DONE"
    return 1
}

# Login + lock screen services present on this system.
login_services() {
    local s
    [[ -n "$DM_PAM" ]] && echo "$DM_PAM"
    for s in $LOCK_SERVICES; do [[ -f "$PAM_DIR/$s" ]] && echo "$s"; done
}

apply_login_mode() {
    local mode=$1 s rc=0
    for s in $(login_services); do
        if ! pam_set_mode "$PAM_DIR/$s" "$mode" 2>>"$LOG_FILE"; then
            err "$MSG_PAM_FAIL $PAM_DIR/$s"
            rc=1
        fi
    done
    [[ $rc -eq 0 ]] || log_hint
    return $rc
}

# Human users without a registered key.
users_without_key() {
    local u
    getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ { print $1 }' |
    while read -r u; do
        [[ "$(key_count "$u")" -eq 0 ]] && echo "$u"
    done
}

# ==============================================================================
# ROOT PART - guided operations
# ==============================================================================

print_incomplete_note() {
    local keys mode lmode s1 s2
    keys=$(key_count "$TARGET_USER"); mode=$(current_mode); lmode=$(login_mode)
    if [[ "$keys" -eq 0 || "$mode" -eq 0 ]] || [[ -n "$DM_PAM" && "$lmode" -eq 0 ]] || ! pam_module_installed; then
        if [[ "$mode" -gt 0 ]]; then s1=$MSG_STATUS_ACTIVE; else s1=$MSG_STATUS_INACTIVE; fi
        if [[ "$lmode" -gt 0 ]]; then s2=$MSG_STATUS_ACTIVE; else s2=$MSG_STATUS_INACTIVE; fi
        warn "$MSG_INCOMPLETE ($MSG_STATUS_SUDO: $s1, $MSG_STATUS_LOGIN: $s2)"
        say "$MSG_INCOMPLETE_FIRST"
    fi
}

ui_install() {
    # A new installation always starts in mode 1 (YubiKey or password).
    local total=5 missing=() p mode=1 added
    title "$MSG_INSTALL_TITLE"

    step 1 $total "$MSG_STEP_PACKAGES"
    for p in $(required_packages); do pkg_installed "$p" || missing+=("$p"); done
    if [[ ${#missing[@]} -eq 0 ]]; then
        ok "$MSG_PACKAGES_PRESENT"
    else
        say "$MSG_PACKAGES_INSTALLING ${missing[*]}"
        if ! pkg_install "${missing[@]}" || ! pam_module_installed; then
            err "$MSG_PACKAGES_FAIL"
            log_hint
            return 1
        fi
        added=$(state_get PACKAGES_ADDED)
        for p in "${missing[@]}"; do [[ " $added " == *" $p "* ]] || added="$added $p"; done
        added=$(echo "$added" | xargs)
        state_set PACKAGES_ADDED "$added"
        ok "$MSG_PACKAGES_OK"
    fi

    step 2 $total "$MSG_STEP_UDEV"
    if [[ "$DM_PAM" == "cosmic-greeter" ]]; then
        if setup_udev 2>>"$LOG_FILE"; then ok "$MSG_UDEV_OK"; else err "$MSG_UDEV_FAIL"; log_hint; return 1; fi
    else
        ok "$MSG_UDEV_NOT_NEEDED"
    fi

    step 3 $total "$MSG_STEP_KEY"
    if [[ "$(key_count "$TARGET_USER")" -gt 0 ]]; then
        ok "$MSG_KEY_ALREADY $(key_count "$TARGET_USER")"
    else
        register_key replace || return 1
    fi

    step 4 $total "$MSG_STEP_SUDO"
    if [[ "$(current_mode)" -gt 0 ]]; then
        mode=$(current_mode)
        ok "$MSG_SUDO_ALREADY $(mode_label "$mode")."
    else
        apply_sudo_mode_tested "$mode" || return 1
    fi
    state_set MODE "$mode"

    step 5 $total "$MSG_STEP_LOGIN"
    if [[ -z "$DM_PAM" ]]; then
        warn "$MSG_LOGIN_NONE"
    elif [[ "$(login_mode)" -gt 0 ]]; then
        ok "$MSG_LOGIN_ALREADY"
    elif ask_yn "$MSG_LOGIN_QUESTION ($DM_NAME)" Y; then
        apply_login_mode "$mode" || return 1
        ok "$MSG_LOGIN_OK $(login_services | xargs)"
    else
        warn "$MSG_LOGIN_SKIPPED"
    fi

    echo
    ok "$MSG_INSTALL_DONE"
    [[ "$(key_count "$TARGET_USER")" -lt 2 ]] && warn "$MSG_BACKUP_SUGGEST"
    return 0
}

ui_backup_key() {
    title "$MSG_BACKUP_TITLE"
    print_incomplete_note
    if [[ "$(key_count "$TARGET_USER")" -eq 0 ]]; then
        err "$MSG_NEED_MAIN_KEY"
        return 1
    fi
    say "$MSG_BACKUP_REMOVE_FIRST"
    wait_for_removal || return 1
    register_key append || return 1
    ok "$MSG_BACKUP_DONE $(key_count "$TARGET_USER")"
}

ui_reregister() {
    title "$MSG_REREG_TITLE"
    print_incomplete_note
    if [[ "$(current_mode)" -ge 2 ]]; then
        err "$MSG_REREG_MODE_BLOCK"
        return 1
    fi
    ask_yn "$MSG_REREG_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
    register_key replace || return 1
    ok "$MSG_REREG_DONE"
}

ui_change_mode() {
    local current choice s locked
    title "$MSG_MODE_TITLE"
    current=$(current_mode)
    if [[ "$current" -eq 0 ]]; then
        err "$MSG_INCOMPLETE_FIRST"
        return 1
    fi
    print_incomplete_note
    say "$MSG_MODE_CURRENT $(mode_label "$current")"
    echo
    say "$MSG_MODE_1"
    say "$MSG_MODE_2"
    say "$MSG_MODE_3"
    echo
    say "$MSG_MODE_APPLIES"
    echo
    read -r -p "    $MSG_MODE_CHOOSE " choice </dev/tty || choice=""
    [[ "$choice" =~ ^[123]$ ]] || { say "$MSG_CANCELLED"; return 0; }
    if [[ "$choice" == "$current" ]]; then say "$MSG_MODE_SAME"; return 0; fi

    if [[ "$choice" -ge 2 ]]; then
        if [[ "$(key_count "$TARGET_USER")" -lt 2 ]]; then
            err "$MSG_MODE_NEED_BACKUP"
            return 1
        fi
        echo
        alert "*** $MSG_MODE_WARN_TITLE ***"
        alert "$MSG_MODE_WARN_1"
        alert "$MSG_MODE_WARN_2"
        alert "$MSG_MODE_WARN_3"
        locked=$(users_without_key | xargs)
        [[ -n "$locked" ]] && warn "$MSG_MODE_WARN_USERS $locked"
        echo
        ask_yn "$MSG_MODE_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
    fi

    say "$MSG_MODE_TEST_FIRST"
    apply_sudo_mode_tested "$choice" || return 1
    for s in $(login_services); do
        if [[ "$(pam_file_mode "$PAM_DIR/$s")" -gt 0 ]]; then
            pam_set_mode "$PAM_DIR/$s" "$choice" 2>>"$LOG_FILE" || { err "$MSG_PAM_FAIL $PAM_DIR/$s"; log_hint; }
        fi
    done
    state_set MODE "$choice"
    ok "$MSG_MODE_DONE $(mode_label "$choice")"
}

ui_restore() {
    local s removed="" failed=0 added
    title "$MSG_RESTORE_TITLE"
    ask_yn "$MSG_RESTORE_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
    for s in $ALLOWED_SERVICES; do
        [[ "$(pam_file_mode "$PAM_DIR/$s")" -gt 0 ]] || continue
        if pam_remove "$PAM_DIR/$s" 2>>"$LOG_FILE"; then removed="$removed $s"; else err "$MSG_PAM_FAIL $PAM_DIR/$s"; failed=1; fi
    done
    [[ -n "$removed" ]] && ok "$MSG_RESTORE_PAM_OK$removed"
    remove_udev 2>>"$LOG_FILE" || failed=1

    if [[ "$(key_count "$TARGET_USER")" -gt 0 ]] && ask_yn "$MSG_REMOVE_KEYS_QUESTION" N; then
        if remove_keys "$TARGET_USER" 2>>"$LOG_FILE"; then ok "$MSG_KEYS_REMOVED"; else failed=1; fi
    fi

    if [[ $failed -ne 0 ]]; then
        err "$MSG_RESTORE_FAIL"
        log_hint
        return 1
    fi

    added=$(state_get PACKAGES_ADDED)
    if [[ -z "$added" ]]; then
        say "$MSG_REMOVE_PACKAGES_NONE"
    else
        say "$MSG_REMOVE_PACKAGES_LIST $added"
        if ask_yn "$MSG_REMOVE_PACKAGES_QUESTION" N; then
            # shellcheck disable=SC2086  # list of package names
            if pkg_remove $added; then
                ok "$MSG_PACKAGES_REMOVED"
                added=""
            else
                err "$MSG_PACKAGES_REMOVE_FAIL"
                log_hint
            fi
        fi
    fi

    rm -f "$STATE_FILE"
    [[ -n "$added" ]] && state_set PACKAGES_ADDED "$added"
    ok "$MSG_RESTORE_DONE"
}

# --- Emergency restore from a live system ---
EM_MNT="" EM_LUKS="" EM_VGS=""

emergency_cleanup() {
    local vg
    sync
    if [[ -n "$EM_MNT" ]] && mountpoint -q "$EM_MNT"; then
        log_run umount -R "$EM_MNT" && ok "$MSG_EMERG_UNMOUNTED"
    fi
    [[ -n "$EM_MNT" ]] && rmdir "$EM_MNT" 2>/dev/null
    for vg in $EM_VGS; do log_run vgchange -an "$vg"; done
    [[ -n "$EM_LUKS" ]] && log_run cryptsetup close "$EM_LUKS"
    EM_MNT="" EM_LUKS="" EM_VGS=""
}

# Lines "path|fstype|size|label" for the candidate partitions (all, or under a device).
emergency_candidates() {
    local line name fstype size type label mnt re='NAME="([^"]*)" FSTYPE="([^"]*)" SIZE="([^"]*)" TYPE="([^"]*)" LABEL="([^"]*)" MOUNTPOINT="([^"]*)"'
    lsblk -Ppo NAME,FSTYPE,SIZE,TYPE,LABEL,MOUNTPOINT "$@" 2>/dev/null | while IFS= read -r line; do
        [[ "$line" =~ $re ]] || continue
        name=${BASH_REMATCH[1]} fstype=${BASH_REMATCH[2]} size=${BASH_REMATCH[3]}
        type=${BASH_REMATCH[4]} label=${BASH_REMATCH[5]} mnt=${BASH_REMATCH[6]}
        [[ -z "$mnt" ]] || continue
        [[ "$type" =~ ^(part|lvm|crypt|disk|md|loop)$ ]] || continue
        # lsblk may not know the type yet (no udev data): ask blkid
        if [[ -z "$fstype" ]]; then
            fstype=$(blkid -o value -s TYPE "$name" 2>/dev/null)
            label=$(blkid -o value -s LABEL "$name" 2>/dev/null)
        fi
        [[ "$fstype" =~ ^(ext4|ext3|xfs|btrfs|f2fs|crypto_LUKS|LVM2_member)$ ]] || continue
        echo "$name|$fstype|$size|$label"
    done
}

# Show a numbered list on the terminal and print the chosen line.
choose_from() {
    local prompt=$1 i choice p f s l lines=()
    shift
    lines=("$@")
    for i in "${!lines[@]}"; do
        IFS='|' read -r p f s l <<<"${lines[$i]}"
        printf '    %2d) %-28s %-12s %-8s %s\n' $((i + 1)) "$p" "$f" "$s" "$l" >/dev/tty
    done
    read -r -p "    $prompt " choice </dev/tty || choice=""
    [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le ${#lines[@]} ]] || return 1
    echo "${lines[$((choice - 1))]}"
}

# Find the system root inside a mount point; prints its path.
find_system_root() {
    local mnt=$1 c d
    [[ -d "$mnt/etc/pam.d" ]] && { echo "$mnt"; return 0; }
    for c in @ root @root; do
        [[ -d "$mnt/$c/etc/pam.d" ]] && { echo "$mnt/$c"; return 0; }
    done
    d=$(find "$mnt" -mindepth 3 -maxdepth 4 -type d -path '*/etc/pam.d' 2>/dev/null | head -n 1)
    [[ -n "$d" ]] && { echo "${d%/etc/pam.d}"; return 0; }
    return 1
}

ui_emergency() {
    local cands=() chosen dev fstype root files=() f backups orig choice lvs=() vg p
    title "$MSG_EMERG_TITLE"
    if ! is_live; then
        err "$MSG_EMERG_NOT_LIVE"
        return 1
    fi
    trap emergency_cleanup EXIT

    mapfile -t cands < <(emergency_candidates)
    if [[ ${#cands[@]} -eq 0 ]]; then err "$MSG_EMERG_NONE"; return 1; fi
    say "$MSG_EMERG_LIST"
    chosen=$(choose_from "$MSG_EMERG_CHOOSE" "${cands[@]}") || { say "$MSG_CANCELLED"; return 0; }
    IFS='|' read -r dev fstype _ _ <<<"$chosen"

    if [[ "$fstype" == "crypto_LUKS" ]]; then
        say "$MSG_EMERG_LUKS"
        EM_LUKS="yllt_root"
        if ! cryptsetup open "$dev" "$EM_LUKS" </dev/tty; then
            EM_LUKS=""
            err "$MSG_EMERG_LUKS_FAIL"
            return 1
        fi
        dev="/dev/mapper/$EM_LUKS"
        udevadm settle 2>/dev/null
        fstype=$(blkid -o value -s TYPE "$dev" 2>/dev/null)
    fi

    if [[ "$fstype" == "LVM2_member" ]]; then
        EM_VGS=$(pvs --noheadings -o vg_name "$dev" 2>/dev/null | xargs)
        for vg in $EM_VGS; do log_run vgchange -ay "$vg"; done
        udevadm settle 2>/dev/null
        mapfile -t lvs < <(for vg in $EM_VGS; do lvs --noheadings -o lv_path "$vg" 2>/dev/null; done | xargs -n1 |
            while read -r p; do emergency_candidates "$p"; done)
        if [[ ${#lvs[@]} -eq 0 ]]; then err "$MSG_EMERG_NONE"; return 1; fi
        if [[ ${#lvs[@]} -eq 1 ]]; then
            chosen=${lvs[0]}
        else
            say "$MSG_EMERG_LVM_CHOOSE"
            chosen=$(choose_from "$MSG_EMERG_CHOOSE" "${lvs[@]}") || { say "$MSG_CANCELLED"; return 0; }
        fi
        IFS='|' read -r dev fstype _ _ <<<"$chosen"
    fi

    EM_MNT=$(mktemp -d /tmp/yubikey-llt-root.XXXXXX)
    if [[ "$fstype" == "btrfs" ]]; then
        log_run mount -o subvolid=5 "$dev" "$EM_MNT" || { err "$MSG_EMERG_MOUNT_FAIL"; log_hint; return 1; }
    else
        log_run mount "$dev" "$EM_MNT" || { err "$MSG_EMERG_MOUNT_FAIL"; log_hint; return 1; }
    fi
    if ! root=$(find_system_root "$EM_MNT"); then
        err "$MSG_EMERG_NOT_ROOT"
        return 1
    fi

    for f in "$root"/etc/pam.d/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ "$(pam_file_mode "$f")" -gt 0 ]] && files+=("$f")
    done
    if [[ ${#files[@]} -eq 0 ]]; then
        ok "$MSG_EMERG_NOTHING"
        return 0
    fi
    say "$MSG_EMERG_FOUND"
    for f in "${files[@]}"; do say "  - /etc/pam.d/$(basename "$f"): $(mode_label "$(pam_file_mode "$f")")"; done
    echo
    say "$MSG_EMERG_ACTION"
    say "$MSG_EMERG_OPT_REMOVE"
    say "$MSG_EMERG_OPT_ORIG"
    say "$MSG_EMERG_OPT_CANCEL"
    read -r -p "    > " choice </dev/tty || choice=""
    backups="$root$BACKUP_DIR"
    case "$choice" in
        1)
            for f in "${files[@]}"; do
                if pam_remove "$f" "$backups" 2>>"$LOG_FILE"; then ok "/etc/pam.d/$(basename "$f")"
                else err "$MSG_PAM_FAIL /etc/pam.d/$(basename "$f")"; log_hint; fi
            done
            ;;
        2)
            for f in "${files[@]}"; do
                orig="$backups/$(basename "$f").orig"
                if [[ -f "$orig" ]]; then
                    write_in_place "$orig" "$f" && ok "/etc/pam.d/$(basename "$f")"
                else
                    err "$MSG_EMERG_NO_BACKUPS (/etc/pam.d/$(basename "$f"))"
                fi
            done
            ;;
        *)
            say "$MSG_CANCELLED"
            return 0
            ;;
    esac
    # The system is back to password access: a later installation starts again in mode 1.
    [[ -f "$root$STATE_FILE" ]] && state_set MODE 1 "$root$STATE_FILE"
    emergency_cleanup
    trap - EXIT
    echo
    ok "$MSG_EMERG_DONE"
}

# Entry point of the root part: --root-ui <action> <user> <language>
root_ui_main() {
    local action=${1:-}
    TARGET_USER=${2:-}
    load_lang "${3:-en}"
    init_colors
    if [[ $EUID -ne 0 ]]; then err "$MSG_ROOT_ONLY"; return 1; fi
    touch "$LOG_FILE" 2>/dev/null && chmod 644 "$LOG_FILE" 2>/dev/null
    log_line "=== $action (user: $TARGET_USER) ==="

    if [[ "$action" == "emergency" ]]; then
        ui_emergency
        return
    fi
    if [[ -z "$TARGET_USER" ]] || ! id -u "$TARGET_USER" >/dev/null 2>&1; then
        err "$MSG_UNKNOWN_USER $TARGET_USER"
        return 1
    fi
    detect_system || { err "$MSG_OS_UNSUPPORTED ${OS_ID:-?}"; return 1; }
    detect_dm
    sync_key_group 2>>"$LOG_FILE"
    case "$action" in
        install)    ui_install ;;
        backup)     ui_backup_key ;;
        reregister) ui_reregister ;;
        mode)       ui_change_mode ;;
        restore)    ui_restore ;;
        *)          err "unknown action: $action"; return 1 ;;
    esac
}

# ==============================================================================
# USER PART
# ==============================================================================

run_root() {
    if ! sudo -v; then
        err "$MSG_SUDO_FAILED"
        return 1
    fi
    sudo -- bash "$SCRIPT_PATH" --root-ui "$1" "$CURRENT_USER" "$LANG_CODE"
}

has_display() { [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v zenity >/dev/null 2>&1; }

show_menu() {
    local opts=("$OPT_INSTALL" "$OPT_BACKUP_KEY" "$OPT_REINSTALL" "$OPT_MODE" "$OPT_STATUS" "$OPT_RESTORE" "$OPT_EMERGENCY" "$OPT_EXIT")
    local i choice
    if has_display; then
        zenity --list --title="$MSG_TITLE" --text="$MSG_MENU_TEXT" \
            --column="$MSG_MENU_COLUMN" --hide-header --width=520 --height=420 \
            "${opts[@]}" 2>/dev/null
        return
    fi
    echo >/dev/tty
    for i in "${!opts[@]}"; do printf '    %d) %s\n' $((i + 1)) "${opts[$i]}" >/dev/tty; done
    read -r -p "    $MSG_MENU_PROMPT " choice </dev/tty || return 1
    [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le ${#opts[@]} ]] || { echo ""; return 0; }
    echo "${opts[$((choice - 1))]}"
}

main() {
    LANG_CODE=$(lang_code)
    load_lang "$LANG_CODE"
    init_colors

    if [[ ! -t 0 || ! -t 1 ]]; then
        echo "$MSG_NEED_TERMINAL" >&2
        command -v zenity >/dev/null 2>&1 && zenity --error --title="$MSG_TITLE" --text="$MSG_NEED_TERMINAL" 2>/dev/null
        exit 1
    fi

    if [[ $EUID -eq 0 ]]; then
        # Some live systems (e.g. the Arch ISO) start directly as root.
        if is_live; then
            check_integrity
            root_ui_main emergency "" "$LANG_CODE"
            exit $?
        fi
        err "$MSG_RUN_AS_USER"
        exit 1
    fi

    CURRENT_USER=$(id -un)
    check_integrity

    if is_live; then
        title "$MSG_EMERG_TITLE"
        say "$MSG_LIVE_DETECTED"
        if ask_yn "$MSG_LIVE_START" Y; then run_root emergency; fi
        exit $?
    fi

    if ! detect_system; then
        err "$MSG_OS_UNSUPPORTED ${OS_ID:-?}"
        exit 1
    fi
    detect_dm

    print_status "$CURRENT_USER"
    if [[ "$STATUS_INCOMPLETE" -eq 1 ]] && ask_complete_now; then
        run_root install
        pause "$MSG_BACK_TO_MENU"
    fi

    local choice action
    while true; do
        choice=$(show_menu) || break
        action=""
        case "$choice" in
            "$OPT_INSTALL")    action=install ;;
            "$OPT_BACKUP_KEY") action=backup ;;
            "$OPT_REINSTALL")  action=reregister ;;
            "$OPT_MODE")       action=mode ;;
            "$OPT_RESTORE")    action=restore ;;
            "$OPT_EMERGENCY")  action=emergency ;;
            "$OPT_STATUS")     print_status "$CURRENT_USER" ;;
            "$OPT_EXIT"|"")    break ;;
        esac
        [[ -n "$action" ]] && run_root "$action"
        echo
        pause "$MSG_BACK_TO_MENU"
    done
}

# --- START ---
if [[ "${1:-}" == "--root-ui" ]]; then
    shift
    root_ui_main "$@"
    exit $?
fi
main "$@"
