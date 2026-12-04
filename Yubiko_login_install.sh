#!/usr/bin/env bash
# ==============================================================================
# Project:     YubiKey-LLT (YubiKey Linux Login Tool)
# Author:      AlexS381 & AI Assistant
# Description: Enable YubiKey FIDO2 authentication (pam_u2f), with or without
#              PIN, for sudo, polkit and the login / lock screen.
# Usage:       ./Yubiko_login_install.sh   (from a terminal, WITHOUT sudo)
#
# Structure
# - User part: integrity check, status summary, menu (zenity or terminal).
# - Root part: every operation runs as root through a single sudo call
#   ("--root-ui <action> <user> <language>") and talks to the user in the
#   terminal with numbered steps. Technical output goes to the log file.
#   Before running as root, the script and the language files are copied to a
#   folder owned by root and the copy is checked against the hash verified at
#   startup, so the user-writable file cannot be swapped in between.
# - PAM edits are surgical: the YubiKey lines are wrapped between two marker
#   comments and only that block is ever changed or removed. Files are
#   replaced atomically (temporary file + rename) and every multi-file change
#   is all-or-nothing: on error or interruption (Ctrl+C, closed terminal)
#   every file is put back.
# - Access modes (same mode for sudo, polkit and the login screen):
#     1 = YubiKey OR password   2 = YubiKey AND password   3 = YubiKey only
# - PIN: required or not, for the whole system (pinverification in the PAM
#   lines and +pin in the key file).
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
LOG_DIR="/var/log/yubikey-llt"
LOG_FILE="$LOG_DIR/yubikey-llt.log"
UDEV_RULE="/etc/udev/rules.d/70-yubikey-llt.rules"
LEGACY_UDEV_RULE="/etc/udev/rules.d/70-yubikey-greeter.rules"
# Group allowed to open the YubiKey for the COSMIC greeter (udev rule).
GREETER_GROUP="yubikey-llt-greeter"

# --- PAM ---
U2F_ORIGIN="pam://yubikey-llt"
PAM_BEGIN="# yubikey-llt: begin"
PAM_END="# yubikey-llt: end"
# Line written by the first version of this tool, without markers.
LEGACY_PAM_LINE="auth sufficient pam_u2f.so cue pinverification=1"
# Line that loads the main password stack: the YubiKey block goes right before it.
MAIN_AUTH_ERE='^[[:space:]]*(@include[[:space:]]+common-auth|auth[[:space:]]+(include|substack)[[:space:]]+(common-auth|system-auth|password-auth|system-login|system-local-login))([[:space:]]|$)'
# Administrator services. sudo is tested at every change; sudo-i (used by
# "sudo -i" on some distributions) and polkit-1 (pkexec, run0, administrator
# windows) follow the same mode, when their file exists in /etc/pam.d.
ADMIN_SERVICES="sudo sudo-i polkit-1"
# Lock screens with their own PAM file, configured together with the login screen.
LOCK_SERVICES="cinnamon-screensaver"
# The only PAM services this tool modifies on the running system.
ALLOWED_SERVICES="sudo sudo-i polkit-1 gdm-password lightdm sddm cosmic-greeter cinnamon-screensaver"
# Shared PAM files where another tool may already have enabled pam_u2f.
SHARED_STACKS="common-auth system-auth password-auth system-login system-local-login"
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
OPT_PIN="Enable / disable the PIN"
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
MSG_LOG_UNSAFE="The log folder is not safe (not owned by root, or a link): technical details will not be saved."
MSG_RUN_AS_USER="Run this script as a normal user, without sudo. It asks for administrator rights when needed."
MSG_NEED_TERMINAL="Start this script from a terminal: PIN and confirmations are typed there."
MSG_OS_UNSUPPORTED="Unsupported operating system:"
MSG_SUDO_FAILED="Administrator rights (sudo) were not granted. In mode 2 (YubiKey and password) and mode 3 (YubiKey only) sudo requires the YubiKey."
MSG_ROOT_ONLY="This part must run as root."
MSG_ROOT_HASH_MISMATCH="The script file was changed after the integrity check. Stopped: nothing was changed."
MSG_UNKNOWN_USER="Unknown user:"
MSG_INTERRUPTED="Interrupted."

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
MSG_STATUS_PIN="PIN"
MSG_STATUS_PIN_ON="required (key + PIN)"
MSG_STATUS_PIN_OFF="not required (the key alone is enough)"
MSG_STATUS_NO_BACKUP="no backup key"
MSG_STATUS_USERS_NO_BACKUP="Users without a backup key:"
MSG_STATUS_MISMATCH="sudo, polkit and the login screen do not use the same mode or PIN setting: choose Change access mode to align them."
MSG_STATUS_MODULE_MISSING="pam_u2f is NOT installed but YubiKey lines are active: with the key it is impossible to authenticate, and in mode 2 and 3 access is blocked. Install the packages again (menu: Install / complete the installation)."
MSG_STATUS_AUTOLOGIN="Automatic login is enabled: the login screen asks for nothing at startup, so the YubiKey does not protect it."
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
MSG_STATE_FAIL="Could not update the state file:"
MSG_STEP_UDEV="Hardware permissions for the login screen (udev)"
MSG_UDEV_NOT_NEEDED="Not needed on this system."
MSG_UDEV_OK="udev rule installed."
MSG_UDEV_FAIL="Could not install the udev rule."
MSG_STEP_KEY="Registering the YubiKey"
MSG_KEY_ALREADY="Keys already registered for this user:"
MSG_PIN_QUESTION="Require the FIDO2 PIN of the key every time it is used? Recommended: without the PIN, anyone who has the key can use it."
MSG_STEP_SUDO="Enabling the YubiKey for sudo (and sudo -i, polkit)"
MSG_SUDO_ALREADY="sudo is configured in"
MSG_FOREIGN_U2F="pam_u2f is already enabled in a shared PAM file (for example with authselect with-pam-u2f): the key may be asked twice. File:"
MSG_STEP_LOGIN="Enabling the YubiKey for the login and lock screen"
MSG_LOGIN_ALREADY="The login screen is already configured."
MSG_LOGIN_QUESTION="sudo works with the YubiKey. Enable it for the login and lock screen too?"
MSG_LOGIN_SKIPPED="Login screen not configured. You can do it later from the menu (Install / complete the installation)."
MSG_LOGIN_NONE="No supported login screen was found: only sudo is configured."
MSG_LOGIN_OK="Login and lock screen configured:"
MSG_INSTALL_DONE="Installation complete."
MSG_INSTALL_DONE_SUDO_ONLY="sudo is configured. The login screen is not configured yet."
MSG_BACKUP_SUGGEST="Recommended: add a backup key from the menu, in case you lose this one."
MSG_PAM_FAIL="Could not update the PAM file:"
MSG_SNAPSHOT_FAIL="Could not save a copy of the current configuration. Nothing was changed."
MSG_GROUP_FAIL="Could not update the yubikey-llt group (users with a registered key). Nothing was changed."

MSG_INSERT_KEY="Insert the YubiKey..."
MSG_KEY_DETECTED="YubiKey detected."
MSG_KEY_NOT_DETECTED="No YubiKey detected."
MSG_REMOVE_KEY="Remove the YubiKey..."
MSG_KEY_REMOVED="YubiKey removed."
MSG_ONLY_ONE_KEY="More than one key is inserted: leave only one."
MSG_ENTER_PIN="Type the FIDO2 PIN of the YubiKey when asked below."
MSG_ENTER_PIN_IF_ASKED="If a PIN is asked below, type the FIDO2 PIN of the YubiKey."
MSG_TOUCH_KEY="Then touch the YubiKey when it blinks."
MSG_KEY_REGISTERED="Key registered"
MSG_REGISTER_FAIL="Key registration failed."
MSG_SAVE_KEY_FAIL="Could not save the key file."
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
MSG_TEST_QUESTION_MODE1_NOPIN="Did sudo ask for a touch of the YubiKey (and not for the password)?"
MSG_TEST_NOPASSWD="sudo does not ask this user for any authentication (NOPASSWD rule in the sudoers file): the YubiKey cannot be tested and would not protect sudo. Remove the NOPASSWD rule first. Nothing was changed."
MSG_ROLLBACK_DONE="The previous configuration was restored."
MSG_ROLLBACK_FAIL="WARNING: the previous configuration could NOT be restored completely. Do not close this terminal: as root, copy these files back by hand (copy -> file):"

MSG_BACKUP_TITLE="Add a backup key"
MSG_NEED_MAIN_KEY="Register the main key first."
MSG_BACKUP_INSERT_MAIN="First insert the MAIN key (already registered), to read its serial number."
MSG_BACKUP_REMOVE_FIRST="Remove the first key and insert the backup key."
MSG_BACKUP_SAME_KEY="This is a YubiKey that is already registered. Insert a different key as backup."
MSG_SERIAL_UNKNOWN="The serial number of this key cannot be read, so it is impossible to check that it is a different key."
MSG_BACKUP_CONFIRM_DIFFERENT="Is the inserted key really a different YubiKey from the main one?"
MSG_BACKUP_DONE="Backup key added. Registered keys:"
MSG_REREG_TITLE="Register the main key again"
MSG_REREG_CONFIRM="All keys registered for this user will be replaced by the key you insert now. Continue?"
MSG_REREG_MODE_BLOCK="In mode 2 (YubiKey and password) or 3 (YubiKey only) the keys cannot be replaced: switch to mode 1 (YubiKey or password) first."
MSG_REREG_DONE="Key registered again. Register a backup key again too."

