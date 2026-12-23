#!/bin/bash
# WinBoat installer functions
# https://github.com/winboat-org/winboat
#
# WinBoat runs Windows in a Docker or Podman container (dockur/windows) and
# shows its applications as ordinary windows on the Linux desktop through
# FreeRDP RemoteApp. It is in no distribution's repositories, so the package is
# taken from WinBoat's own GitHub release -- a .rpm on Fedora, a .deb on Debian
# and Ubuntu, both x86_64 only -- checked against the SHA-256 GitHub publishes
# for it, then installed with the package manager so the libraries it needs come
# from the distribution.
#
# The package does not depend on FreeRDP, a container engine or KVM, so the
# installer adds FreeRDP 3 and then says which of the other two are missing.
# Docker and Podman are their own entries in this menu. Windows itself is set up
# from WinBoat's first-run window, not here.
#
# Uninstalling removes the program only. The Windows container and its disk, and
# WinBoat's settings (~/.local/share/winboat-app), are kept.

# --- WinBoat ---

_WINBOAT_REPO="winboat-org/winboat"

# Release file name for this family.
_winboat_asset_re() {
    case "$DISTRO_FAMILY" in
        fedora) echo 'winboat-[0-9][^/]*-x86_64\.rpm' ;;
        debian) echo 'winboat-[0-9][^/]*-amd64\.deb' ;;
        *)      return 1 ;;
    esac
}

# Newest release without the leading v: v0.9.2 -> 0.9.2. Also what System
# Updates compares against get_version_winboat.
_winboat_latest_version() { github_latest_tag "$_WINBOAT_REPO" | sed 's/^v//'; }

check_winboat() { _check_standard winboat winboat ""; }

# Download the newest release file, check it and install it.
_winboat_install_release() {
    local re tmp file rc
    re=$(_winboat_asset_re) || { error "WinBoat has no package for ${DISTRO_NAME:-this system}."; return 1; }
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/winboat-XXXXXX") || return 1
    file=$(github_asset_download "$_WINBOAT_REPO" "$re" "$tmp") || { rm -rf "$tmp"; return 1; }
    pkg_install_local "$file"
    rc=$?
    rm -rf "$tmp"
    return $rc
}

# What WinBoat needs besides the package, said once after installing. Warnings
# only: Docker or Podman may be set up straight afterwards, and KVM can be
# missing on a machine that is only being prepared.
_winboat_prerequisite_hints() {
    if ! command -v docker &>/dev/null && ! command -v podman &>/dev/null; then
        warn "WinBoat needs Docker (with Docker Compose v2) or Podman 4 or newer (with podman-compose) to run Windows."
        warn "Install Docker or Podman from the Containers & Kubernetes folder of this menu."
    fi
    if [[ ! -e /dev/kvm ]]; then
        warn "/dev/kvm is missing: Windows cannot run without hardware virtualization."
        warn "Enable VT-x/AMD-V in your BIOS/UEFI; inside a virtual machine, turn on nested virtualization."
    fi
}

# WinBoat's own settings file. It writes the file itself on first start and
# fills in any key that is missing, so a file holding only the keys set here is
# valid.
_WINBOAT_CONFIG="$HOME/.winboat/winboat.config.json"

# Put "/monitors:$1" into WinBoat's FreeRDP arguments and switch its
# Multi-Monitor Support from None to Span, leaving a mode already chosen alone.
# $2 is how WinBoat stores that mode: "number" (0 none, 1 MultiMon, 2 Span, as
# in 0.9.x) or "string". An existing file keeps its own style. A file that is
# not valid JSON is never overwritten.
_winboat_write_monitors() {
    command -v python3 &>/dev/null || return 1
    mkdir -p "${_WINBOAT_CONFIG%/*}" || return 1
    python3 -I - "$_WINBOAT_CONFIG" "$1" "$2" <<'WINBOAT_PY_EOF'
import json, os, sys, tempfile

path, monitors, style = sys.argv[1:4]
cfg = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    if not isinstance(cfg, dict):
        sys.exit(1)

args = cfg.get("rdpArgs")
if not isinstance(args, list):
    args = []
args.append({"newArg": "/monitors:" + monitors, "isReplacement": False})
cfg["rdpArgs"] = args

mode = cfg.get("multiMonitor")
if mode in (None, 0, "None"):
    if isinstance(mode, int) and not isinstance(mode, bool):
        style = "number"
    elif isinstance(mode, str):
        style = "string"
    cfg["multiMonitor"] = 2 if style == "number" else "Span"

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".winboat-config-")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=4)
    if os.path.exists(path):
        os.chmod(tmp, os.stat(path).st_mode & 0o777)
    os.replace(tmp, path)
except BaseException:
    os.unlink(tmp)
    raise
WINBOAT_PY_EOF
}

# Ask which monitors to use and write the answer into WinBoat's settings, where
# its Settings page shows it under FreeRDP Arguments. Skipped when an argument
# naming monitors is already there, so a re-run never asks again or doubles it.
_winboat_configure_monitors() {
    if [[ -f "$_WINBOAT_CONFIG" ]] && grep -Eq '"newArg"[[:space:]]*:[[:space:]]*"/monitors:' "$_WINBOAT_CONFIG"; then
        info "WinBoat's FreeRDP arguments already name monitors — keeping them."
        return 0
    fi
    prompt_rdp_monitors
    [[ -n "$_RDP_MONITOR_LIST" ]] || return 0

    local style=string
    [[ "$(get_version_winboat)" == 0.9.* ]] && style=number
    if _winboat_write_monitors "$_RDP_MONITOR_LIST" "$style"; then
        info "Set /monitors:$_RDP_MONITOR_LIST and Span in $_WINBOAT_CONFIG."
        info "Restart WinBoat if it is open. In its Settings, FreeRDP Arguments shows once Advanced features is on."
    else
        warn "Could not edit $_WINBOAT_CONFIG — in WinBoat's Settings, add the FreeRDP argument /monitors:$_RDP_MONITOR_LIST and set Multi-Monitor Support to Span."
    fi
}

install_winboat() {
    info "Installing WinBoat..."
    ensure_tools
    ensure_freerdp3 || {
        error "Could not provide FreeRDP 3, which WinBoat requires."
        return 1
    }
    local rdp_major
    rdp_major=$(freerdp_major_version)
    if [[ -n "$rdp_major" && "$rdp_major" -lt 3 ]] && ! flatpak_is_installed "com.freerdp.FreeRDP"; then
        warn "FreeRDP $rdp_major found — WinBoat needs version 3."
    fi
    _winboat_install_release || return 1
    _winboat_prerequisite_hints
    _winboat_configure_monitors
    info "WinBoat installed."
    info "Open WinBoat from the application menu; its first-run window sets up Windows."
}

# The Windows container and its disk, and ~/.local/share/winboat-app, are kept.
uninstall_winboat() {
    info "Uninstalling WinBoat..."
    pkg_remove winboat
    info "WinBoat's Windows container, its disk and ~/.local/share/winboat-app were left in place."
}

update_winboat() {
    info "Updating WinBoat..."
    local latest cur
    latest=$(_winboat_latest_version) || latest=""
    [[ -n "$latest" ]] || { error "Could not read the latest WinBoat release from GitHub."; return 1; }
    cur=$(get_version_winboat)
    if [[ "$cur" == "$latest" ]]; then
        info "WinBoat is already at the latest version (${cur})."
        return 0
    fi
    _winboat_install_release
}

get_version_winboat() {
    _ver_from_pkg winboat || echo ""
}
