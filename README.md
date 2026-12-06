# Linux System Setup & Utilities Installer

[![CI](https://github.com/acebmxer/linux_util/actions/workflows/ci.yml/badge.svg)](https://github.com/acebmxer/linux_util/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Version](https://img.shields.io/github/v/tag/acebmxer/linux_util?label=version&sort=semver&color=brightgreen)](CHANGELOG.md)
[![Last commit](https://img.shields.io/github/last-commit/acebmxer/linux_util)](https://github.com/acebmxer/linux_util/commits)
[![Issues](https://img.shields.io/github/issues/acebmxer/linux_util)](https://github.com/acebmxer/linux_util/issues)
[![Stars](https://img.shields.io/github/stars/acebmxer/linux_util)](https://github.com/acebmxer/linux_util/stargazers)
[![Forks](https://img.shields.io/github/forks/acebmxer/linux_util)](https://github.com/acebmxer/linux_util/forks)
[![Unique cloners](https://img.shields.io/badge/unique%20cloners-100-brightgreen)](https://github.com/acebmxer/linux_util/graphs/traffic)
[![Shell: Bash](https://img.shields.io/badge/shell-bash-4EAA25?logo=gnubash&logoColor=white)](linux_util.sh)
[![Platform: Linux](https://img.shields.io/badge/platform-linux-333333?logo=linux&logoColor=white)](#supported-distributions)
[![Tests](https://img.shields.io/badge/tests-739%20unit-informational)](https://github.com/acebmxer/linux_util/actions/workflows/ci.yml)
[![Distros tested](https://img.shields.io/badge/distros%20tested-7-informational)](#supported-distributions)
[![ShellCheck](https://img.shields.io/badge/shellcheck-clean-brightgreen)](https://github.com/acebmxer/linux_util/actions/workflows/ci.yml)

An interactive multi-select TUI for installing, uninstalling, and updating system
tasks and utilities across all major Linux distributions. Over 100 utilities
organized by category, automatic pre-operation snapshots, and full CLI automation
for unattended use.

> **Prefer a desktop app?** [Linux_Util Desktop](https://github.com/acebmxer/linux_util_desktop)
> runs linux_util in a window: pick utilities from a list, click install,
> uninstall or update, and watch the output, without opening a terminal. Get
> the AppImage, `.deb` or `.rpm` from its
> [latest release](https://github.com/acebmxer/linux_util_desktop/releases/latest).

```bash
git clone https://github.com/acebmxer/linux_util.git
cd linux_util
chmod +x linux_util.sh
./linux_util.sh
```

Run with no options and you get the menu. Every action is also a flag, for
scripting and automation.

## Read next

| Topic | Page |
| --- | --- |
| Everything it can install, by category | [docs/utilities.md](docs/utilities.md) |
| The menu — controls, selection logic, profiles | [docs/menu.md](docs/menu.md) |
| Config file, logging, shell completions | [docs/configuration.md](docs/configuration.md) |
| Something went wrong | [docs/troubleshooting.md](docs/troubleshooting.md) |
| Adding a utility, code style, tests | [CONTRIBUTING.md](CONTRIBUTING.md) |

## Requirements

- Bash 4.0+
- `sudo` access (do **not** run as root)
- An interactive terminal (for the TUI menu)
- Internet connection for downloads
- Arch-based distros: `yay` or `paru` recommended for AUR packages

---

## The menu

```
┌─────────────────────────────────┬────────────────────────────────────────────────────────────────┐
│ linux_util (main: a1b2c3)       │ SEARCH  Type to search (/)                                     │
│ By: PozzaTech                   │                                                                │
├─────────────────────────────────┼────────────────────────────────────────────────────────────────┤
│ CATEGORIES                      │  Internet ─────────────────────────────────────────────────────┤
├─────────────────────────────────┤ > [D]  Web Browsers                                            │
│   System Tasks                  │   [D]  Web Browser Tweaks                                      │
│   Backup                        │   [D]  Web Browser Extensions                                  │
│   Bootloaders                   │   [D]  Messaging                                               │
│   Desktop Environments          │   [D]  Email Clients                                           │
│   Development                   │   [D]  File Transfer                                           │
│   Disk Utilities                │   [D]  VPN                                                     │
│   Drivers                       │   [ ] Angry IP Scanner                                         │
│   File Managers                 │   [ ] QBittorrent                                              │
│   Firewalls                     │   [ ] Syncthing                                       (v2.1.3) │
│   Gaming                        │                                                                │
│ > Internet                      │                                                                │
│   Login Screens                 │                                                                │
│   Package Managers              │                                                                │
│   Productivity                  │                                                                │
│   Remote Admin Tools            │                                                                │
│   System Tools                  │                                                                │
│   Window Managers               │                                                                │
├─────────────────────────────────┤                                                                │
│ PROFILES                        │                                                                │
├─────────────────────────────────┤                                                                │
│ > Default VM Server Profile     │                                                                │
│   Default Physical PC           │                                                                │
│   Developer Workstation         │                                                                │
│   Home Desktop                  │                                                                │
├─────────────────────────────────┤                                                                │
│ SYSTEM DETAILS                  │────────────────────────────────────────────────────────────────┤
├─────────────────────────────────┤  Browse 10 item(s) in the Web Browsers subcategory.            │
│    Host: linux-pc               │                                                                │
│      OS: Arch Linux             │                                                                │
│  Kernel: 6.12.8-1               │                                                                │
│     CPU: Intel Core i9-14900K   │                                                                │
│     GPU: NVIDIA GeForce RTX 4070│                                                                │
│     Mem: 8.2G / 32G             │                                                                │
│    Disk: 245G / 500G (49%)      │                                                                │
│  Uptime: 3d 12h                 │                                                                │
├─────────────────────────────────┴────────────────────────────────────────────────────────────────┤
│ Actions: Install: 0 | Uninstall: 0 | Update: 0                                                   │
│ [↑↓] Navigate  [Space] Select  [U] Update  [/] Search  [Enter] Confirm  [Tab] Focus  [Q] Quit    │
└──────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Arrow keys move, **Space** ticks an item, **U** queues an installed item for
update, **Enter** runs everything ticked, **/** searches every category, **Q**
quits. A ticked item that is already installed is *uninstalled* — the checkbox
means "change this", not "install this".

Subcategories (marked `[D]`) group related items — press Enter to drill in.
**Profiles** in the left sidebar queue a curated set in one step; highlighting
one lists what it selects, grouped by category. Full key list,
selection rules and the profile table: [docs/menu.md](docs/menu.md).

---

## What it installs

| Category | Covers |
| --- | --- |
| **System Tasks** | Updates and repo repair, broken-package fixes, drive/NFS/SMB mounts, UFW, time zone and locale, Num Lock, parallel package downloads, assorted distro fixes |
| **Bootloaders** | GRUB, Limine, systemd-boot, switching between them, and five GRUB theme packs |
| **Drivers** | NVIDIA, AMD and Intel GPU (with video acceleration), Intel and AMD microcode, LACT, OpenLogi, Thermalright TRCC, XEN guest tools |
| **Desktop Environments** | KDE Plasma, GNOME, Xfce, Cinnamon, MATE, LXQt, Budgie, COSMIC, Deepin, Pantheon |
| **Backup** | Folders for File Backup (Déjà Dup, Kup, Vorta, Duplicati, Back In Time, Pika Backup, luckyBackup, Grsync), Command Line (restic, rclone, Kopia, rsnapshot), Timeshift and Snapper (create/restore/delete), plus Clonezilla |
| **Disk Utilities** | GParted, Ventoy, KDiskMark, and a Btrfs toolset (Assistant, btrfsmaintenance, btrbk, duperemove) |
| **Development** | Folders for IDEs & Editors (VS Code, VSCodium, Cursor, JetBrains Toolbox, Neovim, Vim, Emacs, Helix, Sublime Text, Zed), AI Tools (Claude Code, Claude Desktop, Codex, Docker Sandboxes, Hermes Agent, LM Studio, Ollama), Languages & Runtimes (Python, Java JDK, PHP, Ruby, Go, Node/NVM, Rust, pyenv), Git (GitHub CLI, lazygit), Containers & Kubernetes (Docker, Podman, Podman Desktop, kubectl, k9s, Helm, minikube, k3s), Virtualization (VirtualBox, Virt-Manager, Firecracker), Network & Security (Wireshark, nmap) and Distrobox, plus Terraform, OpenTofu, Ansible, DBeaver, Postman, PowerShell and Toolbx |
| **Gaming** | Folders for Game Launchers (Steam, Lutris, Heroic, Bottles, Prism Launcher, Xodus Nexus), Emulators (RetroArch, Dolphin Emulator, PPSSPP), Game Streaming (Sunshine, Moonlight) and Gaming Utilities (Wine, ProtonUp-Qt, MangoHud, Gamemode, Boxflat, Flatseal, Gear Lever) |
| **Internet** | Browsers (Firefox, Brave, Chrome, Chromium, Vivaldi, Opera, LibreWolf, Zen, Thorium, Tor), email clients, messaging (Signal, Discord, Slack, Telegram, Zoom, WhatsApp, Microsoft Teams, Mattermost), and VPNs (ProtonVPN, Mullvad, NordVPN, OpenVPN, PIA, Tailscale, WireGuard) |
| **Package Managers** | Flatpak, Homebrew, Nix, Snap, deb-get, Pacstall, yay, paru — added alongside the native manager, never replacing it |
| **Productivity** | ArtCraft Launcher, LibreOffice, OnlyOffice, WPS, GIMP, Inkscape, Krita, Kdenlive, OBS, VLC, Multimedia Codecs, Obsidian, Joplin, Logseq, Bitwarden, 1Password, KeePassXC, Cryptomator, VeraCrypt, Nextcloud, NVIDIA PAIR, WinApps, WinBoat, and more: media (mpv, Kodi, Spotify), creative (Blender, Darktable, RawTherapee, Shotcut, Scribus) and documents (Calibre, Anki, Okular, Xournal++) |
| **Remote Admin** | Cockpit, Enable RDP (xrdp or krdp), OpenSSH, Remmina, krdpc, RustDesk, AnyDesk, Termius, Devolutions RDM, OpenRSAT |
| **File Managers** | Nautilus, Dolphin, Thunar, Nemo, Caja, PCManFM-Qt, Krusader, and the terminal managers (Midnight Commander, Ranger, nnn, Superfile) |
| **Firewalls** | UFW and firewalld, each with its GUI front end (Gufw, firewall-config) |
| **Login Screens** | SDDM, GDM, LightDM, ly, LXDM, plus SDDM themes and the LightDM Slick Greeter |
| **Window Managers** | Hyprland, Sway, i3, bspwm, awesome, dwm, Openbox |
| **System Tools** | Folders for Monitors (Btop, htop, nvtop, GPU Task Manager, TMOG, Stacer), Power & Memory (TLP, auto-cpufreq, zram, earlyoom), Disk & Cleanup (smartmontools, ncdu, Filelight, BleachBit), System Info (Fastfetch, inxi, HardInfo, CPU-X), Shell Tools (bat, ripgrep, fzf, eza, zoxide, starship, tldr, Pay Respects, Zsh + Oh My Zsh), Terminal Emulators (Alacritty, kitty, Ghostty, WezTerm, Konsole, Kwi, Ptyxis, Terminator, Xfce Terminal, Yakuake) and Kernel Managers, plus ClamAV, CUPS, Input Leap and OCCT |

Every entry, with its per-utility description and any distro limits, is in
[docs/utilities.md](docs/utilities.md). For what is installed on *this* machine,
run `./linux_util.sh --list`.

---

## Command-line use

```
./linux_util.sh [options]

  -h, --help              Show usage information
      --version           Show script version (release tag, or commit between releases)
      --list              List all utilities with current install status
      --install <name>    Install a utility by name
      --uninstall <name>  Uninstall a utility by name
      --update <name>     Update a utility by name
      --update-all        Update every currently installed utility
      --check <name>      Exit 0 if installed, 1 if not
      --dry-run           Preview actions without making any changes
      --verbose           Extra status messages
      --debug             Internal state details
      --json              Machine-readable JSON output (with --list or --check)
      --no-color          Disable coloured output
      --setup-logrotate   Install logrotate config for linux_util logs
      --export-profile [<profile>] <file>
                          Export a profile's utility list (or every profile) to JSON
      --import-profile <file>
                          Install the utilities listed in an exported profile
```

Utility names are matched case-insensitively and support partial matches.
`--dry-run` can be combined with any action flag.

`--install`, `--uninstall` and `--update` exit 0 on success, 1 on failure,
and 3 (printing `No changes: <name>`) when the run went fine but had nothing
to change, such as System Updates with no package updates.

```bash
./linux_util.sh --list
./linux_util.sh --check "Docker"
./linux_util.sh --install "Visual Studio Code"
./linux_util.sh --dry-run --update-all
```

Tab-completion for bash and zsh ships in `completions/` — setup is in
[docs/configuration.md](docs/configuration.md#shell-completions).

---

## Supported distributions

| Family | Distributions | Package manager |
|--------|--------------|-----------------|
| Debian/Ubuntu | Ubuntu, Debian, Linux Mint, Pop!\_OS, elementary OS, Zorin, Kali, KDE neon | `apt` |
| Fedora | Fedora | `dnf` |
| RHEL | RHEL, CentOS, Rocky Linux, AlmaLinux, Oracle Linux | `dnf` / `yum` |
| Arch | Arch Linux, Manjaro, EndeavourOS, Garuda, Artix, CachyOS | `pacman` + AUR |
| openSUSE | openSUSE Leap, Tumbleweed, SLES | `zypper` |
| Alpine | Alpine Linux, postmarketOS | `apk` |

On Alpine only the utilities Alpine's own repositories carry are listed; anything
that needs glibc or a `.deb`/`.rpm` is not offered there. Alpine has no `sudo` by
default: linux_util uses `sudo` or `doas` if installed and otherwise `su`, which
asks for the root password for every root command (`su -c 'apk add doas'` once
makes that a single prompt). On first run it offers to install the GNU versions
of `grep`, `sed`, `gawk`, `coreutils` and `findutils` that BusyBox lacks.

Unrecognised distributions are matched via `ID_LIKE` in `/etc/os-release`, then
by auto-detecting the available package manager.

CI checks distro detection on every release of Debian, Ubuntu, Fedora, Rocky
Linux, openSUSE Leap and Alpine that is still supported, plus Arch Linux and
openSUSE Tumbleweed (see the `distro-smoke` job in
[ci.yml](.github/workflows/ci.yml)).

---

## Automatic snapshots

A system snapshot is taken before every install, uninstall, or update, giving
you a rollback point.

| Tool | Distros | Notes |
|------|---------|-------|
| **Timeshift** | All supported distros | Used whenever `timeshift` is installed |
| **Snapper** | Arch-based (CachyOS, Manjaro, …) | Fallback when Timeshift is absent and Snapper has a root config |

Whichever is available is detected automatically; Timeshift configures its
backup device on first use. Each snapshot is tagged with the operation that
triggered it (e.g. `linux_util: Install Docker`), and **Create Snapshot** /
**Restore Snapshot** are also available as System Tasks — a restore always takes
a safety snapshot first. Snapshotting is non-blocking: if it fails, the
operation still proceeds.

---

## Logs and configuration

Every run writes timestamped logs to `logs/`, with `success_latest.log` and
`error_latest.log` symlinked to the most recent pair. `./manage_logs.sh` lists,
views, tails, searches, and prunes them.

Behaviour is tuned with an optional config file:

```bash
cp linux_util.conf.example linux_util.conf
```

It controls log retention and level, confirmation prompts, retry behaviour, the
DNS and free-disk pre-flight checks, and backups. Full setting table:
[docs/configuration.md](docs/configuration.md).

---

## Something not working?

Common problems — the script refusing to run, failed package installs, AUR
support being off by default, and the password prompts that appear inside xrdp
sessions — are covered in
[docs/troubleshooting.md](docs/troubleshooting.md).

## Contributing

Project layout, how to add a new utility installer, code style, and the test
suite are in [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go to the
`dev` branch, not `main`. Everyone taking part follows the
[Code of Conduct](CODE_OF_CONDUCT.md).

```bash
bash tests/test_linux_util.sh
```

## License

This project is licensed under the [MIT License](LICENSE).