MSG_MODE_TITLE="Change access mode"
MSG_MODE_CURRENT="Current mode:"
MSG_MODE_1="1. YubiKey OR password: the key (touch, plus the PIN when the PIN is enabled), or the account password instead. If the key is missing or fails, the password is asked."
MSG_MODE_2="2. YubiKey AND password: the key first (touch, plus the PIN when the PIN is enabled), then the account password as well. Without the key, access is denied even with the right password."
MSG_MODE_3="3. YubiKey only: the key (touch, plus the PIN when the PIN is enabled). The password is not accepted. Without the key, access is denied."
MSG_MODE_APPLIES="The mode applies to sudo, polkit and the login and lock screen together."
MSG_MODE_CHOOSE="Choose the mode (1, 2 or 3), or Enter to cancel:"
MSG_MODE_SAME="This is already the current mode."
MSG_MODE_NEED_BACKUP="You have no backup key (a second, different YubiKey registered from the menu: Add a backup key)."
MSG_MODE_SAME_KEY="Your registered keys are all on the same physical YubiKey (same serial number): you have no real backup key."
MSG_MODE_USERS_ONE_KEY="These users have no backup key either (a backup key is added by running this script as that user):"
MSG_MODE_NO_BACKUP_TITLE="NO BACKUP KEY"
MSG_MODE_NO_BACKUP_RISK="If that key breaks or is lost, the only way out is the emergency restore from a live USB, and if the disk is encrypted the disk passphrase is needed too. Recommended: add a backup key first."
MSG_RISK_TYPE="To continue anyway, type exactly:"
MSG_RISK_PHRASE="ACCEPT"
MSG_MODE_WARN_TITLE="READ CAREFULLY"
MSG_MODE_WARN_1="Without a working YubiKey you will not be able to use sudo, and you will not be able to log in from the login screen."
MSG_MODE_WARN_2="The text console (Ctrl+Alt+F3) is NOT a way out: it accepts the password to log in, but sudo still requires the key, so you cannot undo the change from there."
MSG_MODE_WARN_3="The only way out without a key is the emergency restore: start the computer from a live USB, run this script and choose Emergency restore."
MSG_MODE_WARN_NOT_COVERED="Still accepted with the password alone: the text console and SSH login, su with the root password (if root has a password), and lock screens other than the ones configured here (for example KDE Plasma)."
MSG_MODE_WARN_UNCOVERED="Also not covered on this system (PAM file missing or with an unknown layout):"
MSG_MODE_WARN_USERS="These users have no registered key: for them sudo and the login screen keep asking for the password only:"
MSG_MODE_CONFIRM="Do you want to switch to this mode?"
MSG_MODE_TEST_FIRST="The mode is applied and sudo is tested. If the test fails or is interrupted, everything is undone automatically."
MSG_MODE_DONE="Access mode changed to"

MSG_PIN_TITLE="Enable / disable the PIN"
MSG_PIN_CURRENT="PIN currently:"
MSG_PIN_OFF_WARN="Without the PIN the key alone is enough: in mode 1 (YubiKey or password) and mode 3 (YubiKey only), anyone who has the key, for example because it was left plugged into the computer, can log in and use sudo."
MSG_PIN_DISABLE_Q="Disable the PIN? From now on a touch of the key will be enough."
MSG_PIN_ENABLE_Q="Enable the PIN? From now on the PIN will be asked together with the touch."
MSG_PIN_CHECK_KEYS="Every registered key needs a FIDO2 PIN: insert your keys one at a time."
MSG_PIN_CHECK_KEY_N="Key"
MSG_PIN_OTHER_USERS="These users also have registered keys: their keys must have a FIDO2 PIN too, otherwise they cannot authenticate with the key:"
MSG_PIN_DONE_ON="PIN enabled for sudo, polkit and the login screen."
MSG_PIN_DONE_OFF="PIN disabled for sudo, polkit and the login screen."

MSG_RESTORE_TITLE="Uninstall"
MSG_RESTORE_CONFIRM="Remove the YubiKey configuration from sudo, polkit and the login screen? Backups stay in /var/backups/yubikey-llt."
MSG_RESTORE_PAM_OK="YubiKey lines removed from:"
MSG_REMOVE_KEYS_QUESTION="Also delete the keys registered for this user?"
MSG_KEYS_REMOVED="Registered keys deleted."
MSG_REMOVE_PACKAGES_QUESTION="Do you want to remove the installed packages too?"
MSG_REMOVE_PACKAGES_LIST="Packages added by the installation:"
MSG_REMOVE_PACKAGES_NONE="No packages were added by the installation: nothing to remove."
MSG_PACKAGES_REMOVED="Packages removed."
MSG_PACKAGES_REMOVE_FAIL="Could not remove the packages."
MSG_PACKAGES_REMOVE_DEPS="The packages were not removed, because these other packages would be removed too:"
MSG_RESTORE_DONE="Uninstall complete. The password works as before."
MSG_RESTORE_FAIL="Uninstall did not complete."

