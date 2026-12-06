#!/bin/bash
# Docker Sandboxes (sbx) installer functions
# https://docs.docker.com/ai/sandboxes/
#
# Docker Sandboxes runs AI coding agents (Claude Code, Codex, Copilot, ...) in
# their own microVMs, driven by the `sbx` command. The package is `docker-sbx`
# in Docker's own apt repository (download.docker.com/linux/ubuntu). Docker
# documents Linux support for Ubuntu 24.04 and newer only, on x86_64 and arm64,
# and says it does not test derivatives such as Linux Mint or Pop!_OS, so the
# entry is offered on Ubuntu 24.04+ only.
#
# The package depends only on ca-certificates and dbus-daemon (it recommends
# apparmor and gnome-keyring): Docker Engine is not required. Local sandboxes need KVM and the user in the kvm group. Signing in
# (`sbx login`) opens a browser, so it is left to the user.

# --- Docker Sandboxes ---

_SBX_KEY_URL="https://download.docker.com/linux/ubuntu/gpg"
# Docker's package signing key ("Docker Release (CE deb)").
_SBX_KEY_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
# The same key file and list file as the Docker utility (docker.sh) uses, so a
# later Docker install finds the repository already set up and apt never sees
# the same repository signed by two different keyrings.
_SBX_KEYRING="/usr/share/keyrings/docker-archive-keyring.gpg"
_SBX_LIST="/etc/apt/sources.list.d/docker.list"

check_docker_sandboxes() { _check_standard sbx docker-sbx ""; }

# True when apt already has Docker's Ubuntu repository from any source file, for
# example one written by Docker's own get.docker.com script.
_sbx_repo_present() {
    grep -rqsE 'download\.docker\.com/linux/ubuntu' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null
}

_sbx_add_repo() {
    if _sbx_repo_present; then
        info "Docker's package repository is already set up."
        return 0
    fi
    # The key is checked against Docker's published fingerprint before it is trusted.
    _add_apt_repo \
        "$_SBX_KEY_URL" \
        "$_SBX_KEYRING" \
        "deb [arch=$(dpkg --print-architecture) signed-by=${_SBX_KEYRING}] https://download.docker.com/linux/ubuntu ${DISTRO_VERSION_CODENAME} stable" \
        "$_SBX_LIST" \
        "$_SBX_KEY_FPR"
}

# What local sandboxes need besides the package, said once after installing.
# Warnings only: a machine can be prepared before virtualization is switched on.
_sbx_prerequisite_hints() {
    if [[ ! -e /dev/kvm ]]; then
        warn "/dev/kvm is missing: local sandboxes cannot start without hardware virtualization."
        warn "Enable VT-x/AMD-V in your BIOS/UEFI; inside a virtual machine, turn on nested virtualization."
    elif ! id -nG "${USER:-$(id -un)}" | tr ' ' '\n' | grep -qx kvm; then
        warn "${USER:-$(id -un)} is not in the kvm group, which local sandboxes need:"
        warn "  sudo usermod -aG kvm \$USER   (then log out and back in)"
    fi
}

install_docker_sandboxes() {
    info "Installing Docker Sandboxes..."
    if [[ "$PKG_MGR" != "apt" || "$DISTRO_ID" != "ubuntu" || "${DISTRO_VERSION_ID%%.*}" -lt 24 ]]; then
        error "Docker Sandboxes is documented for Ubuntu 24.04 and newer only; ${DISTRO_NAME:-this system} is not supported."
        return 1
    fi
    case "$(dpkg --print-architecture)" in
        amd64|arm64) ;;
        *) error "Docker Sandboxes has no package for $(dpkg --print-architecture)."; return 1 ;;
    esac
    ensure_tools
    _sbx_add_repo || {
        error "Docker Sandboxes installation failed: could not set up Docker's package repository."
        return 1
    }
    pkg_install docker-sbx || {
        error "Docker Sandboxes installation failed: the docker-sbx package could not be installed."
        return 1
    }
    _sbx_prerequisite_hints
    info "Docker Sandboxes installed."
    info "Run 'sbx login' to sign in (it opens your browser), then 'sbx run' to start an agent."
}

# Removes the program. Docker's repository is removed too unless Docker Engine
# is installed from it, because the Docker utility shares that repository.
# Nothing in the home folder is touched.
uninstall_docker_sandboxes() {
    info "Uninstalling Docker Sandboxes..."
    pkg_remove docker-sbx
    if ! pkg_check_installed docker-ce && ! pkg_check_installed docker-ce-cli; then
        run_as_root rm -f "$_SBX_LIST" "$_SBX_KEYRING"
    fi
    info "Nothing in your home folder was removed."
}

update_docker_sandboxes() {
    info "Updating Docker Sandboxes..."
    pkg_upgrade docker-sbx
}

get_version_docker_sandboxes() {
    _ver_from_pkg docker-sbx || echo ""
}
