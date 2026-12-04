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
    L -- "Yes" --> LV["Offer the emergency restore<br/>see diagram 5"]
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
    M --> M9["Enable / disable the PIN"]
    M --> M5["Show status"]
    M --> M6["Uninstall"]
    M --> M7["Emergency restore (from a live system)"]
    M --> M8(["Exit"])

    M1 -.-> D2["see diagram 2"]
    M4 -.-> D3["see diagram 3"]
    M9 -.-> D4["see diagram 4"]
    M6 -.-> D6["see diagram 6"]
    M7 -.-> D5["see diagram 5"]
```

The status starts with the overall state: **Complete** (green), **Incomplete** (yellow) or **Not installed**, followed by packages, registered keys (in red with "no backup key" when there is no second, different YubiKey), `sudo` and login screen, and the PIN setting: **required** (green) or **not required** (yellow). Packages left installed after an uninstall do not count as a started installation. The mode is always shown with its description, for example "mode 1 (YubiKey or password)".

Every action runs in the terminal, where you type your password and the YubiKey PIN. As root, the tool runs a root-owned copy of the script whose hash matches the one checked at startup. When the action ends, Enter brings you back to the menu.

## 2. Install / complete the installation

```mermaid
flowchart TD
    A(["Install / complete the installation"]) --> B["Install the missing packages<br/>pam-u2f, pamu2fcfg, fido2-tools<br/>names vary by distribution"]
    B --> U["Pop!_OS COSMIC only:<br/>add a udev rule for the key"]
    U --> PQ{"First installation:<br/>require the PIN? [Y/n]"}
    PQ -- "Y (default)" --> K
    PQ -- "n" --> PW["Warning: the key alone<br/>will be enough"]
    PW --> K
    K{"Key already<br/>registered?"}
    K -- "Yes" --> I
    K -- "No" --> C["Insert the YubiKey<br/>waits until it is plugged in"]
    C --> D{"PIN required and<br/>FIDO2 PIN not set?"}
    D -- "Yes" --> E["Ask to set a new PIN"]
    D -- "No" --> F
    E --> F["Show the remaining PIN attempts"]
    F --> G["Enter the PIN (if required)<br/>and touch the key"]
    G --> H["Register the key in<br/>/etc/Yubico/u2f_keys<br/>and record its serial number"]
    H --> I["Save a copy of the files, then enable<br/>the YubiKey in mode 1 (YubiKey or password)<br/>for sudo, sudo -i and polkit"]
    I --> J{"sudo test<br/>passed?"}
    J -- "No, error<br/>or Ctrl+C" --> R["Rollback: every file<br/>put back as it was"]
    R --> X(["Stop with error<br/>login screen untouched"])
    J -- "Yes" --> Q{"Enable it for the<br/>login screen too? [Y/n]"}
    Q -- "Y (default)" --> LS["Enable the YubiKey for<br/>login and lock screen<br/>(rollback of all files on error)"]
    Q -- "n" --> Y2(["sudo configured,<br/>login screen not yet"])
    LS --> Y(["Installation complete:<br/>add a backup key"])
```

Steps already done are skipped, so the same action also completes an interrupted installation.

## 3. Change access mode (sudo, polkit and login together)

```mermaid
flowchart TD
    A(["Change access mode"]) --> P{"sudo<br/>configured?"}
    P -- "No" --> P2(["Complete the<br/>installation first"])
    P -- "Yes" --> B{"Choose the mode"}
    B -- "1" --> C["Mode 1<br/>(YubiKey or password)<br/>default"]
    B -- "2" --> D["Mode 2<br/>(YubiKey and password)"]
    B -- "3" --> E["Mode 3<br/>(YubiKey only)"]
    C --> T
    D --> W
    E --> W
    W["Risk warning, what still accepts<br/>the password alone, and the users<br/>without a key (password only)"]
    W --> R{"Backup key on a different<br/>YubiKey, for you and for<br/>every other user with a key?"}
    R -- "Yes" --> CF{"Switch to this<br/>mode? [y/N]"}
    R -- "No" --> RW["Red warning: if the key breaks or<br/>is lost, only the emergency restore<br/>from a live USB gets you back in"]
    RW --> RP{"Type ACCEPT<br/>(or the word of<br/>your language)"}
    RP -- "Anything else" --> N
    RP -- "Typed" --> T
    CF -- "N (default)" --> N(["No change"])
    CF -- "y" --> T["Save a copy of the files, apply the mode<br/>to sudo, sudo -i and polkit"]
    T --> U{"sudo test<br/>passed?"}
    U -- "No, error<br/>or Ctrl+C" --> V(["Rollback: every file<br/>put back as it was"])
    U -- "Yes" --> LG["Apply the same mode<br/>to the login and lock screen"]
    LG --> LGOK{"All files<br/>written?"}
    LGOK -- "No" --> V
    LGOK -- "Yes" --> OK(["Mode active"])
