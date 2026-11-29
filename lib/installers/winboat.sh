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
