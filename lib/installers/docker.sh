#!/bin/bash
# Docker installer functions

# _docker_fedora_releasever finds the newest Fedora version Docker's own repo
# actually has package data for. Docker lags Fedora releases by weeks, so the
# running system's version (from rpm's $releasever) can 404 against
# download.docker.com even though it's a real, current Fedora release.
# Walks backward from the current version, checking each one's repodata, and
# stops at the first that exists. Falls back to the current version if none
# of the recent ones are reachable (e.g. offline), so the caller's sed is a
# no-op and behaves as it did before this check existed.
_docker_fedora_releasever() {
    local _cur
    _cur=$(rpm -E %fedora 2>/dev/null)
    [[ "$_cur" == "rawhide" || -z "$_cur" ]] && _cur="${DISTRO_VERSION_ID:-}"
    [[ -z "$_cur" ]] && return 1

    local _v
    for ((_v = _cur; _v > _cur - 5; _v--)); do
        if curl -fsSL --head -o /dev/null \
            "https://download.docker.com/linux/fedora/${_v}/x86_64/stable/repodata/repomd.xml"; then
            echo "$_v"
            return 0
        fi
    done

    echo "$_cur"
}

# _docker_pin_fedora_repo_if_needed pins /etc/yum.repos.d/docker-ce.repo's
# $releasever to a version Docker's repo actually serves, if that file exists
# and is still unpinned. This is deliberately not folded into
# setup_install_docker alone: a docker-ce.repo can reach a system three other
# ways that install never touches — Docker installed before this pin existed,
# Docker installed by something other than this project, or a Fedora release
# bump landing after install pinned an older, now-irrelevant version (which is
# harmless, since sed only acts on a literal, unresolved $releasever). Called
# from System Updates and update_docker so a fresh dnf refresh never 404s on
# this repo regardless of how Docker got onto the box.
_docker_pin_fedora_repo_if_needed() {
    [[ "$DISTRO_ID" == "fedora" ]] || return 0
    local _repo_file="/etc/yum.repos.d/docker-ce.repo"
    [[ -f "$_repo_file" ]] || return 0
    grep -q '\$releasever' "$_repo_file" || return 0

    local _fed_ver
    _fed_ver=$(_docker_fedora_releasever)
    if [[ -n "$_fed_ver" ]]; then
        run_as_root sed -i "s|\$releasever|${_fed_ver}|g" "$_repo_file"
    fi
}