```

In mode 2 (YubiKey and password) and mode 3 (YubiKey only) the YubiKey is required only for users who have a registered key. Users without a key keep logging in with their password.

## 4. Enable / disable the PIN

```mermaid
flowchart TD
    A(["Enable / disable the PIN"]) --> S{"PIN currently<br/>required?"}
    S -- "Yes" --> W["Warning: without the PIN<br/>the key alone is enough"]
    W --> Q1{"Disable the<br/>PIN? [y/N]"}
    Q1 -- "N (default)" --> N(["No change"])
    Q1 -- "y" --> T
    S -- "No" --> Q2{"Enable the<br/>PIN? [Y/n]"}
    Q2 -- "n" --> N
    Q2 -- "Y (default)" --> K["Insert each of your keys:<br/>set a PIN where missing"]
    K --> T["Save a copy of the files, then change<br/>+pin in the key file and pinverification<br/>in sudo, sudo -i, polkit"]
    T --> U{"sudo test<br/>passed?"}
    U -- "No, error<br/>or Ctrl+C" --> V(["Rollback: every file<br/>put back as it was"])
    U -- "Yes" --> LG["Same setting for the<br/>login and lock screen"]
    LG --> OK(["PIN setting active"])
```

## 5. Emergency restore (from a live system)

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
    E --> CS{"System found, e.g.<br/>Ubuntu 24.04: is it<br/>the blocked one? [Y/n]"}
    CS -- "n" --> I
    CS -- "Y" --> FL["List the files with YubiKey lines<br/>and the damaged PAM files"]
    FL --> F{"What to do?"}
    F -- "1" --> G["Remove the YubiKey lines<br/>(recommended); rebuild damaged<br/>files from the latest backup"]
    F -- "2" --> H["Put back the original copies<br/>from /var/backups/yubikey-llt"]
    F -- "3" --> I
    G --> RES{"Every file<br/>fixed?"}
    H --> RES
    RES -- "No" --> KO(["List of the files NOT fixed<br/>and commands to fix them by hand<br/>partition left mounted"])
    RES -- "Yes" --> I["Unmount and close"]
    I --> J(["Restart without the live USB<br/>and log in with the password"])
```

## 6. Uninstall

```mermaid
flowchart TD
    A(["Uninstall"]) --> B{"Remove the YubiKey<br/>configuration? [y/N]"}
    B -- "N (default)" --> N(["No change"])
    B -- "y" --> C["Remove the YubiKey lines<br/>from every PAM file<br/>and the udev rule"]
    C --> CF{"Everything<br/>removed?"}
    CF -- "No" --> CFX(["Uninstall did not complete:<br/>see the log"])
    CF -- "Yes" --> K{"Also delete the<br/>registered keys? [y/N]"}
    K --> P{"Remove the packages<br/>that were added? [y/N]"}
    P -- "N (default)" --> D(["Packages left installed"])
    P -- "y" --> E["Remove the packages<br/>added by the installation,<br/>only if nothing else<br/>would be removed with them"]
    E --> F(["The password works<br/>as before"])
```

Backups stay in `/var/backups/yubikey-llt` after uninstalling.
