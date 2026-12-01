# YubiKey-LLT: how it works

These diagrams show what the tool does, step by step. GitHub renders them directly.

## 1. Startup and main menu

```mermaid
flowchart TD
    A(["Start: ./Yubiko_login_install.sh<br/>from a terminal, without sudo"]) --> B["Compute the SHA-256 hash<br/>of the local script"]
    B --> C["Download yubikey_signature.txt<br/>from GitHub"]
    C --> D{"Do the hashes<br/>match?"}
    D -- "Yes" --> E["Both hashes in green<br/>Enter to continue"]
    D -- "No, or GitHub<br/>unreachable" --> F["Hash in red<br/>Continue anyway? [y/N]"]
    F -- "N (default)" --> Z(["Exit"])
    F -- "y" --> L
    E --> L{"Running from a<br/>live system?"}
    L -- "Yes" --> LV["Offer the emergency restore<br/>see diagram 4"]
    L -- "No" --> S["Detect the distribution<br/>and login screen<br/>Show the current status"]
    S --> G{"Installation:<br/>Complete, Not installed<br/>or Incomplete?"}
    G -- "Complete or<br/>Not installed" --> W
    G -- "Incomplete" --> GW{"Graphical session<br/>with zenity?"}
    GW -- "Yes" --> HW["Complete the installation now?<br/>asked in a window"]
    GW -- "No" --> HT["Complete the installation now?<br/>asked in the terminal [Y/n]"]
    HW -- "Yes" --> D2b["Install / complete<br/>see diagram 2"]
    HT -- "Y" --> D2b
    HW -- "No" --> W
    HT -- "n" --> W
    D2b --> W
    W{"Graphical session<br/>with zenity?"}
    W -- "Yes" --> MW["Menu in a window"]
    W -- "No" --> MT["Numbered menu<br/>in the terminal"]
    MW --> M[["Main menu"]]
    MT --> M

    M --> M1["Install / complete the installation"]
    M --> M2["Add a backup key"]
    M --> M3["Register the main key again"]
    M --> M4["Change access mode"]
    M --> M5["Show status"]
    M --> M6["Uninstall"]
    M --> M7["Emergency restore (from a live system)"]
    M --> M8(["Exit"])

    M1 -.-> D2["see diagram 2"]
    M4 -.-> D3["see diagram 3"]
    M6 -.-> D5["see diagram 5"]
    M7 -.-> D4["see diagram 4"]
```

The status starts with the overall state: **Complete** (green), **Incomplete** (yellow) or **Not installed**, followed by packages, registered keys, `sudo` and login screen. Packages left installed after an uninstall do not count as a started installation. The mode is always shown with its description, for example "mode 1 (YubiKey or password)".

Every action runs in the terminal, where you type your password and the YubiKey PIN. When it ends, Enter brings you back to the menu.

## 2. Install / complete the installation

```mermaid
flowchart TD
    A(["Install / complete the installation"]) --> B["Install the missing packages<br/>pam-u2f, pamu2fcfg, fido2-tools<br/>names vary by distribution"]
    B --> U["Pop!_OS COSMIC only:<br/>add a udev rule for the key"]
    U --> K{"Key already<br/>registered?"}
    K -- "Yes" --> I
    K -- "No" --> C["Insert the YubiKey<br/>waits until it is plugged in"]
    C --> D{"FIDO2 PIN<br/>set?"}
    D -- "No" --> E["Ask to set a new PIN"]
    D -- "Yes" --> F
    E --> F["Show the remaining PIN attempts"]
    F --> G["Enter the PIN<br/>and touch the key"]
    G --> H["Register the key in<br/>/etc/Yubico/u2f_keys"]
    H --> I["Enable the YubiKey for sudo<br/>in mode 1 (YubiKey or password),<br/>after a backup<br/>of the PAM file"]
    I --> J{"sudo test<br/>passed?"}
    J -- "No" --> R["Rollback: remove the<br/>sudo change"]
    R --> X(["Stop with error<br/>login screen untouched"])
    J -- "Yes" --> Q{"Enable it for the<br/>login screen too? [Y/n]"}
    Q -- "Y (default)" --> LS["Enable the YubiKey for<br/>login and lock screen"]
    Q -- "n" --> Y
    LS --> Y(["Done: add a<br/>backup key"])
```

Steps already done are skipped, so the same action also completes an interrupted installation.

## 3. Change access mode (sudo and login together)

```mermaid
flowchart TD
    A(["Change access mode"]) --> P{"Installation<br/>complete?"}
    P -- "No" --> P2(["Complete the<br/>installation first"])
    P -- "Yes" --> B{"Choose the mode"}
    B -- "1" --> C["Mode 1<br/>(YubiKey or password)<br/>default"]
    B -- "2" --> D["Mode 2<br/>(YubiKey and password)"]
    B -- "3" --> E["Mode 3<br/>(YubiKey only)"]
    C --> T
    D --> R
    E --> R
    R{"Backup key<br/>registered?<br/>at least 2 keys"}
    R -- "No" --> R2(["Blocked: add a<br/>backup key first"])
    R -- "Yes" --> W["Risk warning<br/>and list of users without a key:<br/>they keep using the password"]
    W --> CF{"Switch to this<br/>mode? [y/N]"}
    CF -- "N (default)" --> N(["No change"])
    CF -- "y" --> T["Apply the mode to sudo"]
    T --> U{"sudo test<br/>passed?"}
    U -- "No" --> V(["Rollback to the<br/>previous mode"])
    U -- "Yes" --> LG["Apply the same mode<br/>to the login screen"]
    LG --> OK(["Mode active"])
```

In mode 2 (YubiKey and password) and mode 3 (YubiKey only) the YubiKey is required only for users who have a registered key. Users without a key keep logging in with their password.

## 4. Emergency restore (from a live system)

```mermaid
flowchart TD
    A(["Boot from a live USB<br/>and run the script"]) --> B["Choose the partition<br/>of the installed system"]
    B --> C{"LUKS<br/>partition?"}
    C -- "Yes" --> D["Unlock with the<br/>disk passphrase"]
    C -- "No" --> L
    D --> L{"LVM?"}
    L -- "Yes" --> LV["Choose the<br/>system volume"]
    L -- "No" --> E
    LV --> E["Mount the system<br/>btrfs supported"]
    E --> FL["List the files with<br/>YubiKey lines"]
    FL --> F{"What to do?"}
    F -- "1" --> G["Remove the YubiKey lines<br/>(recommended)"]
    F -- "2" --> H["Put back the original copies<br/>from /var/backups/yubikey-llt"]
    F -- "3" --> I
    G --> I["Unmount and close"]
    H --> I
    I --> J(["Restart without the live USB<br/>and log in with the password"])
```

## 5. Uninstall

```mermaid
flowchart TD
    A(["Uninstall"]) --> B{"Remove the YubiKey<br/>configuration? [y/N]"}
    B -- "N (default)" --> N(["No change"])
    B -- "y" --> C["Remove the YubiKey lines<br/>from every PAM file<br/>and the udev rule"]
    C --> K{"Also delete the<br/>registered keys? [y/N]"}
    K --> P{"Remove the packages<br/>that were added? [y/N]"}
    P -- "N (default)" --> D(["Packages left installed"])
    P -- "y" --> E["Remove the packages<br/>added by the installation"]
    E --> F(["The password works<br/>as before"])
```

Backups stay in `/var/backups/yubikey-llt` after uninstalling.