MSG_EMERG_TITLE="Emergency restore"
MSG_EMERG_NOT_LIVE="This works only from a live system: start the computer from a live USB, run this script there and choose Emergency restore."
MSG_EMERG_HIBERNATE="If the blocked system is hibernated (suspended to disk), stop here: start it normally and shut it down first."
MSG_EMERG_LIST="Partitions found:"
MSG_EMERG_CHOOSE="Number of the partition with the blocked system (Enter to cancel):"
MSG_EMERG_NONE="No suitable partition found."
MSG_EMERG_LUKS="Encrypted partition (LUKS): type the disk passphrase."
MSG_EMERG_LUKS_FAIL="Could not unlock the partition."
MSG_EMERG_LVM_CHOOSE="Logical volumes found. Number of the system volume:"
MSG_EMERG_MOUNT_FAIL="Could not mount the partition."
MSG_EMERG_NOT_ROOT="This partition does not contain a Linux system (/etc/pam.d not found)."
MSG_EMERG_ROOT_FOUND="System found in:"
MSG_EMERG_ROOT_CONFIRM="Is this the blocked system?"
MSG_EMERG_FOUND="Files with YubiKey lines:"
MSG_EMERG_DAMAGED="Damaged PAM files (empty or without authentication lines):"
MSG_EMERG_NOTHING="No YubiKey lines and no damaged PAM files found in this system."
MSG_EMERG_ACTION="What to do?"
MSG_EMERG_OPT_REMOVE="1. Remove the YubiKey lines (recommended)"
MSG_EMERG_OPT_ORIG="2. Put back the original copies from /var/backups/yubikey-llt (from before the first installation: they can be old)"
MSG_EMERG_OPT_CANCEL="3. Cancel"
MSG_EMERG_NO_BACKUPS="No original copy found in /var/backups/yubikey-llt of that system"
MSG_EMERG_NO_BACKUP_FILE="No backup copy available for"
MSG_EMERG_ORIG_DATE="original copy from"
MSG_EMERG_FAILED="WARNING: these files were NOT fixed. Do not restart yet:"
MSG_EMERG_MANUAL="You can fix them by hand (as root), for example:"
MSG_EMERG_DONE="Done. Restart without the live USB and log in with your password."
MSG_EMERG_UNMOUNTED="Partition unmounted."
MSG_EMERG_UMOUNT_AFTER="The partition stays mounted. When you are done, unmount it with:"
MSG_EMERG_UMOUNT_FAIL="Could not unmount the partition: wait a moment, then shut down the live system normally."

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
# are read, and the text may not contain $, `, " or control characters
# (escape sequences could hide or rewrite the warnings on the terminal).
load_lang() {
    local code=$1 file line re
    [[ "$code" =~ ^[a-z]{2,3}$ ]] || code="en"
    file="$LANG_DIR/lang_${code}.sh"
    [[ -f "$file" ]] || file="$LANG_DIR/lang_en.sh"
    [[ -f "$file" ]] || return 0
    re='^((MSG|OPT)_[A-Z0-9_]+)="([^"`$[:cntrl:]]*)"[[:space:]]*$'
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
log_hint() { [[ "$LOG_FILE" == /dev/null ]] || say "$MSG_LOG_HINT $LOG_FILE"; }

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

# 0 if the user has a real backup key: at least 2 keys and, when the serial
# numbers of all keys are known, at least 2 different YubiKeys.
has_backup_key() {
    local s
    [[ "$(key_count "$1")" -ge 2 ]] || return 1
    s=$(state_get "SERIALS_$1")
    [[ -z "$s" || "$s" == *"?"* ]] && return 0
    [[ "$(tr ' ' '\n' <<<"$s" | grep -E '^[0-9]+$' | sort -u | wc -l)" -ge 2 ]]
}

# Lines of the YubiKey block of a PAM file (without the markers).
pam_block_lines() {
    awk -v b="$PAM_BEGIN" -v e="$PAM_END" '$0 == b { on = 1; next } $0 == e { on = 0 } on' "$1"
}

# Mode of the YubiKey block in a PAM file: 0 = none, 1, 2 or 3.
pam_file_mode() {
    local f=$1 block
    if [[ ! -r "$f" ]]; then echo 0; return; fi
    if ! grep -qxF "$PAM_BEGIN" "$f"; then
        if grep -qxF "$LEGACY_PAM_LINE" "$f"; then echo 1; else echo 0; fi
        return
    fi
    block=$(pam_block_lines "$f")
    if grep -q 'pam_deny\.so' <<<"$block"; then
        echo 3
    elif grep -qE '^[[:space:]]*auth[[:space:]]+required[[:space:]]+pam_u2f\.so' <<<"$block"; then
        echo 2
    else
        echo 1
    fi
}

# PIN setting of the YubiKey block: 1 = required, 0 = not required, empty = no block.
pam_file_pin() {
    local f=$1
    [[ -r "$f" ]] || return 0
    if ! grep -qxF "$PAM_BEGIN" "$f"; then
        grep -qxF "$LEGACY_PAM_LINE" "$f" && echo 1
        return 0
    fi
    if pam_block_lines "$f" | grep -qE '(^|[[:space:]])pinverification=0([[:space:]]|$)'; then echo 0; else echo 1; fi
}

# A PAM file the block can be added to: a regular file (not a link) with the
# line that loads the main password stack, or already holding the block.
pam_supported() {
    local f=$1
    [[ -f "$f" && ! -L "$f" ]] || return 1
    grep -qE "$MAIN_AUTH_ERE" "$f" || grep -qxF "$PAM_BEGIN" "$f"
}

current_mode() { pam_file_mode "$PAM_DIR/sudo"; }

login_mode() {
    if [[ -z "$DM_PAM" ]]; then echo 0; else pam_file_mode "$PAM_DIR/$DM_PAM"; fi
}

# Administrator services covered on this system (sudo first).
covered_admin_services() {
    local s
    for s in $ADMIN_SERVICES; do
        if [[ "$s" == "sudo" ]] || pam_supported "$PAM_DIR/$s"; then echo "$s"; fi
    done
}

# Administrator services present but NOT covered (unknown layout, link, or
# only in /usr/lib/pam.d, which this tool never edits).
uncovered_admin_services() {
    local s
    for s in $ADMIN_SERVICES; do
        [[ "$s" == "sudo" ]] && continue
        if [[ -e "$PAM_DIR/$s" ]]; then
            pam_supported "$PAM_DIR/$s" || echo "$s"
        elif [[ -e "/usr/lib/pam.d/$s" ]]; then
            echo "$s"
        fi
    done
}

# Login + lock screen services present on this system.
login_services() {
    local s
    [[ -n "$DM_PAM" ]] && pam_supported "$PAM_DIR/$DM_PAM" && echo "$DM_PAM"
    for s in $LOCK_SERVICES; do pam_supported "$PAM_DIR/$s" && echo "$s"; done
    return 0
}

# 0 if any login service already has the YubiKey block.
login_configured() {
    local s
    for s in $(login_services); do
        [[ "$(pam_file_mode "$PAM_DIR/$s")" -gt 0 ]] && return 0
    done
    return 1
}

# 0 if every service of the list has exactly <mode> and <pin>.
services_match() {
    local mode=$1 pin=$2 s
    shift 2
    for s in "$@"; do
        [[ "$(pam_file_mode "$PAM_DIR/$s")" == "$mode" && "$(pam_file_pin "$PAM_DIR/$s")" == "$pin" ]] || return 1
    done
    return 0
}

# 0 if sudo, the other administrator services and (when configured) the login
# services all use the same mode and PIN setting.
config_consistent() {
    local mode pin
    mode=$(current_mode)
    pin=$(pam_file_pin "$PAM_DIR/sudo")
    # shellcheck disable=SC2046  # lists of service names
    services_match "$mode" "$pin" $(covered_admin_services) || return 1
    if login_configured; then
        # shellcheck disable=SC2046
        services_match "$mode" "$pin" $(login_services) || return 1
    fi
    return 0
}

# PIN setting in force: from the sudo block, otherwise from the state file
# (choice made during an unfinished installation), otherwise empty.
pin_setting() {
    local p
    p=$(pam_file_pin "$PAM_DIR/sudo")
    [[ -z "$p" ]] && p=$(state_get PIN)
    [[ "$p" =~ ^[01]$ ]] && echo "$p"
    return 0
}

# Automatic login enabled in the display manager configuration.
autologin_enabled() {
    local f
    for f in /etc/gdm3/custom.conf /etc/gdm/custom.conf /etc/gdm3/daemon.conf; do
        [[ -r "$f" ]] && grep -qiE '^[[:space:]]*AutomaticLoginEnable[[:space:]]*=[[:space:]]*true' "$f" && return 0
    done
    for f in /etc/lightdm/lightdm.conf /etc/lightdm/lightdm.conf.d/*.conf; do
        [[ -r "$f" ]] && grep -qE '^[[:space:]]*autologin-user[[:space:]]*=[[:space:]]*[^[:space:]]' "$f" && return 0
    done
    for f in /etc/sddm.conf /etc/sddm.conf.d/*.conf; do
        [[ -r "$f" ]] || continue
        awk '/^[[:space:]]*\[/ { sec = $0 } sec ~ /\[Autologin\]/ && /^[[:space:]]*User[[:space:]]*=[[:space:]]*[^[:space:]]/ { found = 1 } END { exit !found }' "$f" && return 0
    done
    return 1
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

# PIN setting in colour: green = required, yellow = not required.
pin_label() {
    if [[ "$1" == "0" ]]; then echo "${C_YELLOW}$MSG_STATUS_PIN_OFF${C_RESET}"
    else echo "${C_GREEN}$MSG_STATUS_PIN_ON${C_RESET}"; fi
}

# Prints the status summary. The first line is the overall installation state:
# complete, not installed or incomplete. Sets STATUS_INCOMPLETE=1 when the
# installation was started but is unfinished.
# The installation counts as started only when a key is registered or sudo /
# login screen is active: a state file holding only the list of packages kept
# after an uninstall does not count.
print_status() {
    local user=$1 keys mode lmode started=0 pkgs pin others u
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
    if [[ "$keys" -gt 0 ]] && has_backup_key "$user"; then say "$MSG_STATUS_KEYS $user: ${C_GREEN}$keys${C_RESET}"
    elif [[ "$keys" -gt 0 ]]; then say "$MSG_STATUS_KEYS $user: ${C_RED}$keys ($MSG_STATUS_NO_BACKUP)${C_RESET}"
    else say "$MSG_STATUS_KEYS $user: ${C_YELLOW}0${C_RESET}"; fi
    if [[ "$mode" -gt 0 ]]; then say "$MSG_STATUS_SUDO: ${C_GREEN}$MSG_STATUS_ACTIVE, $(mode_label "$mode")${C_RESET}"
    else say "$MSG_STATUS_SUDO: ${C_YELLOW}$MSG_STATUS_INACTIVE${C_RESET}"; fi
    if [[ -z "$DM_PAM" ]]; then say "$MSG_STATUS_LOGIN: $MSG_STATUS_NO_DM"
    elif [[ "$lmode" -gt 0 ]]; then say "$MSG_STATUS_LOGIN ($DM_NAME): ${C_GREEN}$MSG_STATUS_ACTIVE, $(mode_label "$lmode")${C_RESET}"
    else say "$MSG_STATUS_LOGIN ($DM_NAME): ${C_YELLOW}$MSG_STATUS_INACTIVE${C_RESET}"; fi
    if [[ "$mode" -gt 0 ]]; then
        pin=$(pam_file_pin "$PAM_DIR/sudo")
        say "$MSG_STATUS_PIN: $(pin_label "$pin")"
        [[ "$pin" == "0" && "$mode" != "2" ]] && warn "$MSG_PIN_OFF_WARN"
        config_consistent || warn "$MSG_STATUS_MISMATCH"
        others=$(for u in $(getent group "$KEY_GROUP" | cut -d: -f4 | tr ',' ' '); do
            [[ "$u" == "$user" ]] || has_backup_key "$u" || echo "$u"; done | xargs)
        [[ -n "$others" ]] && alert "$MSG_STATUS_USERS_NO_BACKUP $others"
        [[ $pkgs -eq 0 ]] && alert "$MSG_STATUS_MODULE_MISSING"
    fi
    if [[ "$lmode" -gt 0 ]] && autologin_enabled; then warn "$MSG_STATUS_AUTOLOGIN"; fi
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
# The hash is kept in LOCAL_HASH: the root part runs only a root-owned copy
# whose hash is identical to it.
# ==============================================================================
LOCAL_HASH=""
check_integrity() {
    local remote_hash="" tmp
    LOCAL_HASH=$(sha256sum "$SCRIPT_PATH" | awk '{ print $1 }')

    title "$MSG_INTEGRITY_TITLE"
    say "$MSG_CHECKING"
    tmp=$(mktemp)
    if curl -fsSL --proto '=https' --connect-timeout 5 --max-time 15 -o "$tmp" "$REMOTE_SIG_URL" 2>/dev/null; then
        remote_hash=$(tr -d '[:space:]' < "$tmp")
        [[ "$remote_hash" =~ ^[0-9a-f]{64}$ ]] || remote_hash=""
    fi
    rm -f "$tmp"

    if [[ -z "$remote_hash" ]]; then
        say "$MSG_HASH_LOCAL  $LOCAL_HASH"
        say "$MSG_HASH_REMOTE  ${C_YELLOW}$MSG_HASH_OFFLINE${C_RESET}"
    elif [[ "$LOCAL_HASH" == "$remote_hash" ]]; then
        say "$MSG_HASH_LOCAL  ${C_GREEN}$LOCAL_HASH${C_RESET}"
        say "$MSG_HASH_REMOTE  ${C_GREEN}$remote_hash${C_RESET}"
        ok "$MSG_HASH_OK"
    else
        say "$MSG_HASH_LOCAL  ${C_RED}$LOCAL_HASH${C_RESET}"
        say "$MSG_HASH_REMOTE  $remote_hash"
        alert "$MSG_HASH_MISMATCH"
    fi
    echo
    say "$MSG_VERIFY_YOURSELF"
    say "  $REMOTE_SIG_PAGE"
    echo

    if [[ -n "$remote_hash" && "$LOCAL_HASH" == "$remote_hash" ]]; then
        pause "$MSG_PRESS_ENTER"
        return 0
    fi
    if ! ask_yn "$MSG_PROCEED_ANYWAY" N; then
        say "$MSG_ABORTED"
        exit 1
    fi
}

# ==============================================================================
# ROOT PART - files, temporary files and rollback
# ==============================================================================

fail() { echo "ERROR: $*" >&2; return 1; }

# Private work folder of the root part (removed on exit) for temporary files.
WORK_DIR=""
rtmp() { mktemp "$WORK_DIR/tmp.XXXXXX"; }

# Log in a root-only folder. A folder or file that is a link, or a folder not
# owned by root, is never used (on some systems /var/log is writable by the
# syslog group, so a prepared link could redirect the writes).
init_log() {
    if [[ -L "$LOG_DIR" ]] || { [[ -e "$LOG_DIR" ]] && { [[ ! -d "$LOG_DIR" ]] || [[ "$(stat -c %u "$LOG_DIR")" != "0" ]]; }; }; then
        LOG_FILE=/dev/null
        return 1
    fi
    if ! install -d -m 700 -o root -g root "$LOG_DIR" || ! chmod 700 "$LOG_DIR"; then
        LOG_FILE=/dev/null
        return 1
    fi
    [[ -L "$LOG_FILE" ]] && rm -f "$LOG_FILE"
    touch "$LOG_FILE" 2>/dev/null && chmod 600 "$LOG_FILE" 2>/dev/null
    return 0
}

# Copy a file to a backup folder. The first copy ever is kept as .orig.
# The path of the new timestamped copy is left in LAST_BACKUP.
LAST_BACKUP=""
backup_file() {
    local f=$1 dir=${2:-$BACKUP_DIR} name
    name=$(basename "$f")
    LAST_BACKUP=""
    install -d -m 700 "$dir" || return 1
    [[ -e "$dir/$name.orig" ]] || cp -a -- "$f" "$dir/$name.orig" || return 1
    LAST_BACKUP="$dir/$name.$(date +%Y%m%d-%H%M%S.%N)"
    cp -a -- "$f" "$LAST_BACKUP"
}

# Replace the content of $2 with the content of $1, atomically: a temporary
# copy of $2 (same owner, mode, ACLs and SELinux label) is filled, synced to
# disk and renamed over $2. A failure at any point leaves $2 untouched.
# Links are never replaced.
ATOMIC_TMP=""
write_file() {
    local src=$1 dst=$2 dir
    [[ -L "$dst" ]] && { fail "refusing to replace a symbolic link: $dst"; return 1; }
    dir=$(dirname -- "$dst")
    ATOMIC_TMP=$(mktemp "$dir/.yubikey-llt.XXXXXX") || { ATOMIC_TMP=""; fail "cannot create a temporary file in $dir"; return 1; }
    if [[ -e "$dst" ]] && ! cp -a -- "$dst" "$ATOMIC_TMP"; then
        rm -f -- "$ATOMIC_TMP"; ATOMIC_TMP=""
        fail "cannot copy the attributes of $dst"; return 1
    fi
    if ! cat -- "$src" > "$ATOMIC_TMP" || ! cmp -s -- "$src" "$ATOMIC_TMP"; then
        rm -f -- "$ATOMIC_TMP"; ATOMIC_TMP=""
        fail "cannot write the new content of $dst"; return 1
    fi
    sync -- "$ATOMIC_TMP" 2>/dev/null || sync
    if ! mv -f -- "$ATOMIC_TMP" "$dst"; then
        rm -f -- "$ATOMIC_TMP"; ATOMIC_TMP=""
        fail "cannot replace $dst"; return 1
    fi
    ATOMIC_TMP=""
    sync -- "$dir" 2>/dev/null || sync
    # Running system with SELinux: make sure the label is the right one.
    # Not from a live system, where the paths belong to another system.
    if [[ -z "$EM_MNT" ]] && command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled 2>/dev/null; then
        command -v restorecon >/dev/null 2>&1 && restorecon -- "$dst" 2>/dev/null
    fi
    return 0
}

# --- All-or-nothing changes ---------------------------------------------------
# snapshot_begin saves a copy of every file that is about to change, in a
# root-only folder under BACKUP_DIR. Until snapshot_commit, an error or an
# interruption (Ctrl+C, closed terminal, kill) puts every file back.
SNAP_DIR="" SNAP_ACTIVE=0
SNAP_FILES=()
snapshot_begin() {
    local f i=0
    install -d -m 700 "$BACKUP_DIR" || return 1
    SNAP_DIR=$(mktemp -d "$BACKUP_DIR/rollback.XXXXXX") || { SNAP_DIR=""; return 1; }
    SNAP_FILES=()
    for f in "$@"; do
        if [[ -e "$f" ]]; then
            cp -a -- "$f" "$SNAP_DIR/$i" || { rm -rf -- "$SNAP_DIR"; SNAP_DIR=""; return 1; }
        else
            : > "$SNAP_DIR/$i.absent" || { rm -rf -- "$SNAP_DIR"; SNAP_DIR=""; return 1; }
        fi
        SNAP_FILES+=("$f")
        i=$((i + 1))
    done
    SNAP_ACTIVE=1
    log_line "snapshot $SNAP_DIR: $*"
}

snapshot_commit() {
    [[ -n "$SNAP_DIR" ]] && rm -rf -- "$SNAP_DIR"
    SNAP_DIR="" SNAP_ACTIVE=0 SNAP_FILES=()
}

# Put every saved file back. Returns 1 if any file could not be restored;
# in that case the copies are kept and listed in SNAP_FAILED.
SNAP_FAILED=()
snapshot_restore() {
    local i f rc=0
    SNAP_FAILED=()
    [[ $SNAP_ACTIVE -eq 1 ]] || return 0
    for i in "${!SNAP_FILES[@]}"; do
        f=${SNAP_FILES[$i]}
        if [[ -e "$SNAP_DIR/$i" ]]; then
            cmp -s -- "$SNAP_DIR/$i" "$f" && continue
            if ! write_file "$SNAP_DIR/$i" "$f" 2>>"$LOG_FILE"; then
                rc=1
                SNAP_FAILED+=("$SNAP_DIR/$i -> $f")
            fi
        elif [[ -e "$SNAP_DIR/$i.absent" && -e "$f" ]]; then
            rm -f -- "$f" || { rc=1; SNAP_FAILED+=("rm $f"); }
        fi
    done
    log_line "rollback $SNAP_DIR: rc=$rc"
    SNAP_ACTIVE=0
    if [[ $rc -eq 0 ]]; then
        rm -rf -- "$SNAP_DIR"
        SNAP_DIR="" SNAP_FILES=()
    fi
    return $rc
}

# Rollback with the result on screen.
rollback_all() {
    local line
    if snapshot_restore; then
        ok "$MSG_ROLLBACK_DONE"
        return 0
    fi
    alert "$MSG_ROLLBACK_FAIL"
    for line in "${SNAP_FAILED[@]}"; do alert "  $line"; done
    log_hint
    return 1
}

# Exit handler of the root part: an interrupted change is undone, then
# temporary files and mounts are cleaned up.
root_on_exit() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [[ $SNAP_ACTIVE -eq 1 ]]; then
        echo
        err "$MSG_INTERRUPTED"
        rollback_all
        rc=1
    fi
    [[ -n "$ATOMIC_TMP" ]] && rm -f -- "$ATOMIC_TMP"
    emergency_cleanup
    [[ -n "$WORK_DIR" ]] && rm -rf -- "$WORK_DIR"
    exit "$rc"
}

# --- PAM block ---------------------------------------------------------------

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

# Markers in the right order: every "begin" is followed by an "end" before
# the next "begin", and no "end" comes without a "begin".
markers_valid() {
    awk -v b="$PAM_BEGIN" -v e="$PAM_END" '
        $0 == b { if (on) bad = 1; on = 1; next }
        $0 == e { if (!on) bad = 1; on = 0 }
        END { exit (bad || on) ? 1 : 0 }
    ' "$1"
}

# strip_block with checks: exactly the lines of the block (and the legacy
# line) are removed, and the line of the main password stack is still there.
strip_checked() {
    local f=$1 out expect before after
    markers_valid "$f" || { fail "$f has yubikey-llt markers in the wrong order"; return 1; }
    out=$(rtmp) || return 1
    strip_block "$f" > "$out" || return 1
    expect=$(awk -v b="$PAM_BEGIN" -v e="$PAM_END" -v legacy="$LEGACY_PAM_LINE" '
        $0 == b { on = 1 }
        on { n++; if ($0 == e) on = 0; next }
        $0 == legacy { n++ }
        END { print n + 0 }' "$f")
    before=$(awk 'END { print NR }' "$f")
    after=$(awk 'END { print NR }' "$out")
    [[ $((before - after)) -eq "$expect" ]] || { fail "unexpected result while removing the block from $f"; return 1; }
    [[ "$(grep -cE "$MAIN_AUTH_ERE" "$f")" == "$(grep -cE "$MAIN_AUTH_ERE" "$out")" ]] || { fail "the main auth line of $f would be lost"; return 1; }
    cat "$out"
}

u2f_opts() { echo "authfile=$AUTHFILE cue origin=$U2F_ORIGIN appid=$U2F_ORIGIN pinverification=$1"; }

# The YubiKey block for a mode and a PIN setting. The first line skips the
# block for users who are not in the KEY_GROUP group (users without a
# registered key), so they keep authenticating with the password only, in
# every mode.
#   1: sufficient          -> key, or the rest of the stack (password)
#   2: required            -> key, then the password as well
#   3: sufficient + deny   -> key, nothing else is accepted
# pam_u2f has no nouserok on purpose: a user of the group whose key entry is
# missing is refused (fail closed) instead of falling back to the password.
pam_block() {
    local mode=$1 pin=$2
    echo "$PAM_BEGIN"
    case "$mode" in
        1) echo "auth [success=ignore default=1] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth sufficient pam_u2f.so $(u2f_opts "$pin")" ;;
        2) echo "auth [success=ignore default=1] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth required pam_u2f.so $(u2f_opts "$pin")" ;;
        3) echo "auth [success=ignore default=2] pam_succeed_if.so quiet user ingroup $KEY_GROUP"
           echo "auth sufficient pam_u2f.so $(u2f_opts "$pin")"
           echo "auth requisite pam_deny.so" ;;
    esac
    echo "$PAM_END"
}

# Write the block for <mode> and <pin> into a PAM file, replacing any previous
# block. The block goes right before the line that loads the main password
# stack, so that checks placed above it (pam_nologin, "user != root", ...)
# stay in force. Sets PAM_CHANGED=1 when the file was rewritten.
PAM_CHANGED=0
pam_set_mode() {
    local f=$1 mode=$2 pin=$3 backup_dir=${4:-$BACKUP_DIR} tmp_clean tmp_new tmp_block
    [[ "$mode" =~ ^[123]$ ]] || { fail "invalid mode: $mode"; return 1; }
    [[ "$pin" =~ ^[01]$ ]] || { fail "invalid PIN setting: $pin"; return 1; }
    [[ -f "$f" && ! -L "$f" ]] || { fail "not a regular file: $f"; return 1; }

    if ! { tmp_clean=$(rtmp) && tmp_new=$(rtmp) && tmp_block=$(rtmp); }; then fail "mktemp failed"; return 1; fi
    strip_checked "$f" > "$tmp_clean" || return 1
    if grep -q 'pam_u2f\.so' "$tmp_clean"; then
        fail "$f already contains a pam_u2f line not created by this tool"
        return 1
    fi
    pam_block "$mode" "$pin" > "$tmp_block"
    if ! awk -v blockfile="$tmp_block" -v re="$MAIN_AUTH_ERE" '
        BEGIN { while ((getline l < blockfile) > 0) blk = blk l "\n" }
        !done && $0 ~ re { printf "%s", blk; done = 1 }
        { print }
        END { exit (done ? 0 : 3) }
    ' "$tmp_clean" > "$tmp_new"; then
        fail "no main auth line found in $f"
        return 1
    fi
    cmp -s "$tmp_new" "$f" && return 0
    backup_file "$f" "$backup_dir" || { fail "backup failed: $f"; return 1; }
    write_file "$tmp_new" "$f" || { fail "cannot write $f (left unchanged)"; return 1; }
    PAM_CHANGED=1
    if [[ "$(pam_file_mode "$f")" != "$mode" || "$(pam_file_pin "$f")" != "$pin" ]]; then
        write_file "$LAST_BACKUP" "$f"
        fail "verification failed: $f (previous content put back)"
        return 1
    fi
    log_line "PAM $f -> mode $mode, pin $pin"
}

# Remove the YubiKey block from a PAM file.
pam_remove() {
    local f=$1 backup_dir=${2:-$BACKUP_DIR} tmp
    [[ -f "$f" ]] || return 0
    [[ "$(pam_file_mode "$f")" != "0" ]] || return 0
    [[ ! -L "$f" ]] || { fail "not a regular file: $f"; return 1; }
    tmp=$(rtmp) || return 1
    strip_checked "$f" > "$tmp" || return 1
    backup_file "$f" "$backup_dir" || { fail "backup failed: $f"; return 1; }
    write_file "$tmp" "$f" || return 1
    if [[ "$(pam_file_mode "$f")" != "0" ]]; then
        write_file "$LAST_BACKUP" "$f"
        fail "verification failed: $f (previous content put back)"
        return 1
    fi
    log_line "PAM $f -> removed"
}

# --- State file (root) ----------------------------------------------------------
state_write() {
    local key=$1 value=$2 file=$3 del=$4 tmp
    install -d -m 755 "$(dirname "$file")" || return 1
    [[ -f "$file" ]] || install -m 644 /dev/null "$file" || return 1
    tmp=$(rtmp) || return 1
    awk -F= -v k="$key" '$1 != k' "$file" > "$tmp" || return 1
    [[ "$del" == "del" ]] || printf '%s=%s\n' "$key" "$value" >> "$tmp" || return 1
    write_file "$tmp" "$file" || return 1
    chmod 644 "$file"
}
state_set() { state_write "$1" "$2" "${3:-$STATE_FILE}" set; }
state_del() { [[ -f "${2:-$STATE_FILE}" ]] || return 0; state_write "$1" "" "${2:-$STATE_FILE}" del; }

# state_set with a warning on screen when it fails (used where the state is
# only informative and the operation can go on).
state_set_warn() { state_set "$@" 2>>"$LOG_FILE" || warn "$MSG_STATE_FAIL $STATE_FILE"; }

# --- Key file -----------------------------------------------------------------

# Write a new key file content with the right owner and permissions.
# 0644: the file holds public keys only, and some greeters read it without
# root rights.
authfile_write() {
    write_file "$1" "$AUTHFILE" || return 1
    chown root:root "$AUTHFILE" && chmod 644 "$AUTHFILE"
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
    tmp=$(rtmp) || return 1
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp" || return 1
    printf '%s\n' "$line" >> "$tmp" || return 1
    if [[ -s "$AUTHFILE" ]]; then backup_file "$AUTHFILE" || return 1; fi
    authfile_write "$tmp" || return 1
    log_line "key file: $mode for $user"
    sync_key_group
}

remove_keys() {
    local user=$1 tmp
    [[ -f "$AUTHFILE" ]] || return 0
    tmp=$(rtmp) || return 1
    awk -F: -v u="$user" '$1 != u' "$AUTHFILE" > "$tmp" || return 1
    backup_file "$AUTHFILE" || return 1
    authfile_write "$tmp" || return 1
    [[ "$(key_count "$user")" -eq 0 ]] || { fail "keys of $user still present"; return 1; }
    log_line "key file: removed $user"
    sync_key_group
}

# Add (pin=1) or remove (pin=0) the +pin flag on every credential of the key
# file. pam_u2f asks for the PIN when the PAM line has pinverification=1 OR
# the credential has +pin, so turning the PIN off needs both changes.
authfile_set_pin() {
    local pin=$1 tmp
    [[ -f "$AUTHFILE" ]] || return 0
    tmp=$(rtmp) || return 1
    awk -F: -v OFS=: -v pin="$pin" '
        NF < 2 { print; next }
        {
            for (i = 2; i <= NF; i++) {
                n = split($i, p, ",")
                if (n < 4) continue
                gsub(/\+pin/, "", p[4])
                if (pin == 1) p[4] = p[4] "+pin"
                s = p[1]
                for (j = 2; j <= n; j++) s = s "," p[j]
                $i = s
            }
            print
        }' "$AUTHFILE" > "$tmp" || return 1
    cmp -s "$tmp" "$AUTHFILE" && return 0
    backup_file "$AUTHFILE" || return 1
    authfile_write "$tmp" || return 1
    log_line "key file: +pin set to $pin"
}

# --- Group of the users with a key -------------------------------------------------

group_members() { getent group "$KEY_GROUP" | cut -d: -f4 | tr ',' '\n' | sed '/^$/d'; }
user_in_key_group() { group_members | grep -qxF "$1"; }

# Users of the key file that exist on this system and have at least one key.
users_with_keys() {
    [[ -r "$AUTHFILE" ]] || return 0
    awk -F: 'NF > 1 && $2 != "" { print $1 }' "$AUTHFILE" | while read -r u; do
        id -u "$u" >/dev/null 2>&1 && echo "$u"
    done
}

# Keep the KEY_GROUP group in line with the key file (members = users with at
# least one registered key) and check the result. Returns 1 if the group could
# not be aligned: a user with a key outside the group would skip the YubiKey,
# a user without keys inside the group would be refused in mode 2 and 3.
sync_key_group() {
    local u
    getent group "$KEY_GROUP" >/dev/null || log_run groupadd -r "$KEY_GROUP" || return 1
    for u in $(users_with_keys); do
        user_in_key_group "$u" || log_run gpasswd -a "$u" "$KEY_GROUP" || return 1
    done
    for u in $(group_members); do
        [[ "$(key_count "$u")" -gt 0 ]] || log_run gpasswd -d "$u" "$KEY_GROUP" || return 1
    done
    for u in $(users_with_keys); do user_in_key_group "$u" || { fail "$u is not in $KEY_GROUP"; return 1; }; done
    for u in $(group_members); do [[ "$(key_count "$u")" -gt 0 ]] || { fail "$u is in $KEY_GROUP without keys"; return 1; }; done
    return 0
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

# Remove packages, but only if nothing else would be removed with them.
# Returns 2 (and the other packages in REMOVE_EXTRA) when it would.
REMOVE_EXTRA=""
pkg_remove() {
    local p
    REMOVE_EXTRA=""
    for p in "$@"; do [[ "$p" =~ ^[a-z0-9][a-z0-9.+_-]*$ ]] || { fail "invalid package name: $p"; return 1; }; done
    case "$FAMILY" in
        debian)
            REMOVE_EXTRA=$(apt-get -s remove "$@" 2>>"$LOG_FILE" | awk '/^Remv / { sub(/:.*/, "", $2); print $2 }' |
                grep -vxF -f <(printf '%s\n' "$@") | xargs)
            [[ -z "$REMOVE_EXTRA" ]] || return 2
            DEBIAN_FRONTEND=noninteractive log_run apt-get remove -y "$@" ;;
        fedora)
            # rpm -e --test fails when other installed packages need these ones.
            if ! log_run rpm -e --test "$@"; then
                REMOVE_EXTRA=$(rpm -q --whatrequires "$@" 2>/dev/null | grep -v 'no package requires' | xargs)
                return 2
            fi
            log_run dnf remove -y "$@" ;;
        arch)   log_run pacman -R --noconfirm "$@" ;;   # -R refuses when other packages need them
        *)      return 1 ;;
    esac
}