# --- Docker (utility version) ---
setup_install_docker() {
    info "Installing Docker..."
    ensure_tools

    case "$PKG_MGR" in
        apt)
            run_as_root apt-get update
            run_as_root apt-get install -y apt-transport-https ca-certificates curl gnupg || {
                error "Docker installation failed: could not install the packages it needs first."
                return 1
            }

            if [[ "$DISTRO_ID" == "ubuntu" || "$DISTRO_ID" == "linuxmint" || "$DISTRO_ID" == "pop" || "$DISTRO_ID" == "neon" ]]; then
                run_as_root apt-get install -y software-properties-common || {
                    error "Docker installation failed: could not install software-properties-common."
                    return 1
                }
            fi

            local docker_dist="$DISTRO_ID"
            local docker_codename="${DISTRO_VERSION_CODENAME:-stable}"
            if [[ "$DISTRO_ID" == "linuxmint" || "$DISTRO_ID" == "pop" || "$DISTRO_ID" == "neon" || "$DISTRO_ID" == "kubuntu" ]]; then
                docker_dist="ubuntu"
                if [[ "$DISTRO_ID" == "neon" ]]; then
                    if [[ -f /etc/upstream-release/lsb-release ]]; then
                        docker_codename=$(grep -oP '(?<=DISTRIB_CODENAME=).+' /etc/upstream-release/lsb-release)
                    fi
                    docker_codename="${docker_codename:-noble}"
                fi
            fi

            # Download the key to a file first: in "curl | gpg" a failed download
            # hands gpg nothing and the step could still look as if it worked.
            local docker_key
            download_script "https://download.docker.com/linux/${docker_dist}/gpg" docker_key || {
                error "Docker installation failed: could not download Docker's signing key."
                return 1
            }
            run_as_root gpg --yes --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg "$docker_key" || {
                error "Docker installation failed: could not store Docker's signing key."
                return 1
            }
            run_as_root chmod 644 /usr/share/keyrings/docker-archive-keyring.gpg
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/${docker_dist} ${docker_codename} stable" | \
                sudo tee /etc/apt/sources.list.d/docker.list > /dev/null || {
                error "Docker installation failed: could not add Docker's package repository."
                return 1
            }
            run_as_root apt-get update
            run_as_root apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || {
                error "Docker installation failed: the Docker packages could not be installed."
                return 1
            }
            ;;

        dnf|yum)
            run_as_root_sh "$PKG_MGR install -y dnf-plugins-core 2>/dev/null || $PKG_MGR install -y yum-utils" || {
                error "Docker installation failed: could not install the repository tools."
                return 1
            }

            local docker_repo
            [[ "$DISTRO_ID" == "fedora" ]] && docker_repo="https://download.docker.com/linux/fedora/docker-ce.repo" || docker_repo="https://download.docker.com/linux/centos/docker-ce.repo"

            run_as_root curl -fsSLo /etc/yum.repos.d/docker-ce.repo "${docker_repo}" || {
                error "Docker installation failed: could not download Docker's repository file."
                return 1
            }

            # Docker's repo file uses $releasever in its baseurl, and DNF resolves
            # that from the running system. A new Fedora release (e.g. a beta) is
            # routinely ahead of Docker's own repo, which only adds a version
            # directory some weeks after Fedora ships it — dnf then 404s on every
            # refresh. Pin $releasever to the newest Fedora version Docker actually
            # publishes, so install and future updates work against a real repo.
            _docker_pin_fedora_repo_if_needed

            run_as_root "$PKG_MGR" install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin || {
                error "Docker installation failed: the Docker packages could not be installed."
                return 1
            }
            run_as_root systemctl start docker || warn "Could not start the Docker service."
            run_as_root systemctl enable docker || warn "Could not enable the Docker service at boot."
            ;;

        zypper)
            run_as_root zypper install -y docker docker-compose || {
                error "Docker installation failed: the Docker packages could not be installed."
                return 1
            }
            run_as_root systemctl start docker || warn "Could not start the Docker service."
            run_as_root systemctl enable docker || warn "Could not enable the Docker service at boot."
            ;;

        pacman)
            run_as_root pacman -S --noconfirm docker docker-compose docker-buildx || {
                error "Docker installation failed: the Docker packages could not be installed."
                return 1
            }
            run_as_root systemctl enable --now containerd.service || warn "Could not start the containerd service."
            run_as_root systemctl enable --now docker.service || warn "Could not start the Docker service."
            ;;

        *)
            error "Docker installation not fully supported for ${DISTRO_ID}"
            return 1
            ;;
    esac

    run_as_root_sh "groupadd docker 2>/dev/null || true"
    run_as_root usermod -aG docker "${USER}" || warn "Failed to add ${USER} to docker group — you may need to run docker with sudo."

    info "Docker installed successfully. You may need to log out and back in for group membership to take effect."

    sudo docker version &>/dev/null && info "Docker verification complete."

    return 0
}

check_docker() {
    _run_native docker --version &>/dev/null
}

uninstall_docker() {
    info "Uninstalling Docker..."
    run_as_root systemctl stop docker 2>/dev/null || true
    run_as_root systemctl disable docker 2>/dev/null || true
    case "$DISTRO_FAMILY" in
        debian)
            pkg_remove docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
            # Docker Sandboxes (docker-sbx) updates from the same repository: keep it while that is installed.
            if ! pkg_check_installed docker-sbx; then
                run_as_root rm -f /etc/apt/sources.list.d/docker.list
                run_as_root rm -f /usr/share/keyrings/docker-archive-keyring.gpg
                run_as_root rm -f /etc/apt/keyrings/docker.gpg
            fi
            ;;
        fedora|rhel)
            pkg_remove docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
            ;;
        arch)
            pkg_remove docker docker-compose docker-buildx
            ;;
        suse)
            pkg_remove docker docker-compose docker-buildx
            ;;
    esac
    # Registry credentials and contexts stay (issue #101).
    info "Your Docker settings in ~/.docker were kept."
}

update_docker() {
    info "Updating Docker..."
    case "$DISTRO_FAMILY" in
        debian)
            pkg_upgrade docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
            ;;
        fedora|rhel)
            _docker_pin_fedora_repo_if_needed
            pkg_upgrade docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
            ;;
        arch)
            pkg_upgrade docker docker-compose docker-buildx
            ;;
        suse)
            pkg_upgrade docker docker-compose docker-buildx
            ;;
    esac
}
get_version_docker() {
    _run_native docker --version 2>/dev/null | grep -oP 'Docker version \K[0-9]+\.[0-9]+\.[0-9]+' || echo ""
}