# --- udev (only for the COSMIC greeter, which reads the key as an unprivileged user) ---
# Access is given to a dedicated group holding only the greeter user, not to
# plugdev: any member of plugdev could otherwise talk to the key directly and,
# for example, use up the PIN attempts.
setup_udev() {
    local tmp
    getent group "$GREETER_GROUP" >/dev/null || log_run groupadd -r "$GREETER_GROUP" || return 1
    tmp=$(rtmp) || return 1
    echo "KERNEL==\"hidraw*\", SUBSYSTEM==\"hidraw\", ATTRS{idVendor}==\"1050\", MODE=\"0660\", GROUP=\"$GREETER_GROUP\", TAG+=\"uaccess\"" > "$tmp" || return 1
    write_file "$tmp" "$UDEV_RULE" || return 1
    chmod 644 "$UDEV_RULE" || return 1
    if id cosmic-greeter >/dev/null 2>&1; then log_run usermod -aG "$GREETER_GROUP" cosmic-greeter || return 1; fi
    log_run udevadm control --reload-rules && log_run udevadm trigger --subsystem-match=hidraw
}

remove_udev() {
    local f changed=0
    for f in "$UDEV_RULE" "$LEGACY_UDEV_RULE"; do
        if [[ -f "$f" ]]; then rm -f "$f" || return 1; changed=1; fi
    done
    # The cosmic-greeter user stays in plugdev (first versions): it may have been there before.
    if id cosmic-greeter >/dev/null 2>&1 && getent group "$GREETER_GROUP" >/dev/null; then
        log_run gpasswd -d cosmic-greeter "$GREETER_GROUP"
    fi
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

# Serial number of the single inserted YubiKey (empty when it cannot be read:
# no ykman, or a key that does not expose it).
key_serial() {
    local s
    command -v ykman >/dev/null 2>&1 || return 0
    s=$(timeout 10 ykman list --serials 2>/dev/null | head -n 1 | tr -d '[:space:]')
    [[ "$s" =~ ^[0-9]+$ ]] && echo "$s"
    return 0
}

# Serial numbers recorded for a user (state file), one per word.
user_serials() { state_get "SERIALS_$1"; }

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

# Exactly one key inserted.
wait_for_single_key() {
    wait_for_key "${1:-}" || return 1
    if [[ "$(fido_count)" -gt 1 ]]; then
        warn "$MSG_ONLY_ONE_KEY"
        while [[ "$(fido_count)" -gt 1 ]]; do sleep 1; done
    fi
    [[ "$(fido_count)" -eq 1 ]] || wait_for_key quiet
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

# Run a command that asks for the PIN (if required: CUR_PIN) and a touch,
# with guidance, attempt counter and retry. Returns 0 on success.
CUR_PIN=1
with_pin_attempts() {
    local consecutive=0 before after
    while true; do
        wait_for_key quiet || return 1
        show_pin_retries || return 1
        before=$PIN_RETRIES
        if [[ "$CUR_PIN" == "1" ]]; then say "$MSG_ENTER_PIN"; else say "$MSG_ENTER_PIN_IF_ASKED"; fi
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
    local args=(-u "$TARGET_USER" -o "$U2F_ORIGIN" -i "$U2F_ORIGIN")
    [[ "$CUR_PIN" == "1" ]] && args+=(-N)
    [[ "$REG_MODE" == "append" ]] && args+=(-n)
    log_line "\$ pamu2fcfg ${args[*]}"
    pamu2fcfg "${args[@]}" > "$REG_OUT" 2>>"$LOG_FILE" && [[ -s "$REG_OUT" ]]
}

# Record the serial number of the inserted key for the user (replace | append).
record_serial() {
    local user=$1 mode=$2 serial=$3 list=""
    [[ -n "$serial" ]] || serial="?"
    [[ "$mode" == "append" ]] && list=$(user_serials "$user")
    list=$(echo "$list $serial" | xargs)
    state_set_warn "SERIALS_$user" "$list"
}

# Guided registration. $1 = replace | append, $2 = PIN setting (1 | 0)
register_key() {
    local serial
    REG_MODE=$1
    CUR_PIN=$2
    REG_OUT=$(rtmp) || return 1
    wait_for_single_key quiet || return 1
    if [[ "$CUR_PIN" == "1" ]]; then ensure_pin || return 1; fi
    if ! with_pin_attempts register_cmd; then
        err "$MSG_REGISTER_FAIL"
        return 1
    fi
    serial=$(key_serial)
    if ! save_key "$TARGET_USER" "$REG_MODE" "$(head -n 1 "$REG_OUT")" 2>>"$LOG_FILE"; then
        err "$MSG_SAVE_KEY_FAIL"
        log_hint
        return 1
    fi
    record_serial "$TARGET_USER" "$REG_MODE" "$serial"
    ok "$MSG_KEY_REGISTERED"
}

# sudo test run as the target user, exactly as a normal sudo call.
# "sudo -K" removes every cached authentication of the user first.
sudo_test_cmd() {
    runuser -u "$TARGET_USER" -- sudo -K
    runuser -u "$TARGET_USER" -- sudo -v </dev/tty
}

# 0 if sudo lets the user in without any authentication (NOPASSWD).
sudo_needs_no_auth() {
    runuser -u "$TARGET_USER" -- sudo -K >/dev/null 2>&1
    runuser -u "$TARGET_USER" -- sudo -n -v >/dev/null 2>&1 </dev/null
}

# Shared PAM files where pam_u2f is already enabled by something else.
foreign_u2f_files() {
    local s
    for s in $SHARED_STACKS; do
        [[ -f "$PAM_DIR/$s" ]] && grep -qE '^[[:space:]]*-?auth[[:space:]].*pam_u2f\.so' "$PAM_DIR/$s" && echo "$PAM_DIR/$s"
    done
    return 0
}

# ------------------------------------------------------------------------------
# apply_config <mode> <pin> [login]
# Applies a mode and a PIN setting, all or nothing:
#   - the key file (+pin flags);
#   - sudo, then sudo-i and polkit-1 when present;
#   - sudo is tested with a real sudo call (only when the administrator files
#     changed);
#   - with "login": the login and lock screen services as well.
# Any error, a failed test or an interruption (Ctrl+C, closed terminal) puts
# every file back as it was.
# ------------------------------------------------------------------------------
apply_config() {
    local mode=$1 pin=$2 with_login=${3:-} s files=() admin=() login=()
    mapfile -t admin < <(covered_admin_services)
    [[ "$with_login" == "login" ]] && mapfile -t login < <(login_services)

    # Preconditions, checked before anything is changed.
    if [[ "$(key_count "$TARGET_USER")" -eq 0 ]] || ! user_in_key_group "$TARGET_USER"; then
        err "$MSG_GROUP_FAIL"
        log_hint
        return 1
    fi
    if sudo_needs_no_auth; then
        err "$MSG_TEST_NOPASSWD"
        return 1
    fi

    for s in "${admin[@]}" "${login[@]}"; do files+=("$PAM_DIR/$s"); done
    files+=("$AUTHFILE")
    if ! snapshot_begin "${files[@]}" 2>>"$LOG_FILE"; then
        err "$MSG_SNAPSHOT_FAIL"
        log_hint
        return 1
    fi

    if ! authfile_set_pin "$pin" 2>>"$LOG_FILE"; then
        err "$MSG_SAVE_KEY_FAIL"
        log_hint
        rollback_all
        return 1
    fi
    PAM_CHANGED=0
    for s in "${admin[@]}"; do
        if ! pam_set_mode "$PAM_DIR/$s" "$mode" "$pin" 2>>"$LOG_FILE"; then
            err "$MSG_PAM_FAIL $PAM_DIR/$s"
            log_hint
            rollback_all
            return 1
        fi
    done

    if [[ $PAM_CHANGED -eq 1 ]]; then
        CUR_PIN=$pin
        title "$MSG_TEST_TITLE"
        say "$MSG_TEST_INTRO"
        local passed=0 question=$MSG_TEST_QUESTION_MODE1
        [[ "$pin" == "0" ]] && question=$MSG_TEST_QUESTION_MODE1_NOPIN
        if with_pin_attempts sudo_test_cmd; then
            if [[ "$mode" -ne 1 ]] || ask_yn "$question" Y; then passed=1; fi
        fi
        if [[ $passed -ne 1 ]]; then
            err "$MSG_TEST_FAIL"
            rollback_all
            return 1
        fi
        ok "$MSG_TEST_OK"
    fi

    for s in "${login[@]}"; do
        if ! pam_set_mode "$PAM_DIR/$s" "$mode" "$pin" 2>>"$LOG_FILE"; then
            err "$MSG_PAM_FAIL $PAM_DIR/$s"
            log_hint
            rollback_all
            return 1
        fi
    done
    snapshot_commit
    return 0
}

# Human users without a registered key.
users_without_key() {
    local u
    getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ { print $1 }' |
    while read -r u; do
        [[ "$(key_count "$u")" -eq 0 ]] && echo "$u"
    done
}

# Other users with a key, and those of them with a single key.
other_key_users() { group_members | grep -vxF "$TARGET_USER"; }
users_single_key() {
    local u
    for u in $(other_key_users); do
        has_backup_key "$u" || echo "$u"
    done
    return 0
}

# Warnings shown before switching to mode 2 or 3.
print_mode_warnings() {
    local locked uncovered
    echo
    alert "*** $MSG_MODE_WARN_TITLE ***"
    alert "$MSG_MODE_WARN_1"
    alert "$MSG_MODE_WARN_2"
    alert "$MSG_MODE_WARN_3"
    warn "$MSG_MODE_WARN_NOT_COVERED"
    uncovered=$(uncovered_admin_services | xargs)
    [[ -n "$uncovered" ]] && warn "$MSG_MODE_WARN_UNCOVERED $uncovered"
    locked=$(users_without_key | xargs)
    [[ -n "$locked" ]] && warn "$MSG_MODE_WARN_USERS $locked"
    echo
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
    local total=5 missing=() p mode=1 pin added f admin=() login=()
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
        state_set_warn PACKAGES_ADDED "$added"
        ok "$MSG_PACKAGES_OK"
    fi

    step 2 $total "$MSG_STEP_UDEV"
    if [[ "$DM_PAM" == "cosmic-greeter" ]]; then
        if setup_udev 2>>"$LOG_FILE"; then ok "$MSG_UDEV_OK"; else err "$MSG_UDEV_FAIL"; log_hint; return 1; fi
    else
        ok "$MSG_UDEV_NOT_NEEDED"
    fi

    step 3 $total "$MSG_STEP_KEY"
    pin=$(pin_setting)
    if [[ -z "$pin" ]]; then
        if ask_yn "$MSG_PIN_QUESTION" Y; then
            pin=1
        else
            pin=0
            warn "$MSG_PIN_OFF_WARN"
        fi
        state_set_warn PIN "$pin"
    fi
    say "$MSG_STATUS_PIN: $(pin_label "$pin")"
    if [[ "$(key_count "$TARGET_USER")" -gt 0 ]]; then
        ok "$MSG_KEY_ALREADY $(key_count "$TARGET_USER")"
    else
        register_key replace "$pin" || return 1
    fi

    step 4 $total "$MSG_STEP_SUDO"
    for f in $(foreign_u2f_files); do warn "$MSG_FOREIGN_U2F $f"; done
    mapfile -t admin < <(covered_admin_services)
    [[ "$(current_mode)" -gt 0 ]] && mode=$(current_mode)
    if [[ "$(current_mode)" -gt 0 ]] && services_match "$mode" "$pin" "${admin[@]}"; then
        ok "$MSG_SUDO_ALREADY $(mode_label "$mode")."
    else
        apply_config "$mode" "$pin" || return 1
        ok "$MSG_SUDO_ALREADY $(mode_label "$mode")."
    fi

    step 5 $total "$MSG_STEP_LOGIN"
    mapfile -t login < <(login_services)
    if [[ ${#login[@]} -eq 0 ]]; then
        warn "$MSG_LOGIN_NONE"
    elif services_match "$mode" "$pin" "${login[@]}"; then
        ok "$MSG_LOGIN_ALREADY"
    elif login_configured || ask_yn "$MSG_LOGIN_QUESTION ($DM_NAME)" Y; then
        apply_config "$mode" "$pin" login || return 1
        ok "$MSG_LOGIN_OK ${login[*]}"
    else
        warn "$MSG_LOGIN_SKIPPED"
    fi

    echo
    if [[ ${#login[@]} -eq 0 ]] || services_match "$mode" "$pin" "${login[@]}"; then
        ok "$MSG_INSTALL_DONE"
    else
        warn "$MSG_INSTALL_DONE_SUDO_ONLY"
    fi
    [[ "$(key_count "$TARGET_USER")" -lt 2 ]] && warn "$MSG_BACKUP_SUGGEST"
    return 0
}

ui_backup_key() {
    local serial pin
    title "$MSG_BACKUP_TITLE"
    print_incomplete_note
    if [[ "$(key_count "$TARGET_USER")" -eq 0 ]]; then
        err "$MSG_NEED_MAIN_KEY"
        return 1
    fi
    pin=$(pin_setting); [[ -n "$pin" ]] || pin=1
    # Keys registered by older versions have no recorded serial number: read
    # the one of the main key now, so the backup can be told apart.
    if [[ -z "$(user_serials "$TARGET_USER" | tr -d ' ?')" ]] && command -v ykman >/dev/null 2>&1; then
        say "$MSG_BACKUP_INSERT_MAIN"
        wait_for_single_key || return 1
        serial=$(key_serial)
        [[ -n "$serial" ]] && state_set_warn "SERIALS_$TARGET_USER" "$serial"
    fi
    say "$MSG_BACKUP_REMOVE_FIRST"
    wait_for_removal || return 1
    wait_for_single_key || return 1
    serial=$(key_serial)
    if [[ -n "$serial" ]]; then
        if [[ " $(user_serials "$TARGET_USER") " == *" $serial "* ]]; then
            err "$MSG_BACKUP_SAME_KEY"
            return 1
        fi
    else
        warn "$MSG_SERIAL_UNKNOWN"
        ask_yn "$MSG_BACKUP_CONFIRM_DIFFERENT" N || { say "$MSG_CANCELLED"; return 0; }
    fi
    register_key append "$pin" || return 1
    ok "$MSG_BACKUP_DONE $(key_count "$TARGET_USER")"
}

ui_reregister() {
    local pin
    title "$MSG_REREG_TITLE"
    print_incomplete_note
    if [[ "$(current_mode)" -ge 2 ]]; then
        err "$MSG_REREG_MODE_BLOCK"
        return 1
    fi
    ask_yn "$MSG_REREG_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
    pin=$(pin_setting); [[ -n "$pin" ]] || pin=1
    register_key replace "$pin" || return 1
    ok "$MSG_REREG_DONE"
}

ui_change_mode() {
    local current choice pin with_login="" single
    title "$MSG_MODE_TITLE"
    current=$(current_mode)
    if [[ "$current" -eq 0 ]]; then
        err "$MSG_INCOMPLETE_FIRST"
        return 1
    fi
    print_incomplete_note
    pin=$(pin_setting); [[ -n "$pin" ]] || pin=1
    say "$MSG_MODE_CURRENT $(mode_label "$current")"
    say "$MSG_STATUS_PIN: $(pin_label "$pin")"
    config_consistent || warn "$MSG_STATUS_MISMATCH"
    echo
    say "$MSG_MODE_1"
    say "$MSG_MODE_2"
    say "$MSG_MODE_3"
    echo
    say "$MSG_MODE_APPLIES"
    echo
    read -r -p "    $MSG_MODE_CHOOSE " choice </dev/tty || choice=""
    [[ "$choice" =~ ^[123]$ ]] || { say "$MSG_CANCELLED"; return 0; }
    if [[ "$choice" == "$current" ]] && config_consistent; then say "$MSG_MODE_SAME"; return 0; fi

    if [[ "$choice" -ge 2 ]]; then
        print_mode_warnings
        # Without a real backup key the switch is allowed, but only after a
        # red warning and a confirmation typed out in full.
        single=$(users_single_key | xargs)
        if ! has_backup_key "$TARGET_USER" || [[ -n "$single" ]]; then
            alert "*** $MSG_MODE_NO_BACKUP_TITLE ***"
            if ! has_backup_key "$TARGET_USER"; then
                if [[ "$(key_count "$TARGET_USER")" -ge 2 ]]; then alert "$MSG_MODE_SAME_KEY"; else alert "$MSG_MODE_NEED_BACKUP"; fi
            fi
            [[ -n "$single" ]] && alert "$MSG_MODE_USERS_ONE_KEY $single"
            alert "$MSG_MODE_NO_BACKUP_RISK"
            echo
            confirm_phrase || { say "$MSG_CANCELLED"; return 0; }
        else
            ask_yn "$MSG_MODE_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
        fi
    fi
    [[ "$pin" == "0" && "$choice" != "2" ]] && warn "$MSG_PIN_OFF_WARN"

    login_configured && with_login=login
    say "$MSG_MODE_TEST_FIRST"
    apply_config "$choice" "$pin" "$with_login" || return 1
    ok "$MSG_MODE_DONE $(mode_label "$choice")"
}

# Confirmation typed out in full: the word of the language file (for example
# ACCETTO) or ACCEPT, in any language. Case and spaces are ignored.
confirm_phrase() {
    local ans=""
    read -r -p "    $MSG_RISK_TYPE $MSG_RISK_PHRASE
    > " ans </dev/tty || return 1
    local words=()
    read -r -a words <<<"$ans"
    ans="${words[*]}"
    [[ -n "$ans" ]] && [[ "${ans^^}" == "${MSG_RISK_PHRASE^^}" || "${ans^^}" == "ACCEPT" ]]
}

# Insert every key of the user, one at a time, and make sure each has a PIN.
check_keys_have_pin() {
    local n i=1 serial seen=" "
    n=$(key_count "$TARGET_USER")
    say "$MSG_PIN_CHECK_KEYS"
    while [[ $i -le $n ]]; do
        echo
        say "$MSG_PIN_CHECK_KEY_N $i/$n"
        if [[ $i -gt 1 ]]; then wait_for_removal || return 1; fi
        wait_for_single_key || return 1
        serial=$(key_serial)
        if [[ -n "$serial" && "$seen" == *" $serial "* ]]; then
            warn "$MSG_BACKUP_SAME_KEY"
            continue
        fi
        ensure_pin || return 1
        [[ -n "$serial" ]] && seen="$seen$serial "
        i=$((i + 1))
    done
    return 0
}

ui_pin() {
    local current pin new with_login="" others
    title "$MSG_PIN_TITLE"
    current=$(current_mode)
    if [[ "$current" -eq 0 ]]; then
        err "$MSG_INCOMPLETE_FIRST"
        return 1
    fi
    pin=$(pin_setting); [[ -n "$pin" ]] || pin=1
    say "$MSG_PIN_CURRENT $(pin_label "$pin")"
    say "$MSG_MODE_CURRENT $(mode_label "$current")"
    echo
    if [[ "$pin" == "1" ]]; then
        [[ "$current" != "2" ]] && warn "$MSG_PIN_OFF_WARN"
        ask_yn "$MSG_PIN_DISABLE_Q" N || { say "$MSG_CANCELLED"; return 0; }
        new=0
    else
        ask_yn "$MSG_PIN_ENABLE_Q" Y || { say "$MSG_CANCELLED"; return 0; }
        new=1
        others=$(other_key_users | xargs)
        [[ -n "$others" ]] && warn "$MSG_PIN_OTHER_USERS $others"
        check_keys_have_pin || return 1
    fi
    login_configured && with_login=login
    say "$MSG_MODE_TEST_FIRST"
    apply_config "$current" "$new" "$with_login" || return 1
    state_set_warn PIN "$new"
    if [[ "$new" == "1" ]]; then ok "$MSG_PIN_DONE_ON"; else ok "$MSG_PIN_DONE_OFF"; fi
}

ui_restore() {
    local s removed="" failed=0 added keys_removed=0 rc
    title "$MSG_RESTORE_TITLE"
    ask_yn "$MSG_RESTORE_CONFIRM" N || { say "$MSG_CANCELLED"; return 0; }
    for s in $ALLOWED_SERVICES; do
        [[ "$(pam_file_mode "$PAM_DIR/$s")" -gt 0 ]] || continue
        if pam_remove "$PAM_DIR/$s" 2>>"$LOG_FILE"; then removed="$removed $s"; else err "$MSG_PAM_FAIL $PAM_DIR/$s"; failed=1; fi
    done
    [[ -n "$removed" ]] && ok "$MSG_RESTORE_PAM_OK$removed"
    remove_udev 2>>"$LOG_FILE" || { err "$MSG_UDEV_FAIL"; failed=1; }

    if [[ "$(key_count "$TARGET_USER")" -gt 0 ]] && ask_yn "$MSG_REMOVE_KEYS_QUESTION" N; then
        if remove_keys "$TARGET_USER" 2>>"$LOG_FILE"; then
            ok "$MSG_KEYS_REMOVED"
            keys_removed=1
        else
            err "$MSG_SAVE_KEY_FAIL"
            failed=1
        fi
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
            pkg_remove $added; rc=$?
            if [[ $rc -eq 0 ]]; then
                ok "$MSG_PACKAGES_REMOVED"
                added=""
            elif [[ $rc -eq 2 ]]; then
                warn "$MSG_PACKAGES_REMOVE_DEPS $REMOVE_EXTRA"
            else
                err "$MSG_PACKAGES_REMOVE_FAIL"
                log_hint
            fi
        fi
    fi

    # The state keeps only what is still useful: the packages still to remove
    # and the serial numbers of keys that are still registered.
    state_del PIN 2>>"$LOG_FILE"
    state_del MODE 2>>"$LOG_FILE"
    [[ $keys_removed -eq 1 ]] && state_del "SERIALS_$TARGET_USER" 2>>"$LOG_FILE"
    if [[ -n "$added" ]]; then state_set_warn PACKAGES_ADDED "$added"; else state_del PACKAGES_ADDED 2>>"$LOG_FILE"; fi
    ok "$MSG_RESTORE_DONE"
}

# --- Emergency restore from a live system ---
EM_MNT="" EM_LUKS="" EM_VGS=""

# Unmount and close everything opened by the emergency restore.
# Returns 1 if the partition could not be unmounted.
emergency_cleanup() {
    local vg rc=0
    [[ -n "$EM_MNT$EM_LUKS$EM_VGS" ]] || return 0
    sync
    if [[ -n "$EM_MNT" ]] && mountpoint -q "$EM_MNT"; then
        if log_run umount -R "$EM_MNT"; then ok "$MSG_EMERG_UNMOUNTED"; else rc=1; fi
    fi
    if [[ $rc -eq 0 ]]; then
        [[ -n "$EM_MNT" ]] && rmdir "$EM_MNT" 2>/dev/null
        for vg in $EM_VGS; do log_run vgchange -an "$vg" || rc=1; done
        if [[ -n "$EM_LUKS" ]]; then log_run cryptsetup close "$EM_LUKS" || rc=1; fi
    fi
    [[ $rc -eq 0 ]] || warn "$MSG_EMERG_UMOUNT_FAIL"
    EM_MNT="" EM_LUKS="" EM_VGS=""
    return $rc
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
    d=$(find "$mnt" -mindepth 3 -maxdepth 4 -type d -path '*/etc/pam.d' 2>/dev/null | sort | head -n 1)
    [[ -n "$d" ]] && { echo "${d%/etc/pam.d}"; return 0; }
    return 1
}

# Name of the system in <root> (PRETTY_NAME of its os-release, read as text).
system_name() {
    local f
    for f in "$1/etc/os-release" "$1/usr/lib/os-release"; do
        [[ -r "$f" && ! -L "$f" ]] || continue
        awk -F= '$1 == "PRETTY_NAME" { v = substr($0, index($0, "=") + 1); gsub(/^"|"$/, "", v); gsub(/[[:cntrl:]]/, "", v); print v; exit }' "$f"
        return
    done
}

# A PAM file of a service managed by this tool that is empty or has no
# authentication line at all (for example cut short by a failed write).
pam_file_damaged() {
    [[ -f "$1" && ! -L "$1" ]] || return 1
    ! grep -qE '^[[:space:]]*(-?auth[[:space:]]|@include[[:space:]])' "$1"
}

# Repair a damaged PAM file of the blocked system from its most recent backup
# (or the original copy), without the YubiKey block.
emergency_repair() {
    local f=$1 backups=$2 name src tmp
    name=$(basename "$f")
    src=$(find "$backups" -maxdepth 1 -type f -name "$name.2*" 2>/dev/null | sort | tail -n 1)
    [[ -n "$src" ]] || { [[ -f "$backups/$name.orig" ]] && src="$backups/$name.orig"; }
    [[ -n "$src" ]] || { fail "no backup for $name"; return 1; }
    tmp=$(rtmp) || return 1
    strip_checked "$src" > "$tmp" || return 1
    pam_file_damaged "$tmp" && { fail "the backup of $name is damaged too"; return 1; }
    write_file "$tmp" "$f" || return 1
    log_line "emergency: $f repaired from $src"
}

# Put back the original copy (.orig) of a PAM file, without any YubiKey block.
emergency_put_orig() {
    local f=$1 orig=$2 tmp
    tmp=$(rtmp) || return 1
    strip_checked "$orig" > "$tmp" || return 1
    write_file "$tmp" "$f" || return 1
    [[ "$(pam_file_mode "$f")" == "0" ]] || { fail "verification failed: $f"; return 1; }
    log_line "emergency: $f <- $orig"
}

ui_emergency() {
    local cands=() chosen dev fstype root files=() damaged=() failed=() f s backups orig choice lvs=() vg p name
    title "$MSG_EMERG_TITLE"
    if ! is_live; then
        err "$MSG_EMERG_NOT_LIVE"
        return 1
    fi
    warn "$MSG_EMERG_HIBERNATE"

    mapfile -t cands < <(emergency_candidates)
    if [[ ${#cands[@]} -eq 0 ]]; then err "$MSG_EMERG_NONE"; return 1; fi
    say "$MSG_EMERG_LIST"
    chosen=$(choose_from "$MSG_EMERG_CHOOSE" "${cands[@]}") || { say "$MSG_CANCELLED"; return 0; }
    IFS='|' read -r dev fstype _ _ <<<"$chosen"

    if [[ "$fstype" == "crypto_LUKS" ]]; then
        say "$MSG_EMERG_LUKS"
        EM_LUKS="yllt_root_$$"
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

    EM_MNT=$(mktemp -d /tmp/yubikey-llt-root.XXXXXX) || { EM_MNT=""; err "$MSG_EMERG_MOUNT_FAIL"; return 1; }
    if [[ "$fstype" == "btrfs" ]]; then
        log_run mount -o subvolid=5 "$dev" "$EM_MNT" || { err "$MSG_EMERG_MOUNT_FAIL"; log_hint; return 1; }
    else
        log_run mount "$dev" "$EM_MNT" || { err "$MSG_EMERG_MOUNT_FAIL"; log_hint; return 1; }
    fi
    if ! root=$(find_system_root "$EM_MNT"); then
        err "$MSG_EMERG_NOT_ROOT"
        return 1
    fi
    name=$(system_name "$root")
    say "$MSG_EMERG_ROOT_FOUND ${root#"$EM_MNT"}/ ${name:+($name)}"
    ask_yn "$MSG_EMERG_ROOT_CONFIRM" Y || { say "$MSG_CANCELLED"; return 0; }

    for f in "$root"/etc/pam.d/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ "$(pam_file_mode "$f")" -gt 0 ]] && files+=("$f")
    done
    for s in $ALLOWED_SERVICES; do
        f="$root/etc/pam.d/$s"
        pam_file_damaged "$f" && damaged+=("$f")
    done
    if [[ ${#files[@]} -eq 0 && ${#damaged[@]} -eq 0 ]]; then
        ok "$MSG_EMERG_NOTHING"
        return 0
    fi
    if [[ ${#files[@]} -gt 0 ]]; then
        say "$MSG_EMERG_FOUND"
        for f in "${files[@]}"; do say "  - /etc/pam.d/$(basename "$f"): $(mode_label "$(pam_file_mode "$f")")"; done
    fi
    if [[ ${#damaged[@]} -gt 0 ]]; then
        warn "$MSG_EMERG_DAMAGED"
        for f in "${damaged[@]}"; do say "  - /etc/pam.d/$(basename "$f")"; done
    fi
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
                else err "$MSG_PAM_FAIL /etc/pam.d/$(basename "$f")"; failed+=("$f"); fi
            done
            for f in "${damaged[@]}"; do
                if emergency_repair "$f" "$backups" 2>>"$LOG_FILE"; then ok "/etc/pam.d/$(basename "$f")"
                else err "$MSG_EMERG_NO_BACKUP_FILE /etc/pam.d/$(basename "$f")"; failed+=("$f"); fi
            done
            ;;
        2)
            for f in "${files[@]}" "${damaged[@]}"; do
                orig="$backups/$(basename "$f").orig"
                if [[ ! -f "$orig" ]]; then
                    err "$MSG_EMERG_NO_BACKUPS (/etc/pam.d/$(basename "$f"))"
                    failed+=("$f")
                elif emergency_put_orig "$f" "$orig" 2>>"$LOG_FILE"; then
                    ok "/etc/pam.d/$(basename "$f") ($MSG_EMERG_ORIG_DATE $(date -r "$orig" '+%F'))"
                else
                    err "$MSG_PAM_FAIL /etc/pam.d/$(basename "$f")"
                    failed+=("$f")
                fi
            done
            ;;
        *)
            say "$MSG_CANCELLED"
            return 0
            ;;
    esac

    if [[ ${#failed[@]} -gt 0 ]]; then
        echo
        alert "$MSG_EMERG_FAILED"
        for f in "${failed[@]}"; do alert "  - /etc/pam.d/$(basename "$f")"; done
        say "$MSG_EMERG_MANUAL"
        say "  sed -i '/^# yubikey-llt: begin\$/,/^# yubikey-llt: end\$/d' $root/etc/pam.d/<file>"
        say "  cp -a $backups/<file>.orig $root/etc/pam.d/<file>"
        log_hint
        # The partition stays mounted, so the commands above can be used.
        say "$MSG_EMERG_UMOUNT_AFTER"
        say "  sudo umount -R $EM_MNT"
        EM_MNT="" EM_LUKS="" EM_VGS=""
        return 1
    fi
    echo
    emergency_cleanup || return 1
    ok "$MSG_EMERG_DONE"
}

# Entry point of the root part: --root-ui <action> <user> <language>
root_ui_main() {
    local action=${1:-}
    TARGET_USER=${2:-}
    load_lang "${3:-en}"
    init_colors
    if [[ $EUID -ne 0 ]]; then err "$MSG_ROOT_ONLY"; return 1; fi
    WORK_DIR=$(mktemp -d /tmp/yubikey-llt-work.XXXXXX) || return 1
    trap root_on_exit EXIT
    trap 'exit 130' INT TERM HUP
    init_log || warn "$MSG_LOG_UNSAFE"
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
    if ! sync_key_group 2>>"$LOG_FILE"; then
        err "$MSG_GROUP_FAIL"
        log_hint
        # Uninstalling must stay possible even then.
        [[ "$action" == "restore" ]] || return 1
    fi
    case "$action" in
        install)    ui_install ;;
        backup)     ui_backup_key ;;
        reregister) ui_reregister ;;
        mode)       ui_change_mode ;;
        pin)        ui_pin ;;
        restore)    ui_restore ;;
        *)          err "unknown action: $action"; return 1 ;;
    esac
}

# ==============================================================================
# USER PART
# ==============================================================================

# Run an action as root. sudo starts a small fixed command that copies the
# script and the language files into a new root-only folder, checks that the
# copy has the hash verified at startup, and runs the copy. A change made to
# the (user-writable) script after the integrity check is therefore refused.
run_root() {
    if ! sudo -v; then
        err "$MSG_SUDO_FAILED"
        return 1
    fi
    # shellcheck disable=SC2016  # the snippet is expanded by the root shell
    sudo -- /bin/bash -c '
        d=$(mktemp -d /tmp/yubikey-llt-run.XXXXXX) || exit 1
        trap "rm -rf -- \"\$d\"" EXIT
        mkdir "$d/lang" || exit 1
        cp -- "$1" "$d/script.sh" || exit 1
        for f in "$(dirname -- "$1")"/lang/lang_*.sh; do
            [ -f "$f" ] && cp -- "$f" "$d/lang/"
        done
        h=$(sha256sum "$d/script.sh" | cut -d" " -f1)
        if [ "$h" != "$2" ]; then echo "    $6" >&2; exit 1; fi
        /bin/bash "$d/script.sh" --root-ui "$3" "$4" "$5"
    ' yubikey-llt "$SCRIPT_PATH" "$LOCAL_HASH" "$1" "$CURRENT_USER" "$LANG_CODE" "$MSG_ROOT_HASH_MISMATCH"
}

has_display() { [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v zenity >/dev/null 2>&1; }

show_menu() {
    local opts=("$OPT_INSTALL" "$OPT_BACKUP_KEY" "$OPT_REINSTALL" "$OPT_MODE" "$OPT_PIN" "$OPT_STATUS" "$OPT_RESTORE" "$OPT_EMERGENCY" "$OPT_EXIT")
    local i choice
    if has_display; then
        zenity --list --title="$MSG_TITLE" --text="$MSG_MENU_TEXT" \
            --column="$MSG_MENU_COLUMN" --hide-header --width=520 --height=450 \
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
            "$OPT_PIN")        action=pin ;;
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
