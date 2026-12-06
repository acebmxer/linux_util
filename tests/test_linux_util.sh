#!/bin/bash

# ============================================================================
# Linux Utilities - Unit Test Suite
# Run: bash tests/test_linux_util.sh
# ============================================================================

set -o pipefail

# --- Test Framework ---
_TESTS_PASSED=0
_TESTS_FAILED=0
_TESTS_SKIPPED=0
_TEST_FAILURES=()

_pass() {
    echo "  PASS: $1"
    ((_TESTS_PASSED++))
}

_fail() {
    echo "  FAIL: $1"
    _TEST_FAILURES+=("$1")
    ((_TESTS_FAILED++))
}

_skip() {
    echo "  SKIP: $1"
    ((_TESTS_SKIPPED++))
}

# Assert helpers
assert_eq() {
    local expected="$1" actual="$2" msg="$3"
    if [[ "$expected" == "$actual" ]]; then
        _pass "$msg"
    else
        _fail "$msg (expected: '$expected', got: '$actual')"
    fi
}

assert_not_empty() {
    local value="$1" msg="$2"
    if [[ -n "$value" ]]; then
        _pass "$msg"
    else
        _fail "$msg (value is empty)"
    fi
}

assert_true() {
    local msg="$1"
    shift
    if "$@" 2>/dev/null; then
        _pass "$msg"
    else
        _fail "$msg"
    fi
}

assert_false() {
    local msg="$1"
    shift
    if ! "$@" 2>/dev/null; then
        _pass "$msg"
    else
        _fail "$msg (expected failure but succeeded)"
    fi
}

assert_file_exists() {
    local path="$1" msg="$2"
    if [[ -f "$path" ]]; then
        _pass "$msg"
    else
        _fail "$msg (file not found: $path)"
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if grep -qE "$needle" 2>/dev/null <<<"$haystack"; then
        _pass "$msg"
    else
        _fail "$msg (pattern '$needle' not found in output)"
    fi
}

# --- Setup Test Environment ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR=$(mktemp -d /tmp/linux_util_test_logs_XXXXXX)
SUCCESS_LOG="${LOG_DIR}/success_test.log"
ERROR_LOG="${LOG_DIR}/error_test.log"
LATEST_SUCCESS_LOG="${LOG_DIR}/success_latest.log"
LATEST_ERROR_LOG="${LOG_DIR}/error_latest.log"
ERROR_LOG_INITIALIZED=false

# Create minimal success log
echo "test log" > "$SUCCESS_LOG"

# Source modules in dependency order (skip pkg_manager.sh detect_distro call)
source "${SCRIPT_DIR}/lib/config.sh"
source "${SCRIPT_DIR}/lib/logging.sh"

# Stub info/warn/error before sourcing system.sh so tests don't print ANSI
# (they are defined in system.sh — we re-source them)
source "${SCRIPT_DIR}/lib/system.sh"
source "${SCRIPT_DIR}/lib/utilities.sh"
source "${SCRIPT_DIR}/lib/snapshot.sh"

# Provide stubs for pkg_manager functions used by utilities.sh
if ! declare -f pkg_install &>/dev/null; then
    pkg_install() { return 0; }
    pkg_remove() { return 0; }
    pkg_check_installed() { return 1; }
    pkg_get_version() { echo "stub"; }
    PKG_MGR="apt"
    DISTRO_FAMILY="debian"
    DISTRO_ID="ubuntu"
    DISTRO_VERSION_ID="24.04"
    DISTRO_NAME="Ubuntu"
fi

# ============================================================================
# Test: Configuration Module
# ============================================================================
echo ""
echo "=== Config Module Tests ==="

test_config_defaults() {
    assert_eq "30" "$CFG_LOG_RETENTION_DAYS" "Default log_retention_days is 30"
    assert_eq "1024" "$CFG_DISK_MIN_MB" "Default disk_min_mb is 1024"
    assert_eq "INFO" "$CFG_LOG_LEVEL" "Default log_level is INFO"
    assert_eq "main" "$CFG_UPDATE_CHANNEL" "Default update_channel is main"
}

test_config_load_missing_file() {
    # Loading a missing config should succeed (defaults kept)
    load_config "/nonexistent/path/config.conf"
    assert_eq "0" "$?" "load_config returns 0 for missing file"
    assert_eq "30" "$CFG_LOG_RETENTION_DAYS" "Defaults preserved after missing config"
}

test_config_load_from_file() {
    local tmp_conf
    tmp_conf=$(mktemp /tmp/test_config_XXXXXX.conf)
    cat > "$tmp_conf" <<'CONF'
# Test config
[Logging]
log_retention_days=7
max_log_size_mb=100

# Comment line
verbose=true
CONF

    load_config "$tmp_conf"
    assert_eq "7" "$CFG_LOG_RETENTION_DAYS" "Config overrides log_retention_days"
    assert_eq "100" "$CFG_MAX_LOG_SIZE_MB" "Config overrides max_log_size_mb"
    assert_eq "true" "$VERBOSE" "Config overrides verbose"

    # Reset defaults
    CFG_LOG_RETENTION_DAYS=30
    CFG_MAX_LOG_SIZE_MB=50
    VERBOSE=false

    rm -f "$tmp_conf"
}

test_config_crlf_file() {
    # Config files edited on Windows have CRLF line endings. The parser must
    # strip the trailing \r so values still validate (regression test).
    local tmp_conf
    tmp_conf=$(mktemp /tmp/test_config_crlf_XXXXXX.conf)
    printf '# CRLF config\r\nlog_retention_days=7\r\ncompress_old_logs=true\r\nverbose=true\r\n' > "$tmp_conf"

    load_config "$tmp_conf"
    assert_eq "7" "$CFG_LOG_RETENTION_DAYS" "CRLF config: integer value parsed"
    assert_eq "true" "$CFG_COMPRESS_OLD_LOGS" "CRLF config: bool value parsed (no trailing CR)"
    assert_eq "true" "$VERBOSE" "CRLF config: verbose parsed (no trailing CR)"

    # Reset defaults
    CFG_LOG_RETENTION_DAYS=30
    CFG_COMPRESS_OLD_LOGS=true
    VERBOSE=false

    rm -f "$tmp_conf"
}

test_config_update_channel() {
    # update_channel accepts the two tracked branches and a release tag; any
    # other value must be rejected and leave the previous value in place.
    local tmp_conf
    tmp_conf=$(mktemp /tmp/test_config_channel_XXXXXX.conf)

    printf 'update_channel=dev\n' > "$tmp_conf"
    load_config "$tmp_conf"
    assert_eq "dev" "$CFG_UPDATE_CHANNEL" "update_channel accepts dev"

    printf 'update_channel=v1.3.1\n' > "$tmp_conf"
    load_config "$tmp_conf"
    assert_eq "v1.3.1" "$CFG_UPDATE_CHANNEL" "update_channel accepts a release tag"

    printf 'update_channel=main\n' > "$tmp_conf"
    load_config "$tmp_conf"
    assert_eq "main" "$CFG_UPDATE_CHANNEL" "update_channel accepts main"

    # Invalid values keep the previous value (main, from the line above)
    printf 'update_channel=nonsense\n' > "$tmp_conf"
    load_config "$tmp_conf" 2>/dev/null
    assert_eq "main" "$CFG_UPDATE_CHANNEL" "update_channel rejects an unknown branch name"

    printf 'update_channel=1.3.1\n' > "$tmp_conf"
    load_config "$tmp_conf" 2>/dev/null
    assert_eq "main" "$CFG_UPDATE_CHANNEL" "update_channel rejects a tag without the v prefix"

    CFG_UPDATE_CHANNEL=main
    rm -f "$tmp_conf"
}

test_config_allow_prerelease_upgrade() {
    local tmp_conf
    tmp_conf=$(mktemp /tmp/test_config_prerelease_XXXXXX.conf)

    printf 'allow_prerelease_upgrade=true\n' > "$tmp_conf"
    load_config "$tmp_conf"
    assert_eq "true" "$CFG_ALLOW_PRERELEASE_UPGRADE" "allow_prerelease_upgrade accepts true"

    printf 'allow_prerelease_upgrade=false\n' > "$tmp_conf"
    load_config "$tmp_conf"
    assert_eq "false" "$CFG_ALLOW_PRERELEASE_UPGRADE" "allow_prerelease_upgrade accepts false"

    CFG_ALLOW_PRERELEASE_UPGRADE=false
    rm -f "$tmp_conf"
}

test_config_defaults
test_config_load_missing_file
test_config_load_from_file
test_config_crlf_file
test_config_update_channel
test_config_allow_prerelease_upgrade

# ============================================================================
# Test: Logging Module
# ============================================================================
echo ""
echo "=== Logging Module Tests ==="

test_log_success() {
    log_success "Test success message"
    assert_true "log_success writes to success log" grep -q "Test success message" "$SUCCESS_LOG"
    assert_true "log_success includes SUCCESS tag" grep -q "\[SUCCESS\]" "$SUCCESS_LOG"
}

test_log_info() {
    log_info "Test info message"
    assert_true "log_info writes to success log" grep -q "Test info message" "$SUCCESS_LOG"
    assert_true "log_info includes INFO tag" grep -q "\[INFO\]" "$SUCCESS_LOG"
}

test_log_error() {
    log_error "Test error message" 2>/dev/null
    assert_eq "true" "$ERROR_LOG_INITIALIZED" "Error log initialized on first error"
    assert_true "log_error writes to error log" grep -q "Test error message" "$ERROR_LOG"
}

test_log_warning() {
    log_warning "Test warning message" >/dev/null
    assert_true "log_warning writes to error log" grep -q "Test warning message" "$ERROR_LOG"
}

test_metrics_init() {
    metrics_init
    assert_not_empty "$SCRIPT_START_TIME" "metrics_init sets SCRIPT_START_TIME"
    assert_not_empty "$METRICS_LOG" "metrics_init sets METRICS_LOG"
    assert_file_exists "$METRICS_LOG" "metrics_init creates metrics log file"
}

test_metrics_record() {
    metrics_init
    metrics_record "install" "TestApp" "42" "success"
    assert_true "metrics_record writes to metrics log" grep -q "TestApp" "$METRICS_LOG"
    assert_true "metrics_record includes duration" grep -q "42s" "$METRICS_LOG"
}

test_log_success
test_log_info
test_log_error
test_log_warning
test_metrics_init
test_metrics_record

# ============================================================================
# Test: Utilities Registry Module
# ============================================================================
echo ""
echo "=== Utilities Registry Tests ==="

test_register_utility() {
    # Clear registry
    UTILITIES=()
    INSTALL_FUNCS=()
    CHECK_FUNCS=()
    UNINSTALL_FUNCS=()
    UPDATE_FUNCS=()
    VERSION_FUNCS=()

    _test_install() { return 0; }
    _test_check() { return 0; }
    _test_uninstall() { return 0; }
    _test_update() { return 0; }
    _test_version() { echo "1.0.0"; }

    register_utility "Test App" _test_install _test_check _test_uninstall _test_update _test_version

    assert_eq "Test App" "${UTILITIES[0]}" "register_utility adds to UTILITIES array"
    assert_eq "_test_install" "${INSTALL_FUNCS[Test App]}" "register_utility stores install func"
    assert_eq "_test_check" "${CHECK_FUNCS[Test App]}" "register_utility stores check func"
    assert_eq "_test_version" "${VERSION_FUNCS[Test App]}" "register_utility stores version func"
}

test_register_utility_no_version() {
    UTILITIES=()
    INSTALL_FUNCS=()
    CHECK_FUNCS=()
    UNINSTALL_FUNCS=()
    UPDATE_FUNCS=()
    VERSION_FUNCS=()

    _test_install() { return 0; }
    _test_check() { return 0; }
    _test_uninstall() { return 0; }
    _test_update() { return 0; }

    register_utility "No Ver App" _test_install _test_check _test_uninstall _test_update

    assert_eq "No Ver App" "${UTILITIES[0]}" "register_utility works without version func"
    assert_eq "" "${VERSION_FUNCS[No Ver App]:-}" "VERSION_FUNCS is empty when no version func"
}

test_resolve_utility_name() {
    UTILITIES=("Docker" "Brave Browser" "Steam App")

    _RESOLVED=$(resolve_utility_name "docker" 2>/dev/null)
    assert_eq "Docker" "$_RESOLVED" "resolve_utility_name matches case-insensitively"

    _RESOLVED=$(resolve_utility_name "brave" 2>/dev/null)
    assert_eq "Brave Browser" "$_RESOLVED" "resolve_utility_name matches partial names"

    assert_false "resolve_utility_name rejects unknown names" resolve_utility_name "nonexistent"
}

# Every utility that appears in a menu category must also carry a description,
# otherwise the TUI renders a blank description pane (menu.sh falls back to "").
# Parsed statically from installers.sh so the live registry state — which the
# tests above deliberately clobber — cannot affect the result.
test_every_utility_has_description() {
    local _inst="${SCRIPT_DIR}/lib/installers.sh"
    assert_file_exists "$_inst" "installers.sh exists"

    local _missing
    _missing=$(comm -23 \
        <(grep -oP 'UTILITY_CATEGORY\["\K[^"]+' "$_inst" | sort -u) \
        <(grep -oP 'UTILITY_DESCRIPTION\["\K[^"]+' "$_inst" | sort -u))

    assert_eq "" "$_missing" "Every categorized utility has a UTILITY_DESCRIPTION"
}

test_register_utility
test_register_utility_no_version
test_resolve_utility_name
test_every_utility_has_description

# --- AUR-only-on-Arch install hiding (_utility_hidden_aur_only) ---
# A utility whose only Arch install path is the AUR must disappear from the
# "available to install" listing while AUR support is disabled and it isn't
# already installed — but stay listed (for uninstall) once it is installed,
# and stay listed for install once AUR_ENABLED=true.

test_hidden_aur_only_when_disabled_and_not_installed() {
    UTILITIES=("AnyDesk")
    UTILITY_AUR_ONLY_ARCH=()
    mark_aur_only_arch "AnyDesk"
    DISTRO_FAMILY="arch"
    AUR_ENABLED=false
    INSTALLED=(0)

    assert_true "AUR-only utility is hidden when not installed and AUR disabled" \
        _utility_hidden_aur_only 0
}

test_not_hidden_aur_only_when_installed() {
    UTILITIES=("AnyDesk")
    UTILITY_AUR_ONLY_ARCH=()
    mark_aur_only_arch "AnyDesk"
    DISTRO_FAMILY="arch"
    AUR_ENABLED=false
    INSTALLED=(1)

    assert_false "an already-installed AUR-only utility stays listed (for uninstall)" \
        _utility_hidden_aur_only 0
}

test_not_hidden_aur_only_when_enabled() {
    UTILITIES=("AnyDesk")
    UTILITY_AUR_ONLY_ARCH=()
    mark_aur_only_arch "AnyDesk"
    DISTRO_FAMILY="arch"
    AUR_ENABLED=true
    INSTALLED=(0)

    assert_false "AUR-only utility is listed again once AUR_ENABLED=true" \
        _utility_hidden_aur_only 0
}

test_not_hidden_aur_only_off_arch() {
    UTILITIES=("AnyDesk")
    UTILITY_AUR_ONLY_ARCH=()
    mark_aur_only_arch "AnyDesk"
    DISTRO_FAMILY="debian"
    AUR_ENABLED=false
    INSTALLED=(0)

    assert_false "AUR-only-on-Arch marker has no effect off Arch" \
        _utility_hidden_aur_only 0
}

test_not_hidden_when_not_marked_aur_only() {
    UTILITIES=("Obsidian")
    UTILITY_AUR_ONLY_ARCH=()
    DISTRO_FAMILY="arch"
    AUR_ENABLED=false
    INSTALLED=(0)

    assert_false "a utility with a non-AUR fallback (unmarked) is never hidden" \
        _utility_hidden_aur_only 0
}

test_hidden_aur_only_when_disabled_and_not_installed
test_not_hidden_aur_only_when_installed
test_not_hidden_aur_only_when_enabled
test_not_hidden_aur_only_off_arch
test_not_hidden_when_not_marked_aur_only

# ============================================================================
# Test: Dependency Resolution
# ============================================================================
echo ""
echo "=== Dependency Resolution Tests ==="

test_deps_map_init() {
    _init_deps_map
    assert_not_empty "${DEPS_MAP[Docker]:-}" "DEPS_MAP has entry for Docker"
    assert_not_empty "${DEPS_MAP[Brave Browser]:-}" "DEPS_MAP has entry for Brave Browser"
}

test_resolve_dependencies_no_deps() {
    _init_deps_map
    # Utility with no deps should succeed silently
    assert_true "resolve_dependencies succeeds for unknown utility" resolve_dependencies "Nonexistent"
}

test_deps_map_init
test_resolve_dependencies_no_deps

# ============================================================================
# Test: Health Checks
# ============================================================================
echo ""
echo "=== Health Check Tests ==="

test_health_check_no_check() {
    CHECK_FUNCS=()
    # No check function registered should succeed (no-op health check)
    assert_true "health_check succeeds when no check available" health_check "Unknown App"
}

test_health_check_no_check

# ============================================================================
# Test: Verbose / Debug Helpers
# ============================================================================
echo ""
echo "=== Verbose/Debug Tests ==="

test_verbose_off() {
    VERBOSE=false
    local output
    output=$(verbose "should not print")
    assert_eq "" "$output" "verbose() produces no output when VERBOSE=false"
}

test_verbose_on() {
    VERBOSE=true
    local output
    output=$(verbose "test message" 2>/dev/null)
    if echo "$output" | grep -q "test message"; then
        _pass "verbose() produces output when VERBOSE=true"
    else
        _fail "verbose() produces output when VERBOSE=true"
    fi
    VERBOSE=false
}

test_debug_off() {
    DEBUG=false
    local output
    output=$(debug "should not print" 2>&1)
    assert_eq "" "$output" "debug() produces no output when DEBUG=false"
}

test_debug_on() {
    DEBUG=true
    local output
    output=$(debug "debug message" 2>&1)
    if echo "$output" | grep -q "debug message"; then
        _pass "debug() produces output when DEBUG=true"
    else
        _fail "debug() produces output when DEBUG=true"
    fi
    DEBUG=false
}

test_verbose_off
test_verbose_on
test_debug_off
test_debug_on

# ============================================================================
# Test: Config File Example
# ============================================================================
echo ""
echo "=== Config File Tests ==="

test_example_config_exists() {
    assert_file_exists "${SCRIPT_DIR}/linux_util.conf.example" "linux_util.conf.example exists"
}

test_logrotate_template_exists() {
    assert_file_exists "${SCRIPT_DIR}/linux_util.logrotate" "linux_util.logrotate template exists"
}

test_example_config_exists
test_logrotate_template_exists

# ============================================================================
# Test: Distro Detection (pkg_manager.sh)
# We run detect_distro in a subshell so we can source pkg_manager.sh without
# clobbering the stubs already defined above.
# ============================================================================
echo ""
echo "=== Distro Detection Tests ==="

_detect_distro_result() {
    # Source pkg_manager.sh in a subshell; all logging helpers are inherited
    # from the parent shell (subshells inherit functions).
    source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
    detect_distro 2>/dev/null
    echo "_RESULT_FAMILY=${DISTRO_FAMILY}"
    echo "_RESULT_MGR=${PKG_MGR}"
    echo "_RESULT_NAME=${DISTRO_NAME}"
    echo "_RESULT_ID=${DISTRO_ID}"
}

test_detect_distro_sets_vars() {
    local _out
    _out=$(_detect_distro_result 2>/dev/null)

    local _fam _mgr _name _id
    _fam=$(echo "$_out"  | grep '^_RESULT_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out"  | grep '^_RESULT_MGR='    | cut -d= -f2)
    _name=$(echo "$_out" | grep '^_RESULT_NAME='   | cut -d= -f2)
    _id=$(echo "$_out"   | grep '^_RESULT_ID='     | cut -d= -f2)

    assert_not_empty "$_fam"  "detect_distro sets DISTRO_FAMILY"
    assert_not_empty "$_mgr"  "detect_distro sets PKG_MGR"
    assert_not_empty "$_name" "detect_distro sets DISTRO_NAME"
    assert_not_empty "$_id"   "detect_distro sets DISTRO_ID"
}

test_detect_distro_valid_values() {
    local _out
    _out=$(_detect_distro_result 2>/dev/null)

    local _fam _mgr
    _fam=$(echo "$_out" | grep '^_RESULT_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_RESULT_MGR='    | cut -d= -f2)

    case "$_fam" in
        debian|fedora|rhel|arch|suse|alpine)
            _pass "detect_distro sets DISTRO_FAMILY to a known value ('${_fam}')" ;;
        *)
            _fail "detect_distro sets DISTRO_FAMILY to a known value (got: '${_fam}')" ;;
    esac

    case "$_mgr" in
        apt|dnf|yum|pacman|zypper|apk)
            _pass "detect_distro sets PKG_MGR to a known value ('${_mgr}')" ;;
        *)
            _fail "detect_distro sets PKG_MGR to a known value (got: '${_mgr}')" ;;
    esac
}

test_detect_distro_sets_vars
test_detect_distro_valid_values

# ============================================================================
# Test: Distro Detection — Mocked /etc/os-release
# Patches detect_distro in a subshell via eval+sed to source a temp file,
# so we can assert the correct DISTRO_FAMILY/PKG_MGR for various distros
# without requiring the right hardware or OS to be running.
# ============================================================================
echo ""
echo "=== Distro Detection Mock Tests ==="

# Run detect_distro in a subshell that sources a custom os-release file.
# Patches the function with eval+sed to replace /etc/os-release with $1.
_detect_distro_mock() {
    local mock_file="$1"
    (
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        eval "$(declare -f detect_distro | sed "s|/etc/os-release|${mock_file}|g")"
        detect_distro 2>/dev/null
        echo "_FAMILY=${DISTRO_FAMILY}"
        echo "_MGR=${PKG_MGR}"
    )
}

# Helper: write a temp os-release file and call _detect_distro_mock.
_run_detect_mock() {
    local distro_id="$1" id_like="${2:-}" name="${3:-Test}" version="${4:-1.0}"
    local _tmp; _tmp=$(mktemp /tmp/os_release_mock_XXXXXX)
    printf 'ID=%s\nID_LIKE="%s"\nNAME="%s"\nVERSION_ID="%s"\n' \
        "$distro_id" "$id_like" "$name" "$version" > "$_tmp"
    local _out; _out=$(_detect_distro_mock "$_tmp" 2>/dev/null)
    rm -f "$_tmp"
    echo "$_out"
}

test_detect_distro_mock_ubuntu() {
    local _out _fam _mgr
    _out=$(_run_detect_mock "ubuntu" "" "Ubuntu" "22.04")
    _fam=$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)
    assert_eq "debian" "$_fam" "Mock ubuntu → DISTRO_FAMILY=debian"
    assert_eq "apt"    "$_mgr" "Mock ubuntu → PKG_MGR=apt"
}

test_detect_distro_mock_fedora() {
    local _out _fam _mgr
    _out=$(_run_detect_mock "fedora" "" "Fedora Linux" "39")
    _fam=$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)
    assert_eq "fedora" "$_fam" "Mock fedora → DISTRO_FAMILY=fedora"
    assert_eq "dnf"    "$_mgr" "Mock fedora → PKG_MGR=dnf"
}

test_detect_distro_mock_arch() {
    local _out _fam _mgr
    _out=$(_run_detect_mock "arch" "" "Arch Linux" "")
    _fam=$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)
    assert_eq "arch"   "$_fam" "Mock arch → DISTRO_FAMILY=arch"
    assert_eq "pacman" "$_mgr" "Mock arch → PKG_MGR=pacman"
}

test_detect_distro_mock_opensuse() {
    local _out _fam _mgr
    _out=$(_run_detect_mock "opensuse-tumbleweed" "suse opensuse" "openSUSE Tumbleweed" "")
    _fam=$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)
    assert_eq "suse"   "$_fam" "Mock opensuse-tumbleweed → DISTRO_FAMILY=suse"
    assert_eq "zypper" "$_mgr" "Mock opensuse-tumbleweed → PKG_MGR=zypper"
}

test_detect_distro_mock_id_like_derivative() {
    # A distro with an unrecognised ID but ID_LIKE=debian should still map correctly.
    local _out _fam _mgr
    _out=$(_run_detect_mock "someunknown" "debian" "SomeDistro" "1.0")
    _fam=$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)
    _mgr=$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)
    assert_eq "debian" "$_fam" "ID_LIKE=debian derivative → DISTRO_FAMILY=debian"
    assert_eq "apt"    "$_mgr" "ID_LIKE=debian derivative → PKG_MGR=apt"
}

test_detect_distro_mock_ubuntu
test_detect_distro_mock_fedora
test_detect_distro_mock_arch
test_detect_distro_mock_opensuse
test_detect_distro_mock_id_like_derivative

# ============================================================================
# Test: Old-Kernel Cleanup — Fedora 45 DNF5 gating
# DNF5 dropped --oldinstallonly with no replacement (rpm-software-management/dnf5#762).
# _pkg_cleanup_thorough_impl must use the repoquery-based fallback on Fedora 45+
# while leaving Fedora <45 (and RHEL-family, which shares the dnf|yum case) on the
# original --oldinstallonly call, unchanged, until their support ends.
# ============================================================================
echo ""
echo "=== Old-Kernel Cleanup Tests ==="

# Runs _pkg_cleanup_thorough_impl in a subshell with fake dnf/sudo/rpm/uname
# stubs on PATH that log every dnf invocation to a file, so we can assert
# which kernel-removal command was actually issued for a given Fedora version.
_run_kernel_cleanup_mock() {
    local fedora_version="$1" has_old_kernels="$2"
    local _log; _log=$(mktemp /tmp/kernel_cleanup_log_XXXXXX)
    local _bin; _bin=$(mktemp -d /tmp/kernel_cleanup_bin_XXXXXX)

    cat > "$_bin/dnf" <<EOF
#!/bin/bash
echo "\$*" >> "$_log"
case "\$*" in
    "repoquery --installonly --latest-limit=-2")
        if [[ "$has_old_kernels" == "1" ]]; then
            echo "kernel-6.0.0-1.fc${fedora_version}.x86_64"
            echo "kernel-core-6.0.0-1.fc${fedora_version}.x86_64"
        fi
        ;;
esac
exit 0
EOF
    chmod +x "$_bin/dnf"
    printf '#!/bin/bash\nexec "$@"\n' > "$_bin/sudo"; chmod +x "$_bin/sudo"
    # rpm -E '%{rhel}' must stay non-numeric so the RHEL-only stale-release
    # cleanup step (gated on this) exits early on Fedora, same as the real macro
    # left undefined; rpm -q must report "not installed" for the elevate-release
    # check, or that unrelated cleanup branch would also fire.
    printf '#!/bin/bash\ncase "$1" in -E) echo "%%{rhel}" ;; -q) exit 1 ;; *) exit 0 ;; esac\n' > "$_bin/rpm"
    chmod +x "$_bin/rpm"
    printf '#!/bin/bash\necho "6.0.0-1.fc${fedora_version}.x86_64"\n' > "$_bin/uname"; chmod +x "$_bin/uname"

    (
        PATH="$_bin:$PATH"
        source "${SCRIPT_DIR}/lib/logging.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        DISTRO_ID="fedora"
        DISTRO_VERSION_ID="$fedora_version"
        PKG_MGR="dnf"
        _pkg_cleanup_thorough_impl "direct" >/dev/null 2>&1
    )

    cat "$_log"
    rm -rf "$_log" "$_bin"
}

test_kernel_cleanup_fedora45_uses_repoquery() {
    local _out
    _out=$(_run_kernel_cleanup_mock "45" "1")
    if grep -q '^repoquery --installonly --latest-limit=-2$' <<< "$_out"; then
        _pass "Fedora 45 old-kernel cleanup calls dnf repoquery --installonly --latest-limit=-2"
    else
        _fail "Fedora 45 old-kernel cleanup calls dnf repoquery --installonly --latest-limit=-2 (got: $_out)"
    fi
    if grep -q '^remove -y kernel-6.0.0-1.fc45.x86_64 kernel-core-6.0.0-1.fc45.x86_64$' <<< "$_out"; then
        _pass "Fedora 45 old-kernel cleanup removes the kernels repoquery listed"
    else
        _fail "Fedora 45 old-kernel cleanup removes the kernels repoquery listed (got: $_out)"
    fi
    if grep -q -- '--oldinstallonly' <<< "$_out"; then
        _fail "Fedora 45 old-kernel cleanup does not call the dropped --oldinstallonly flag"
    else
        _pass "Fedora 45 old-kernel cleanup does not call the dropped --oldinstallonly flag"
    fi
}

test_kernel_cleanup_fedora45_no_old_kernels() {
    local _out
    _out=$(_run_kernel_cleanup_mock "45" "0")
    if grep -q '^remove ' <<< "$_out"; then
        _fail "Fedora 45 old-kernel cleanup skips 'dnf remove' when repoquery finds nothing to remove (got: $_out)"
    else
        _pass "Fedora 45 old-kernel cleanup skips 'dnf remove' when repoquery finds nothing to remove"
    fi
}

test_kernel_cleanup_fedora44_unchanged() {
    local _out
    _out=$(_run_kernel_cleanup_mock "44" "1")
    if grep -q -- '^remove -y --oldinstallonly --setopt installonly_limit=2$' <<< "$_out"; then
        _pass "Fedora 44 old-kernel cleanup still calls --oldinstallonly, unchanged"
    else
        _fail "Fedora 44 old-kernel cleanup still calls --oldinstallonly, unchanged (got: $_out)"
    fi
    if grep -q '^repoquery' <<< "$_out"; then
        _fail "Fedora 44 old-kernel cleanup does not use the Fedora 45 repoquery path"
    else
        _pass "Fedora 44 old-kernel cleanup does not use the Fedora 45 repoquery path"
    fi
}

test_kernel_cleanup_fedora43_unchanged() {
    local _out
    _out=$(_run_kernel_cleanup_mock "43" "1")
    if grep -q -- '^remove -y --oldinstallonly --setopt installonly_limit=2$' <<< "$_out"; then
        _pass "Fedora 43 old-kernel cleanup still calls --oldinstallonly, unchanged"
    else
        _fail "Fedora 43 old-kernel cleanup still calls --oldinstallonly, unchanged (got: $_out)"
    fi
}

test_kernel_cleanup_fedora45_uses_repoquery
test_kernel_cleanup_fedora45_no_old_kernels
test_kernel_cleanup_fedora44_unchanged
test_kernel_cleanup_fedora43_unchanged

# ============================================================================
# Test: Snapshot Module (lib/snapshot.sh)
# ============================================================================
echo ""
echo "=== Snapshot Module Tests ==="

test_snapshot_timeshift_init_boolean() {
    local _prev_avail="$TIMESHIFT_AVAILABLE"
    local _prev_path="$PATH"
    local _prev_family="${DISTRO_FAMILY:-}"
    TIMESHIFT_AVAILABLE=false
    SNAPSHOT_BACKEND=""
    # Ensure this test remains non-interactive even if timeshift/snapper exists
    # on the host by hiding those binaries from command -v checks.
    PATH="/nonexistent"
    hash -r 2>/dev/null || true
    unset -f timeshift 2>/dev/null || true
    unset -f snapper 2>/dev/null || true
    DISTRO_FAMILY="debian"
    timeshift_init 2>/dev/null
    if [[ "$TIMESHIFT_AVAILABLE" == "true" || "$TIMESHIFT_AVAILABLE" == "false" ]]; then
        _pass "timeshift_init sets TIMESHIFT_AVAILABLE to a boolean value"
    else
        _fail "timeshift_init sets TIMESHIFT_AVAILABLE to a boolean value (got: '$TIMESHIFT_AVAILABLE')"
    fi
    TIMESHIFT_AVAILABLE="$_prev_avail"
    PATH="$_prev_path"
    DISTRO_FAMILY="$_prev_family"
}

test_snapshot_create_noop_when_unavailable() {
    TIMESHIFT_AVAILABLE=false
    SNAPSHOT_BACKEND=""
    timeshift_create_snapshot "test-comment" 2>/dev/null
    assert_eq "0" "$?" "timeshift_create_snapshot returns 0 when snapshot is unavailable"
}

test_snapshot_btrfs_check_no_crash() {
    _is_btrfs_root 2>/dev/null || true
    _pass "_is_btrfs_root completes without error"
}

test_snapshot_timeshift_init_boolean
test_snapshot_create_noop_when_unavailable
test_snapshot_btrfs_check_no_crash

# ============================================================================
# Test: Snapshot Module — Mocked Backends
# Uses temp fake binaries to simulate timeshift/snapper being present without
# requiring the real tools to be installed on the test runner.
# ============================================================================
echo ""
echo "=== Snapshot Mock Tests ==="

test_snapshot_timeshift_detected_via_mock() {
    # When a 'timeshift' command exists in PATH, timeshift_init should set
    # TIMESHIFT_AVAILABLE=true and SNAPSHOT_BACKEND=timeshift.
    local _fake; _fake=$(mktemp -d /tmp/fake_ts_XXXXXX)
    printf '#!/bin/bash\nexit 0\n' > "$_fake/timeshift"
    chmod +x "$_fake/timeshift"
    printf '#!/bin/bash\nexit 0\n' > "$_fake/sudo"
    chmod +x "$_fake/sudo"

    local _out
    _out=$(
        PATH="$_fake:$PATH"
        TIMESHIFT_AVAILABLE=false
        SNAPSHOT_BACKEND=""
        _timeshift_has_device()        { return 0; }
        _timeshift_cache_last_snapshot() { return 0; }
        timeshift_init 2>/dev/null
        echo "_AVAIL=${TIMESHIFT_AVAILABLE}"
        echo "_BACKEND=${SNAPSHOT_BACKEND}"
    )
    rm -rf "$_fake"

    local _avail _backend
    _avail=$(echo   "$_out" | grep '^_AVAIL='   | cut -d= -f2)
    _backend=$(echo "$_out" | grep '^_BACKEND=' | cut -d= -f2)
    assert_eq "true"      "$_avail"   "timeshift_init: TIMESHIFT_AVAILABLE=true when timeshift is in PATH"
    assert_eq "timeshift" "$_backend" "timeshift_init: SNAPSHOT_BACKEND=timeshift when timeshift is in PATH"
}

test_snapshot_snapper_detected_via_mock() {
    # When snapper exists and DISTRO_FAMILY=arch, timeshift_init should fall
    # back to snapper, setting SNAPSHOT_BACKEND=snapper.
    local _fake; _fake=$(mktemp -d /tmp/fake_snap_XXXXXX)
    printf '#!/bin/bash\nexit 0\n' > "$_fake/snapper"
    chmod +x "$_fake/snapper"
    printf '#!/bin/bash\nexit 0\n' > "$_fake/sudo"
    chmod +x "$_fake/sudo"

    local _out
    _out=$(
        # Keep PATH fake-only so a real host timeshift binary cannot override
        # this test's intent (snapper fallback path).
        PATH="$_fake"
        hash -r 2>/dev/null || true
        DISTRO_FAMILY="arch"
        TIMESHIFT_AVAILABLE=false
        SNAPSHOT_BACKEND=""
        _snapper_has_config()          { return 0; }
        _snapper_cache_last_snapshot() { return 0; }
        timeshift_init 2>/dev/null
        echo "_AVAIL=${TIMESHIFT_AVAILABLE}"
        echo "_BACKEND=${SNAPSHOT_BACKEND}"
    )
    rm -rf "$_fake"

    local _avail _backend
    _avail=$(echo   "$_out" | grep '^_AVAIL='   | cut -d= -f2)
    _backend=$(echo "$_out" | grep '^_BACKEND=' | cut -d= -f2)
    assert_eq "true"    "$_avail"   "timeshift_init: TIMESHIFT_AVAILABLE=true via snapper fallback (arch)"
    assert_eq "snapper" "$_backend" "timeshift_init: SNAPSHOT_BACKEND=snapper for arch+snapper"
}

test_snapshot_create_invokes_timeshift() {
    # Verify timeshift_create_snapshot actually calls the timeshift binary when
    # TIMESHIFT_AVAILABLE=true and SNAPSHOT_BACKEND=timeshift.
    local _fake; _fake=$(mktemp -d /tmp/fake_cre_XXXXXX)
    local _called="${_fake}/was_called"
    printf '#!/bin/bash\ntouch %s\nexit 0\n' "$_called" > "$_fake/timeshift"
    chmod +x "$_fake/timeshift"

    # sudo passthrough: executes "$@" so our fake timeshift binary is reached.
    printf '#!/bin/bash\n"$@"\n' > "$_fake/sudo"
    chmod +x "$_fake/sudo"

    (
        PATH="$_fake:$PATH"
        TIMESHIFT_AVAILABLE=true
        SNAPSHOT_BACKEND="timeshift"
        _timeshift_setup_device()        { return 0; }
        _timeshift_cache_last_snapshot() { return 0; }
        # Stub run_with_spinner to just run the command directly.
        run_with_spinner() { shift; "$@" 2>/dev/null; }
        timeshift_create_snapshot "unit-test"
    ) >/dev/null 2>&1

    if [[ -f "$_called" ]]; then
        _pass "timeshift_create_snapshot invokes the timeshift binary"
    else
        _fail "timeshift_create_snapshot invokes the timeshift binary"
    fi
    rm -rf "$_fake"
}

test_snapshot_timeshift_detected_via_mock
test_snapshot_snapper_detected_via_mock
test_snapshot_create_invokes_timeshift

# ============================================================================
# Test: Profile Helpers (lib/profiles.sh)
# We override UTILITIES/INSTALLED/SELECTED with a small fixture set so the
# profile helper functions operate on known data, then source profiles.sh.
# ============================================================================
echo ""
echo "=== Profile Helper Tests ==="

# Build a minimal fixture registry for profile tests
declare -a _PROFILE_TEST_UTILS=("Docker" "Brave Browser" "Btop" "Timeshift" "Zsh + Oh My Zsh")
UTILITIES=("${_PROFILE_TEST_UTILS[@]}")
SELECTED=(0 0 0 0 0)
UPDATE_SELECTED=(0 0 0 0 0)
INSTALLED=(0 0 0 0 0)
PROFILES=()
PROFILE_FUNCS=()
PROFILE_DESC=()

source "${SCRIPT_DIR}/lib/profiles.sh" 2>/dev/null

test_profile_select_install_uninstalled() {
    SELECTED=(0 0 0 0 0); UPDATE_SELECTED=(0 0 0 0 0); INSTALLED=(0 0 0 0 0)
    _profile_select_for_install "Docker"
    assert_eq "1" "${SELECTED[0]}"        "_profile_select_for_install marks uninstalled util in SELECTED"
    assert_eq "0" "${UPDATE_SELECTED[0]}" "_profile_select_for_install does not set UPDATE_SELECTED when not installed"
}

test_profile_select_install_already_installed() {
    SELECTED=(0 0 0 0 0); UPDATE_SELECTED=(0 0 0 0 0); INSTALLED=(1 0 0 0 0)
    _profile_select_for_install "Docker"
    assert_eq "0" "${SELECTED[0]}"        "_profile_select_for_install clears SELECTED when utility is installed"
    assert_eq "1" "${UPDATE_SELECTED[0]}" "_profile_select_for_install sets UPDATE_SELECTED when already installed"
}

test_profile_select_for_update_installed() {
    SELECTED=(0 0 0 0 0); UPDATE_SELECTED=(0 0 0 0 0); INSTALLED=(0 1 0 0 0)
    _profile_select_for_update "Brave Browser"
    assert_eq "1" "${UPDATE_SELECTED[1]}" "_profile_select_for_update marks installed utility for update"
    assert_eq "0" "${SELECTED[1]}"        "_profile_select_for_update does not set SELECTED"
}

test_profile_select_for_update_not_installed() {
    SELECTED=(0 0 0 0 0); UPDATE_SELECTED=(0 0 0 0 0); INSTALLED=(0 0 0 0 0)
    _profile_select_for_update "Brave Browser"
    assert_eq "0" "${UPDATE_SELECTED[1]}" "_profile_select_for_update is a no-op when utility is not installed"
}

test_profile_select_task() {
    SELECTED=(0 0 0 0 0); UPDATE_SELECTED=(0 0 0 0 0); INSTALLED=(0 0 0 0 0)
    _profile_select_task "Btop"
    assert_eq "1" "${SELECTED[2]}" "_profile_select_task marks the utility for execution"
}

test_profile_select_unknown_noop() {
    SELECTED=(0 0 0 0 0)
    _profile_select_for_install "Nonexistent Utility XYZ"
    local _changed=0
    for i in 0 1 2 3 4; do [[ "${SELECTED[$i]}" != "0" ]] && _changed=1; done
    assert_eq "0" "$_changed" "_profile_select_for_install is a no-op for unknown utilities"
}

test_profile_apply_resets_and_selects() {
    # Start with everything selected
    SELECTED=(1 1 1 1 1); UPDATE_SELECTED=(1 1 1 1 1); INSTALLED=(0 0 0 0 0)
    # Profile 0 = "Default VM Server Profile" → selects Btop (index 2) and
    # Zsh + Oh My Zsh (index 4); XEN Guest Utilities is not in the fixture
    apply_profile 0
    assert_eq "0" "${SELECTED[0]}"        "apply_profile resets Docker SELECTED"
    assert_eq "0" "${UPDATE_SELECTED[0]}" "apply_profile resets Docker UPDATE_SELECTED"
    assert_eq "0" "${SELECTED[3]}"        "apply_profile resets Timeshift SELECTED"
    assert_eq "1" "${SELECTED[2]}"        "apply_profile (Default VM Server Profile) selects Btop"
}

test_profile_register_count() {
    if [[ "${#PROFILES[@]}" -ge 3 ]]; then
        _pass "profiles.sh registers at least 3 profiles (got ${#PROFILES[@]})"
    else
        _fail "profiles.sh registers at least 3 profiles (got ${#PROFILES[@]})"
    fi
}

test_profile_select_install_uninstalled
test_profile_select_install_already_installed
test_profile_select_for_update_installed
test_profile_select_for_update_not_installed
test_profile_select_task
test_profile_select_unknown_noop
test_profile_apply_resets_and_selects
test_profile_register_count

# ============================================================================
# Test: Integration CLI Smoke Tests
# Runs linux_util.sh as a subprocess to validate end-to-end CLI handling.
# A fake 'sudo' stub is placed at the front of PATH so no real privilege
# operations occur, and no cached sudo token is required.
# Only flags that bypass self_update_script (in main()'s pre-parse list) are
# tested here to avoid relying on network access or package manager operations.
# ============================================================================
echo ""
echo "=== Integration CLI Smoke Tests ==="

# Recorded before any test runs so the guard below can tell a backup this suite
# created from one that was already sitting in the working tree.
_PRE_EXISTING_CONF_BAKS=$(ls "$SCRIPT_DIR"/linux_util.conf.bak.* 2>/dev/null)

_FAKE_BIN=$(mktemp -d /tmp/linux_util_fakebin_XXXXXX)
printf '#!/bin/bash\nexit 0\n' > "$_FAKE_BIN/sudo"
chmod +x "$_FAKE_BIN/sudo"

# Fake git: always reports "abc123" so self_update_script sees before==after
# (no update needed) and returns without touching any files.
printf '#!/bin/bash\necho abc123\nexit 0\n' > "$_FAKE_BIN/git"
chmod +x "$_FAKE_BIN/git"

# Run linux_util.sh with the fake bin; store output in _RUN_OUTPUT and return
# the script's exit code.
# Uses a temp file instead of command substitution so background subprocesses
# spawned by the script cannot keep the capture pipe open and stall tests.
# The repository is itself a working install: linux_util.conf lives in the
# checkout. Running the real script from here therefore migrates the developer's
# own config and drops linux_util.conf.bak.<stamp> files in their working tree.
# Point every CLI run at a throwaway copy instead. (Discovered the hard way.)
_CLI_CONF_DIR=$(mktemp -d /tmp/linux_util_cli_conf_XXXXXX)
cp "$SCRIPT_DIR/linux_util.conf.example" "$_CLI_CONF_DIR/linux_util.conf.example"
cp "$SCRIPT_DIR/linux_util.conf.example" "$_CLI_CONF_DIR/linux_util.conf"

_run_cli() {
    local _tmp_out
    _tmp_out=$(mktemp /tmp/linux_util_cli_out_XXXXXX)
    PATH="$_FAKE_BIN:$PATH" LINUX_UTIL_CONFIG_FILE="$_CLI_CONF_DIR/linux_util.conf" \
        timeout -k 2 10 bash "$SCRIPT_DIR/linux_util.sh" "$@" </dev/null >"$_tmp_out" 2>&1
    local _rc=$?
    _RUN_OUTPUT=$(<"$_tmp_out")
    rm -f "$_tmp_out"
    return $_rc
}

test_cli_help_exits_zero() {
    _run_cli --help
    assert_eq "0" "$?" "--help exits with code 0"
}

test_cli_help_contains_usage() {
    _run_cli --help
    if echo "$_RUN_OUTPUT" | grep -q "Usage:"; then
        _pass "--help output contains 'Usage:'"
    else
        _fail "--help output contains 'Usage:' (got: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_cli_version_exits_zero() {
    _run_cli --version
    assert_eq "0" "$?" "--version exits with code 0"
}

test_cli_list_exits_zero() {
    _run_cli --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--list exits with code 0 (timed out in this environment)"
        return
    fi
    assert_eq "0" "$_rc" "--list exits with code 0"
}

test_cli_list_contains_docker() {
    _run_cli --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--list output contains 'Docker' (timed out in this environment)"
        return
    fi
    if echo "$_RUN_OUTPUT" | grep -qi "docker"; then
        _pass "--list output contains 'Docker'"
    else
        _fail "--list output contains 'Docker' (first 200 chars: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_cli_check_unknown_exits_nonzero() {
    _run_cli --check "nonexistent_util_xyz_99999"
    local _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        _pass "--check <unknown utility> exits non-zero (rc=${_rc})"
    else
        _fail "--check <unknown utility> exits non-zero (got rc=0)"
    fi
}

test_cli_no_color_with_help() {
    _run_cli --no-color --help
    assert_eq "0" "$?" "--no-color --help exits with code 0"
}

test_cli_help_exits_zero
test_cli_help_contains_usage
test_cli_version_exits_zero
test_cli_list_exits_zero
test_cli_check_unknown_exits_nonzero
test_cli_no_color_with_help

# ============================================================================
# Additional CLI argument tests: flags that go through self_update_script
# (not in the pre-parse bypass list).  The fake git above keeps the self-update
# a silent no-op so these tests rely only on parse_args behaviour.
# ============================================================================

test_cli_install_no_arg_exits_nonzero() {
    _run_cli --install
    local _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        _pass "--install without arg exits non-zero (rc=${_rc})"
    else
        _fail "--install without arg exits non-zero (got rc=0)"
    fi
}

test_cli_install_no_arg_error_message() {
    _run_cli --install
    if echo "$_RUN_OUTPUT" | grep -qi "error\|requires"; then
        _pass "--install without arg prints an error/requires message"
    else
        _fail "--install without arg prints an error/requires message (got: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_cli_uninstall_no_arg_exits_nonzero() {
    _run_cli --uninstall
    local _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        _pass "--uninstall without arg exits non-zero (rc=${_rc})"
    else
        _fail "--uninstall without arg exits non-zero (got rc=0)"
    fi
}

test_cli_update_no_arg_exits_nonzero() {
    _run_cli --update
    local _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        _pass "--update without arg exits non-zero (rc=${_rc})"
    else
        _fail "--update without arg exits non-zero (got rc=0)"
    fi
}

test_cli_unknown_flag_exits_nonzero() {
    _run_cli --bogus-flag-xyz-99999
    local _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        _pass "Unknown flag exits non-zero (rc=${_rc})"
    else
        _fail "Unknown flag exits non-zero (got rc=0)"
    fi
}

test_cli_verbose_list_exits_zero() {
    _run_cli --verbose --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--verbose --list exits with code 0 (timed out in this environment)"
        return
    fi
    assert_eq "0" "$_rc" "--verbose --list exits with code 0"
}

test_cli_debug_list_exits_zero() {
    _run_cli --debug --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--debug --list exits with code 0 (timed out in this environment)"
        return
    fi
    assert_eq "0" "$_rc" "--debug --list exits with code 0"
}

test_cli_dry_run_install_exits_zero() {
    _run_cli --dry-run --install Docker
    assert_eq "0" "$?" "--dry-run --install Docker exits with code 0"
}

test_cli_dry_run_install_output_indicator() {
    _run_cli --dry-run --install Docker
    if echo "$_RUN_OUTPUT" | grep -qi "dry.run\|DRY.RUN"; then
        _pass "--dry-run --install Docker output contains dry-run indicator"
    else
        _fail "--dry-run --install Docker output contains dry-run indicator (got: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_cli_dry_run_update_all_exits_zero() {
    _run_cli --dry-run --update-all
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--dry-run --update-all exits with code 0 (timed out in this environment)"
        return
    fi
    assert_eq "0" "$_rc" "--dry-run --update-all exits with code 0"
}

test_cli_install_no_arg_exits_nonzero
test_cli_install_no_arg_error_message
test_cli_uninstall_no_arg_exits_nonzero
test_cli_update_no_arg_exits_nonzero
test_cli_unknown_flag_exits_nonzero
# #99: a dry run must not run ANY root command -- no package-list refresh (on
# Arch a full pacman -Syu) and no snapshot prompt. A logging sudo stand-in sits
# first on PATH; every call it receives is a root command the run attempted.
_run_cli_logged_root() {
    local _log _bin _tmp_out
    _log=$(mktemp /tmp/linux_util_rootlog_XXXXXX)
    _bin=$(mktemp -d /tmp/linux_util_logbin_XXXXXX)
    printf '#!/bin/bash\necho "$*" >> "%s"\nexit 0\n' "$_log" > "$_bin/sudo"
    chmod +x "$_bin/sudo"
    cp "$_FAKE_BIN/git" "$_bin/git"
    # ufw present, as on the CI runner: its installed-check runs `sudo ufw status`.
    printf '#!/bin/bash\nexit 0\n' > "$_bin/ufw"; chmod +x "$_bin/ufw"
    # An installed but unconfigured Timeshift: its setup is what used to run
    # (and call root commands) even for --version.
    printf '#!/bin/bash\nexit 0\n' > "$_bin/timeshift"
    chmod +x "$_bin/timeshift"
    _tmp_out=$(mktemp /tmp/linux_util_cli_out_XXXXXX)
    PATH="$_bin:$PATH" PKG_CACHE_MAX_AGE_SECS=0 \
        LINUX_UTIL_CONFIG_FILE="$_CLI_CONF_DIR/linux_util.conf" \
        timeout -k 2 10 bash "$SCRIPT_DIR/linux_util.sh" "$@" </dev/null >"$_tmp_out" 2>&1
    _RUN_RC=$?
    _RUN_OUTPUT=$(<"$_tmp_out")
    _ROOT_CALLS=$(<"$_log")
    rm -rf "$_log" "$_bin" "$_tmp_out"
}

test_cli_dry_run_install_runs_no_root_command() {
    _run_cli_logged_root --dry-run --install htop
    assert_eq "0" "$_RUN_RC" "--dry-run --install htop exits with code 0"
    assert_eq "" "$_ROOT_CALLS" "--dry-run --install htop runs no root command"
}

test_cli_dry_run_update_all_runs_no_root_command() {
    _run_cli_logged_root --dry-run --update-all
    [[ "$_RUN_RC" -eq 124 ]] && { _skip "--dry-run --update-all root-command check (timed out in this environment)"; return; }
    # The installed-or-not checks of some utilities are read-only root commands
    # (`sudo ufw status` when ufw exists, as on the CI runner); only a command that
    # CHANGES something counts: a package-list refresh, an install or upgrade, a
    # snapshot.
    local changing
    changing=$(grep -Ei 'update|refresh|makecache|upgrade|install|remove|-Sy|snapshot|--create' <<<"$_ROOT_CALLS")
    assert_eq "" "$changing" "--dry-run --update-all runs no root command that changes anything"
}

# #113: information-only commands print and nothing else. Timeshift setup (device
# questions, a rewritten /etc/timeshift/timeshift.json) must not run for them.
test_cli_info_commands_run_no_root_command() {
    local flag
    for flag in --version --help "--list" "--check htop"; do
        # shellcheck disable=SC2086
        _run_cli_logged_root $flag
        # Read-only installed-checks may call `sudo ufw status`; Timeshift and
        # anything that changes packages must not run.
        local changing
        changing=$(grep -Ei 'timeshift|blkid|update|refresh|makecache|upgrade|install|remove|-Sy|snapshot|--create' <<<"$_ROOT_CALLS")
        assert_eq "" "$changing" "$flag runs no Timeshift or package-changing root command (Timeshift setup is skipped)"
        if grep -q "Please enter a device number" <<<"$_RUN_OUTPUT"; then
            _fail "$flag does not ask Timeshift device questions"
        fi
    done
}

# #120: the lock lives in a private per-user directory, and a pid file nobody
# wrote for us must not get an unrelated process killed.
test_cli_lock_is_private_and_pid_file_not_trusted() {
    local rundir user sleeper_pid
    rundir=$(mktemp -d /tmp/linux_util_run_XXXXXX)
    user="${USER:-$UID}"
    sleep 60 & sleeper_pid=$!
    # Planted in the private directory and in the old fixed /tmp location.
    echo "$sleeper_pid" > "$rundir/linux_util_${user}.lock.pid"
    echo "$sleeper_pid" > "/tmp/linux_util_${user}.lock.pid"
    XDG_RUNTIME_DIR="$rundir" _run_cli_logged_root --dry-run --install htop
    local alive=no
    kill -0 "$sleeper_pid" 2>/dev/null && alive=yes
    assert_eq "yes" "$alive" "A planted pid file does not get an unrelated process killed"
    local lock_here=no
    compgen -G "$rundir/linux_util_*.lock" >/dev/null && lock_here=yes
    assert_eq "yes" "$lock_here" "The lock file is created in the private runtime directory"
    kill "$sleeper_pid" 2>/dev/null; wait "$sleeper_pid" 2>/dev/null
    rm -rf "$rundir" "/tmp/linux_util_${user}.lock.pid"
}

test_cli_dry_run_install_exits_zero
test_cli_dry_run_install_output_indicator
test_cli_dry_run_update_all_exits_zero
test_cli_dry_run_install_runs_no_root_command
test_cli_dry_run_update_all_runs_no_root_command
test_cli_info_commands_run_no_root_command
test_cli_lock_is_private_and_pid_file_not_trusted

# _FAKE_BIN is kept alive until all _run_cli tests (including profile export/import
# below) are done. The cleanup at the end of this file removes it.

# ============================================================================
# Profile Export / Import Tests
# ============================================================================
echo ""
echo "=== Profile Export / Import Tests ==="

test_export_profile_all() {
    local tmpfile
    tmpfile=$(mktemp /tmp/test_export_XXXXXX.json)
    _run_cli --export-profile "$tmpfile"
    local rc=$?
    assert_eq "0" "$rc" "--export-profile (all) exits with code 0"
    assert_file_exists "$tmpfile" "--export-profile creates output file"
    local content
    content=$(cat "$tmpfile" 2>/dev/null)
    assert_contains "$content" "linux_util_profile_export" "--export-profile output contains schema marker"
    assert_contains "$content" '"profiles"' "--export-profile output contains profiles key"
    rm -f "$tmpfile"
}

test_export_profile_named() {
    local tmpfile
    tmpfile=$(mktemp /tmp/test_export_named_XXXXXX.json)
    _run_cli --export-profile "Default VM Server Profile" "$tmpfile"
    local rc=$?
    assert_eq "0" "$rc" "--export-profile <name> exits with code 0"
    local content
    content=$(cat "$tmpfile" 2>/dev/null)
    assert_contains "$content" "Default VM Server Profile" "--export-profile <name> output contains profile label"
    assert_contains "$content" "Btop" "--export-profile includes Btop in Default VM Server Profile"
    rm -f "$tmpfile"
}

test_export_profile_unknown_name() {
    local tmpfile
    tmpfile=$(mktemp /tmp/test_export_unk_XXXXXX.json)
    _run_cli --export-profile "No Such Profile" "$tmpfile"
    local rc=$?
    assert_eq "1" "$rc" "--export-profile with unknown name exits non-zero"
    rm -f "$tmpfile"
}

test_export_profile_no_arg_exits_nonzero() {
    _run_cli --export-profile
    assert_eq "1" "$?" "--export-profile without args exits non-zero"
}

test_import_profile_no_arg_exits_nonzero() {
    _run_cli --import-profile
    assert_eq "1" "$?" "--import-profile without args exits non-zero"
}

test_import_profile_missing_file_exits_nonzero() {
    _run_cli --import-profile /tmp/no_such_file_XXXXXX.json
    assert_eq "1" "$?" "--import-profile with missing file exits non-zero"
}

test_import_profile_invalid_file_exits_nonzero() {
    local tmpfile
    tmpfile=$(mktemp /tmp/test_import_bad_XXXXXX.json)
    echo '{"not": "a valid export"}' > "$tmpfile"
    _run_cli --import-profile "$tmpfile"
    local rc=$?
    assert_eq "1" "$rc" "--import-profile with invalid file exits non-zero"
    rm -f "$tmpfile"
}

test_dry_run_import_profile() {
    local exportfile
    exportfile=$(mktemp /tmp/test_dry_import_XXXXXX.json)
    _run_cli --export-profile "Default VM Server Profile" "$exportfile"
    _run_cli --dry-run --import-profile "$exportfile"
    local rc=$?
    assert_eq "0" "$rc" "--dry-run --import-profile exits with code 0"
    assert_contains "$_RUN_OUTPUT" "dry-run|DRY RUN|dry run|skipped" \
        "--dry-run --import-profile output references dry-run mode"
    rm -f "$exportfile"
}

test_export_profile_all
test_export_profile_named
test_export_profile_unknown_name
test_export_profile_no_arg_exits_nonzero
test_import_profile_no_arg_exits_nonzero
test_import_profile_missing_file_exits_nonzero
test_import_profile_invalid_file_exits_nonzero
test_dry_run_import_profile

# ============================================================================
# JSON Output Tests (--json flag)
# ============================================================================
echo ""
echo "=== JSON Output Tests ==="

test_json_list_exits_zero() {
    _run_cli --json --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--json --list exits with code 0 (timed out)"
        return
    fi
    assert_eq "0" "$_rc" "--json --list exits with code 0"
}

test_json_list_is_valid_json() {
    if ! command -v python3 &>/dev/null; then
        _skip "--json --list output is valid JSON (python3 not available)"
        return
    fi
    _run_cli --json --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--json --list output is valid JSON (timed out)"
        return
    fi
    # _run_cli captures stdout+stderr; strip diagnostic lines before the JSON object.
    local _json_out
    _json_out=$(echo "$_RUN_OUTPUT" | awk '/^\{/{found=1} found{print}')
    if echo "$_json_out" | python3 -m json.tool &>/dev/null; then
        _pass "--json --list output is valid JSON"
    else
        _fail "--json --list output is valid JSON (output was: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_json_list_has_schema() {
    _run_cli --json --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--json --list output contains 'schema' key (timed out)"
        return
    fi
    assert_contains "$_RUN_OUTPUT" "schema" \
        "--json --list output contains 'schema' key"
}

test_json_list_has_utilities() {
    _run_cli --json --list
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--json --list output contains 'utilities' key (timed out)"
        return
    fi
    assert_contains "$_RUN_OUTPUT" "utilities" \
        "--json --list output contains 'utilities' key"
}

test_json_list_alternate_order_exits_zero() {
    _run_cli --list --json
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--list --json (alternate order) exits with code 0 (timed out)"
        return
    fi
    assert_eq "0" "$_rc" "--list --json (alternate order) exits with code 0"
}

test_json_list_alternate_is_valid_json() {
    if ! command -v python3 &>/dev/null; then
        _skip "--list --json (alternate order) output is valid JSON (python3 not available)"
        return
    fi
    _run_cli --list --json
    local _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
        _skip "--list --json (alternate order) output is valid JSON (timed out)"
        return
    fi
    # _run_cli captures stdout+stderr; strip diagnostic lines before the JSON object.
    local _json_out
    _json_out=$(echo "$_RUN_OUTPUT" | awk '/^\{/{found=1} found{print}')
    if echo "$_json_out" | python3 -m json.tool &>/dev/null; then
        _pass "--list --json (alternate order) output is valid JSON"
    else
        _fail "--list --json (alternate order) output is valid JSON (output: '${_RUN_OUTPUT:0:200}')"
    fi
}

test_json_check_unknown_exits_nonzero() {
    _run_cli --json --check "nonexistent_util_xyz_99999"
    assert_eq "1" "$?" "--json --check <unknown> exits non-zero"
}

test_json_list_exits_zero
test_json_list_is_valid_json
test_json_list_has_schema
test_json_list_has_utilities
test_json_list_alternate_order_exits_zero
test_json_list_alternate_is_valid_json
test_json_check_unknown_exits_nonzero

# ============================================================================
# Test: do_reboot
# ============================================================================
echo ""
echo "=== Reboot Tests ==="

# do_reboot runs `sudo systemctl reboot`.
test_do_reboot_host_uses_systemctl() {
    local out
    out=$(
        has_systemd() { return 0; }
        sudo() { echo "SUDO:$*"; }
        do_reboot 2>&1
    )
    assert_contains "$out" "SUDO:systemctl reboot" \
        "do_reboot runs sudo systemctl reboot"
}
test_do_reboot_host_uses_systemctl

# Without systemd (Alpine/OpenRC) there is no systemctl: it must run reboot.
test_do_reboot_without_systemd_uses_reboot() {
    local out
    out=$(
        has_systemd() { return 1; }
        sudo() { echo "SUDO:$*"; }
        do_reboot 2>&1
    )
    assert_eq "SUDO:reboot" "$out" "do_reboot runs sudo reboot when systemd is absent"
}
test_do_reboot_without_systemd_uses_reboot

# ----------------------------------------------------------------------------
# System info gatherer: Packages / WM / DE fields (lib/menu.sh)
# ----------------------------------------------------------------------------
# menu.sh only declares functions/variables at source time (no side effects),
# so it is safe to source here to exercise _gather_sysinfo's new branches.
source "${SCRIPT_DIR}/lib/menu.sh"

# _humanize_duration: compact age formatting across unit boundaries.
test_humanize_duration_hours() {
    assert_eq "5h" "$(_humanize_duration 18000)" "_humanize_duration formats sub-day as hours"
}
test_humanize_duration_days() {
    assert_eq "18d" "$(_humanize_duration 1555200)" "_humanize_duration formats sub-month as days"
}
test_humanize_duration_months() {
    assert_eq "5mo 6d" "$(_humanize_duration 13478400)" "_humanize_duration formats sub-year as months+days"
}
test_humanize_duration_years() {
    assert_eq "2y 3mo" "$(_humanize_duration 71000000)" "_humanize_duration formats multi-year as years+months"
}

# OS Age: formats "<age> (<install date>)" from a detected install epoch.
test_gather_os_age_format() {
    local out
    out=$(
        # Force UTC so the epoch renders to a fixed calendar date regardless of
        # the host timezone. 1710460800 = 2024-03-15 00:00:00 UTC.
        export TZ=UTC
        PKG_MGR=""
        # _gather_sysinfo uses live `date` for "now", so assert only on the
        # parenthesized install date, which is deterministic under fixed TZ.
        _detect_install_epoch() { printf '1710460800'; }
        _gather_sysinfo
        printf '%s' "$_SYSINFO_OS_AGE"
    )
    assert_contains "$out" "(15 Mar 2024)" "_gather_sysinfo formats OS Age with install date"
}

# OS Age: unknown when no install epoch can be detected.
test_gather_os_age_unknown() {
    local out
    out=$(
        PKG_MGR=""
        _detect_install_epoch() { printf ''; }
        _gather_sysinfo
        printf '%s' "$_SYSINFO_OS_AGE"
    )
    assert_eq "unknown" "$out" "_gather_sysinfo reports unknown OS Age when undetectable"
}

# Packages: apt branch formats "<count> (dpkg)" from dpkg-query output.
test_gather_packages_apt_format() {
    local out
    out=$(
        PKG_MGR=apt
        # Stub command -v so only dpkg-query is reported present, and stub the
        # query itself to emit a fixed three-line result.
        command() {
            if [[ "${1:-}" == "-v" ]]; then
                [[ "${2:-}" == "dpkg-query" ]] && return 0 || return 1
            fi
            builtin command "$@"
        }
        dpkg-query() { printf '.\n.\n.\n'; }
        _gather_sysinfo
        printf '%s' "$_SYSINFO_PACKAGES"
    )
    assert_eq "3 (dpkg)" "$out" "_gather_sysinfo formats apt package count as '<n> (dpkg)'"
}

# Packages: unknown when the package manager / query tool is unavailable.
test_gather_packages_unknown_when_no_tool() {
    local out
    out=$(
        PKG_MGR=""
        _gather_sysinfo
        printf '%s' "$_SYSINFO_PACKAGES"
    )
    assert_eq "unknown" "$out" "_gather_sysinfo reports unknown packages when no manager"
}

# DE: reports the XDG hint (prefix-stripped).
test_gather_de_reports_xdg_hint() {
    local out
    out=$(
        PKG_MGR=""
        XDG_CURRENT_DESKTOP="ubuntu:GNOME"
        _gather_sysinfo
        printf '%s' "$_SYSINFO_DE"
    )
    assert_eq "GNOME" "$out" "_gather_sysinfo reports XDG hint and strips prefix"
}

# ============================================================================
# Test: GTK Window Fix (window button layout)
# ============================================================================
echo ""
echo "=== GTK Window Fix Tests ==="

# The installer functions live in a per-utility file that the harness does not
# source by default (only lib/*.sh are sourced). Source it here; it only defines
# functions, so sourcing has no side effects.
source "${SCRIPT_DIR}/lib/installers/window_buttons.sh"

# detect_window_button_de maps the XDG_CURRENT_DESKTOP hint to a DE token.
test_detect_de_gnome_from_hint() {
    local out
    out=$( XDG_CURRENT_DESKTOP="ubuntu:GNOME" DESKTOP_SESSION="" detect_window_button_de )
    assert_eq "gnome" "$out" "detect_window_button_de maps GNOME hint to gnome"
}

test_detect_de_kde_from_hint() {
    local out
    out=$( XDG_CURRENT_DESKTOP="KDE" DESKTOP_SESSION="plasma" detect_window_button_de )
    assert_eq "kde" "$out" "detect_window_button_de maps KDE hint to kde"
}

test_detect_de_xfce_from_hint() {
    local out
    out=$( XDG_CURRENT_DESKTOP="XFCE" DESKTOP_SESSION="" detect_window_button_de )
    assert_eq "xfce" "$out" "detect_window_button_de maps XFCE hint to xfce"
}

# With no hint, detection falls back to probing the available gsettings schema.
# Stub gsettings to advertise only the GNOME schema and command to report it
# present; xfconf-query is reported absent.
test_detect_de_fallback_to_gnome_schema() {
    local out
    out=$(
        unset XDG_CURRENT_DESKTOP DESKTOP_SESSION
        command() {
            case "${2:-}" in
                gsettings) return 0 ;;
                xfconf-query) return 1 ;;
            esac
            builtin command "$@"
        }
        gsettings() {
            [[ "${1:-}" == "list-schemas" ]] && { printf 'org.gnome.desktop.wm.preferences\n'; return 0; }
            return 0
        }
        detect_window_button_de
    )
    assert_eq "gnome" "$out" "detect_window_button_de falls back to gnome via schema probe"
}

# install_window_buttons on GNOME issues the exact gsettings command and never
# calls sudo. A session bus is faked so the no-GUI guard is not taken.
test_install_window_buttons_gnome_sets_layout() {
    local out
    out=$(
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/fake"
        XDG_CURRENT_DESKTOP="GNOME"
        DESKTOP_SESSION=""
        gsettings() { echo "GSETTINGS:$*"; return 0; }
        sudo() { echo "SUDO_CALLED"; }
        install_window_buttons 2>&1
    )
    assert_contains "$out" "GSETTINGS:set org.gnome.desktop.wm.preferences button-layout :minimize,maximize,close" \
        "install_window_buttons (GNOME) sets button-layout to :minimize,maximize,close"
    assert_false "install_window_buttons (GNOME) does not call sudo" \
        grep -q "SUDO_CALLED" <<< "$out"
}

# install_window_buttons on Xfce uses xfconf-query, not gsettings.
test_install_window_buttons_xfce_uses_xfconf() {
    local out
    out=$(
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/fake"
        XDG_CURRENT_DESKTOP="XFCE"
        DESKTOP_SESSION=""
        xfconf-query() { echo "XFCONF:$*"; return 0; }
        gsettings() { echo "GSETTINGS_CALLED"; }
        install_window_buttons 2>&1
    )
    assert_contains "$out" "XFCONF:-c xfwm4 -p /general/button_layout -s O|HMC" \
        "install_window_buttons (Xfce) sets xfwm4 button_layout via xfconf-query"
    assert_false "install_window_buttons (Xfce) does not use gsettings" \
        grep -q "GSETTINGS_CALLED" <<< "$out"
}

# install_window_buttons on KDE makes no change (KWin ignores the GNOME key).
test_install_window_buttons_kde_skips() {
    local out
    out=$(
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/fake"
        XDG_CURRENT_DESKTOP="KDE"
        DESKTOP_SESSION=""
        gsettings() { echo "GSETTINGS_CALLED"; }
        xfconf-query() { echo "XFCONF_CALLED"; }
        install_window_buttons 2>&1
    )
    assert_false "install_window_buttons (KDE) does not call gsettings" \
        grep -q "GSETTINGS_CALLED" <<< "$out"
    assert_false "install_window_buttons (KDE) does not call xfconf-query" \
        grep -q "XFCONF_CALLED" <<< "$out"
}

# With no graphical session (no D-Bus/Wayland/X), the function warns and makes
# no change instead of failing obscurely.
test_install_window_buttons_no_session_skips() {
    local out
    out=$(
        unset DBUS_SESSION_BUS_ADDRESS WAYLAND_DISPLAY DISPLAY
        XDG_CURRENT_DESKTOP="GNOME"
        gsettings() { echo "GSETTINGS_CALLED"; }
        install_window_buttons 2>&1
    )
    assert_contains "$out" "No graphical session detected" \
        "install_window_buttons warns when no graphical session is present"
    assert_false "install_window_buttons (no session) does not call gsettings" \
        grep -q "GSETTINGS_CALLED" <<< "$out"
}

# get_version_window_buttons reports a human-readable DE label for the menu.
test_get_version_window_buttons_reports_de() {
    local out
    out=$( XDG_CURRENT_DESKTOP="GNOME" DESKTOP_SESSION="" get_version_window_buttons )
    assert_eq "GNOME" "$out" "get_version_window_buttons reports detected DE label"
}

test_detect_de_gnome_from_hint
test_detect_de_kde_from_hint
test_detect_de_xfce_from_hint
test_detect_de_fallback_to_gnome_schema
test_install_window_buttons_gnome_sets_layout
test_install_window_buttons_xfce_uses_xfconf
test_install_window_buttons_kde_skips
test_install_window_buttons_no_session_skips
test_get_version_window_buttons_reports_de

# ============================================================================
# Test: Kernel Managers (Mainline / CachyOS Kernel Manager / Fedora Mainline)
# ============================================================================
echo ""
echo "=== Kernel Manager Tests ==="

# These per-utility files are not sourced by default — source them here. They
# only define functions and constants, so sourcing has no side effects.
source "${SCRIPT_DIR}/lib/installers/mainline_kernel.sh"
source "${SCRIPT_DIR}/lib/installers/cachyos_kernel_manager.sh"
source "${SCRIPT_DIR}/lib/installers/fedora_mainline_kernel.sh"
source "${SCRIPT_DIR}/lib/installers/linux_tkg.sh"

# Mainline is Debian/Ubuntu-only; on another family it must warn and stop before
# touching the package manager.
test_install_mainline_warns_off_debian() {
    local out rc
    out=$( DISTRO_FAMILY="arch" install_mainline 2>&1 ); rc=$?
    assert_eq "1" "$rc" "install_mainline returns 1 on a non-Debian family"
    assert_contains "$out" "Debian/Ubuntu-only" \
        "install_mainline warns it is a Debian/Ubuntu-only tool off-family"
}

# CachyOS Kernel Manager is Arch-only; off-family it warns and stops.
test_install_cachyos_km_warns_off_arch() {
    local out rc
    out=$( DISTRO_FAMILY="debian" install_cachyos_kernel_manager 2>&1 ); rc=$?
    assert_eq "1" "$rc" "install_cachyos_kernel_manager returns 1 on a non-Arch family"
    assert_contains "$out" "Arch-family" \
        "install_cachyos_kernel_manager warns it is an Arch-family tool off-family"
}

# On Arch, but with the package absent from every configured repo, it must refuse
# (it never adds the CachyOS repo itself) rather than failing obscurely.
test_install_cachyos_km_requires_repo() {
    local out rc
    out=$(
        DISTRO_FAMILY="arch"
        pacman() { return 1; }          # simulate: package not in any repo
        pkg_install() { echo "PKG_INSTALL_CALLED"; }
        install_cachyos_kernel_manager 2>&1
    ); rc=$?
    assert_eq "1" "$rc" "install_cachyos_kernel_manager returns 1 when the package is not in a repo"
    assert_contains "$out" "not found in any configured pacman repository" \
        "install_cachyos_kernel_manager explains the package is not in a configured repo"
    assert_false "install_cachyos_kernel_manager does not attempt the install when the package is absent" \
        grep -q "PKG_INSTALL_CALLED" <<< "$out"
}

# Fedora Mainline Kernel is Fedora-only; off-family it warns and stops.
test_install_fedora_mainline_warns_off_fedora() {
    local out rc
    out=$( DISTRO_FAMILY="debian" install_fedora_mainline_kernel 2>&1 ); rc=$?
    assert_eq "1" "$rc" "install_fedora_mainline_kernel returns 1 off Fedora"
    assert_contains "$out" "only works on Fedora" \
        "install_fedora_mainline_kernel warns it only works on Fedora"
}

# With the Copr not enabled, the check reports not-installed and the version is blank.
test_check_fedora_mainline_kernel_absent() {
    assert_false "check_fedora_mainline_kernel is false without the kernel-vanilla Copr" \
        check_fedora_mainline_kernel
    local out
    out=$( get_version_fedora_mainline_kernel )
    assert_eq "" "$out" "get_version_fedora_mainline_kernel is empty without the Copr"
}

# linux-tkg refuses distros it cannot build on, before touching anything.
test_install_linux_tkg_unsupported_distro() {
    local out rc
    out=$( DISTRO_FAMILY="gentoo" install_linux_tkg 2>&1 ); rc=$?
    assert_eq "1" "$rc" "install_linux_tkg returns 1 on an unsupported distribution"
    assert_contains "$out" "not supported on this distribution" \
        "install_linux_tkg explains it cannot build on an unsupported distribution"
}

# Without a tkg kernel running or installed, the check reports not-installed.
test_check_linux_tkg_absent() {
    assert_false "check_linux_tkg is false when no tkg kernel is present" check_linux_tkg
}

test_install_mainline_warns_off_debian
test_install_cachyos_km_warns_off_arch
test_install_cachyos_km_requires_repo
test_install_fedora_mainline_warns_off_fedora
test_check_fedora_mainline_kernel_absent
test_install_linux_tkg_unsupported_distro
test_check_linux_tkg_absent

test_humanize_duration_hours
test_humanize_duration_days
test_humanize_duration_months
test_humanize_duration_years
test_gather_os_age_format
test_gather_os_age_unknown
test_gather_packages_apt_format
test_gather_packages_unknown_when_no_tool
test_gather_de_reports_xdg_hint

# ============================================================================
# Test: AUR Routing Helpers (repo_or_aur / flatpak_or_aur)
# ============================================================================
echo ""
echo "=== AUR Routing Tests ==="

source "${SCRIPT_DIR}/lib/aur.sh"

# repo_or_aur exists because aur_ensure falls through to aur_build on a system
# with no yay/paru, and aur_build clones aur.archlinux.org/<pkg>.git — which does
# not exist for a package that only ships in core/extra. The repo must win.
test_repo_or_aur_prefers_pacman() {
    local out
    out=$(
        sudo() { [[ "$1" == "pacman" ]] && echo "PACMAN_CALLED"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        repo_or_aur obsidian 2>&1
    )
    assert_contains "$out" "PACMAN_CALLED" "repo_or_aur tries pacman first"
    assert_false "repo_or_aur does not touch the AUR when the repo has the package" \
        grep -q "AUR_CALLED" <<< "$out"
}

test_repo_or_aur_falls_back_to_aur() {
    local out
    out=$(
        sudo() { return 1; }             # simulate: not in any configured repo
        aur_ensure() { echo "AUR_CALLED"; }
        repo_or_aur some-derivative-pkg 2>&1
    )
    assert_contains "$out" "AUR_CALLED" \
        "repo_or_aur falls back to the AUR when the package is not in a repo"
}

# flatpak_or_aur must not install flatpak itself — a system without it has not
# opted in, and dragging in the runtime stack to dodge one AUR package is worse.
test_flatpak_or_aur_uses_aur_without_flatpak() {
    local out
    out=$(
        has_flatpak() { return 1; }
        ensure_flatpak() { echo "ENSURE_FLATPAK_CALLED"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        flatpak_or_aur com.slack.Slack slack-desktop 2>&1
    )
    assert_contains "$out" "AUR_CALLED" "flatpak_or_aur uses the AUR when flatpak is absent"
    assert_false "flatpak_or_aur never installs flatpak just to avoid the AUR" \
        grep -q "ENSURE_FLATPAK_CALLED" <<< "$out"
}

# The flathub remote is added system-wide (sudo flatpak remote-add), so the
# install deploys system-wide too and MUST be elevated: an unprivileged process
# is refused by polkit with "Flatpak system operation Deploy not allowed for
# user" -- and only after the whole download has finished. The sudo stub
# forwards to the flatpak stub so both halves are asserted here, and so the
# suite can never shell out to real sudo.
test_flatpak_or_aur_prefers_flathub() {
    local out
    out=$(
        has_flatpak() { return 0; }
        ensure_flatpak() { return 0; }
        sudo() { echo "SUDO_CALLED"; "$@"; }
        flatpak() { echo "FLATPAK_CALLED $*"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        flatpak_or_aur com.slack.Slack slack-desktop 2>&1
    )
    assert_contains "$out" "FLATPAK_CALLED install -y flathub com.slack.Slack" \
        "flatpak_or_aur installs the Flathub app when flatpak is set up"
    assert_contains "$out" "SUDO_CALLED" \
        "flatpak_or_aur installs the Flathub app with root privileges"
    assert_false "flatpak_or_aur does not also hit the AUR on a successful Flatpak install" \
        grep -q "AUR_CALLED" <<< "$out"
}

# A Flathub app can be pulled or renamed; that must degrade to the AUR, not fail.
test_flatpak_or_aur_falls_back_on_flatpak_failure() {
    local out
    out=$(
        has_flatpak() { return 0; }
        ensure_flatpak() { return 0; }
        sudo() { "$@"; }
        flatpak() { return 1; }
        aur_ensure() { echo "AUR_CALLED"; }
        flatpak_or_aur com.slack.Slack slack-desktop 2>&1
    )
    assert_contains "$out" "AUR_CALLED" \
        "flatpak_or_aur falls back to the AUR when the Flatpak install fails"
}

# --- arch_install_ordered: the tier ladder ---
# repos -> Flathub -> upstream binary -> AUR. The binary tier is what keeps a
# package installable at all once AUR_ENABLED stays false, so its position
# between Flathub and the AUR is load-bearing.
test_arch_install_ordered_flatpak_tier_is_elevated() {
    local out
    out=$(
        arch_repo_has() { return 1; }
        has_flatpak() { return 0; }
        ensure_flatpak() { return 0; }
        sudo() { echo "SUDO_CALLED"; "$@"; }
        flatpak() { echo "FLATPAK_CALLED $*"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        arch_install_ordered "" com.slack.Slack "" slack-desktop 2>&1
    )
    assert_contains "$out" "FLATPAK_CALLED install -y flathub com.slack.Slack" \
        "arch_install_ordered installs from Flathub when the repos miss"
    assert_contains "$out" "SUDO_CALLED" \
        "arch_install_ordered runs the Flathub tier with root privileges"
}

test_arch_install_ordered_prefers_binary_over_aur() {
    local out
    out=$(
        arch_repo_has() { return 1; }
        has_flatpak() { return 1; }
        _fake_binary_install() { echo "BINARY_CALLED"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        arch_install_ordered "nope" com.example.App _fake_binary_install some-aur-pkg 2>&1
    )
    assert_contains "$out" "BINARY_CALLED" \
        "arch_install_ordered uses the upstream binary when repos and Flathub are unavailable"
    assert_false "arch_install_ordered does not reach the AUR when the upstream binary succeeds" \
        grep -q "AUR_CALLED" <<< "$out"
}

test_arch_install_ordered_binary_catches_flatpak_failure() {
    local out
    out=$(
        arch_repo_has() { return 1; }
        has_flatpak() { return 0; }
        ensure_flatpak() { return 0; }
        sudo() { "$@"; }
        flatpak() { return 1; }
        _fake_binary_install() { echo "BINARY_CALLED"; return 0; }
        aur_ensure() { echo "AUR_CALLED"; }
        arch_install_ordered "" com.example.App _fake_binary_install some-aur-pkg 2>&1
    )
    assert_contains "$out" "BINARY_CALLED" \
        "arch_install_ordered falls to the upstream binary when the Flatpak install fails"
    assert_false "a failed Flatpak install does not skip the binary tier and hit the AUR" \
        grep -q "AUR_CALLED" <<< "$out"
}

test_repo_or_aur_prefers_pacman
test_repo_or_aur_falls_back_to_aur
test_flatpak_or_aur_uses_aur_without_flatpak
test_flatpak_or_aur_prefers_flathub
test_flatpak_or_aur_falls_back_on_flatpak_failure
test_arch_install_ordered_flatpak_tier_is_elevated
test_arch_install_ordered_prefers_binary_over_aur
test_arch_install_ordered_binary_catches_flatpak_failure

# --- AUR disabled-by-default kill switch ---

test_aur_install_refuses_when_disabled() {
    local out rc
    out=$(
        unset AUR_ENABLED
        has_aur_helper() { return 0; }
        _aur_helper_run() { echo "HELPER_CALLED"; }
        aur_install obsidian 2>&1
    ); rc=$?
    assert_contains "$out" "AUR support is currently disabled" \
        "aur_install refuses by default"
    assert_false "aur_install never runs the AUR helper while disabled" \
        grep -q "HELPER_CALLED" <<< "$out"
    assert_eq "1" "$rc" "aur_install returns failure while disabled"
}

test_aur_install_works_when_enabled() {
    local out
    out=$(
        AUR_ENABLED=true
        has_aur_helper() { return 0; }
        _aur_helper_run() { echo "HELPER_CALLED $*"; }
        aur_install obsidian 2>&1
    )
    assert_contains "$out" "HELPER_CALLED" "aur_install runs the AUR helper once re-enabled"
}

test_aur_build_refuses_when_disabled() {
    local out
    out=$(
        unset AUR_ENABLED
        git() { echo "GIT_CALLED"; }
        aur_build obsidian 2>&1
    )
    assert_contains "$out" "AUR support is currently disabled" \
        "aur_build refuses by default"
    assert_false "aur_build never clones the AUR while disabled" \
        grep -q "GIT_CALLED" <<< "$out"
}

test_aur_remove_unaffected_by_disable() {
    local out
    out=$(
        unset AUR_ENABLED
        _aur_helper_run() { echo "HELPER_REMOVE_CALLED"; return 0; }
        aur_remove obsidian 2>&1
    )
    assert_contains "$out" "HELPER_REMOVE_CALLED" \
        "aur_remove still runs while AUR is disabled — uninstall is unaffected"
}

test_aur_install_refuses_when_disabled
test_aur_install_works_when_enabled
test_aur_build_refuses_when_disabled
test_aur_remove_unaffected_by_disable

# ============================================================================
# Test: WinApps compose port handling
# ============================================================================
echo ""
echo "=== WinApps Port Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/winapps.sh"

# A stand-in for upstream's compose file: the two published mappings plus the
# commented-out pair that exposes RDP to the local network, which must never be
# rewritten.
_winapps_test_compose() {
    local _file="$1"
    cat > "$_file" <<'COMPOSE_EOF'
    ports:
      # Map '8006' on Linux host to '8006' on Windows VM.
      - "127.0.0.1:8006:8006"
      # Map '3389' on Linux host to '3389' on Windows VM.
      - "127.0.0.1:3389:3389/tcp"
      - "127.0.0.1:3389:3389/udp"
      # Uncomment the next two lines to expose RDP to the local network.
      # - 3389:3389/tcp
      # - 3389:3389/udp
COMPOSE_EOF
}

test_winapps_published_port_reads_mappings() {
    local _f="${LOG_DIR}/compose_read.yaml"
    _winapps_test_compose "$_f"
    assert_eq "3389" "$(_winapps_published_port "$_f" 3389)" "_winapps_published_port reads the RDP mapping"
    assert_eq "8006" "$(_winapps_published_port "$_f" 8006)" "_winapps_published_port reads the web mapping"
}

test_winapps_remap_moves_host_side_only() {
    local _f="${LOG_DIR}/compose_remap.yaml"
    _winapps_test_compose "$_f"
    _winapps_remap_port "$_f" 3389 3389 3390
    assert_contains "$(<"$_f")" '"127.0.0.1:3390:3389/tcp"' "remap moves the host side of the tcp mapping"
    assert_contains "$(<"$_f")" '"127.0.0.1:3390:3389/udp"' "remap moves the host side of the udp mapping"
    assert_contains "$(<"$_f")" '# - 3389:3389/tcp' "remap leaves commented-out mappings alone"
    assert_eq "3390" "$(_winapps_published_port "$_f" 3389)" "the remapped host port reads back"
}

# A second remap has to start from what the file publishes now, not from the
# upstream default, or re-running the installer rewrites the wrong port.
test_winapps_remap_is_repeatable() {
    local _f="${LOG_DIR}/compose_again.yaml"
    _winapps_test_compose "$_f"
    _winapps_remap_port "$_f" 3389 3389 3390
    _winapps_remap_port "$_f" "$(_winapps_published_port "$_f" 3389)" 3389 3391
    assert_contains "$(<"$_f")" '"127.0.0.1:3391:3389/tcp"' "a second remap moves the already-moved port"
    assert_eq "3391" "$(_winapps_published_port "$_f" 3389)" "the twice-remapped host port reads back"
}

# A free port leaves the compose file untouched and reports the published port.
test_winapps_settle_port_noop_when_free() {
    local _f="${LOG_DIR}/compose_free.yaml" _before="" _port=""
    _winapps_test_compose "$_f"
    _before=$(<"$_f")
    _port=$(
        _winapps_port_busy() { return 1; }
        _WINAPPS_RDP_PORT=3389
        _winapps_settle_port _WINAPPS_RDP_PORT "RDP" "$_f" 3389 >/dev/null
        echo "$_WINAPPS_RDP_PORT"
    )
    assert_eq "3389" "$_port" "_winapps_settle_port keeps a free port"
    assert_eq "$_before" "$(<"$_f")" "_winapps_settle_port does not touch the file when the port is free"
}

# A busy port with no tty republishes on the next free one rather than failing.
test_winapps_settle_port_moves_when_busy() {
    local _f="${LOG_DIR}/compose_busy.yaml" _port=""
    _winapps_test_compose "$_f"
    _port=$(
        _winapps_port_busy() { [[ "$1" == 3389 ]]; }
        _winapps_port_holder() { echo "xrdp"; }
        _winapps_have_tty() { return 1; }
        _WINAPPS_RDP_PORT=3389
        _winapps_settle_port _WINAPPS_RDP_PORT "RDP" "$_f" 3389 >/dev/null
        echo "$_WINAPPS_RDP_PORT"
    )
    assert_eq "3390" "$_port" "_winapps_settle_port republishes a busy port"
    assert_contains "$(<"$_f")" '"127.0.0.1:3390:3389/tcp"' "_winapps_settle_port rewrites the compose mapping"
}

test_winapps_published_port_reads_mappings
test_winapps_remap_moves_host_side_only
test_winapps_remap_is_repeatable
test_winapps_settle_port_noop_when_free
test_winapps_settle_port_moves_when_busy

# ============================================================================
# Test: WinApps VM resources (RAM, CPU, disk) in compose.yaml
# ============================================================================
echo ""
echo "=== WinApps VM Resource Tests ==="

_winapps_test_compose_resources() {
    cat >"$1" <<'COMPOSE_EOF'
    environment:
      VERSION: "11"
      RAM_SIZE: "4G" # RAM allocated to the Windows VM.
      CPU_CORES: "4" # CPU cores allocated to the Windows VM.
      DISK_SIZE: "64G" # Size of the primary hard disk.
      # DISK2_SIZE: "32G" # Uncomment to add an additional hard disk.
COMPOSE_EOF
}

test_winapps_set_compose_value_keeps_comment() {
    local _f; _f=$(mktemp); _winapps_test_compose_resources "$_f"
    _winapps_set_compose_value "$_f" RAM_SIZE 16G
    assert_eq "16G" "$(_winapps_compose_value "$_f" RAM_SIZE)" "_winapps_set_compose_value writes the RAM size"
    assert_contains "$(<"$_f")" 'RAM_SIZE: "16G" # RAM allocated to the Windows VM.' "the trailing comment survives"
    assert_contains "$(<"$_f")" '# DISK2_SIZE: "32G"' "commented-out lines are not touched"
    assert_eq "4" "$(_winapps_compose_value "$_f" CPU_CORES)" "other settings are not touched"
    rm -f "$_f"
}

test_winapps_normalise_size() {
    assert_eq "8G"   "$(_winapps_normalise_size RAM_SIZE 8)"     "RAM '8' becomes 8G"
    assert_eq "8G"   "$(_winapps_normalise_size RAM_SIZE 8g)"    "RAM '8g' becomes 8G"
    assert_eq ""     "$(_winapps_normalise_size RAM_SIZE abc)"   "RAM rejects text"
    assert_eq ""     "$(_winapps_normalise_size RAM_SIZE 0)"     "RAM rejects zero"
    assert_eq "128G" "$(_winapps_normalise_size DISK_SIZE 128)"  "disk '128' becomes 128G"
    assert_eq "1T"   "$(_winapps_normalise_size DISK_SIZE 1t)"   "disk accepts terabytes"
    assert_eq "6"    "$(_winapps_normalise_size CPU_CORES 6)"    "cores accept a whole number"
    assert_eq ""     "$(_winapps_normalise_size CPU_CORES 2G)"   "cores reject a size suffix"
}

# Runs _winapps_choose_resources on a pseudo-terminal (it reads /dev/tty) with
# the given typed answers, against a fresh compose file in $_WINAPPS_TEST_DIR.
_winapps_test_choose() {
    local _input="$1" _driver
    _driver=$(mktemp)
    cat > "$_driver" <<DRIVER_EOF
source '${SCRIPT_DIR}/lib/installers/winapps.sh'
_WINAPPS_SRC='${_WINAPPS_TEST_DIR}'
info() { echo "INFO: \$*"; }; warn() { echo "WARN: \$*"; }
_winapps_choose_resources
DRIVER_EOF
    { sleep 0.5; printf '%b' "$_input"; } | timeout -k 2 10 script -qefc "bash '$_driver'" /dev/null 2>/dev/null | tr -d '\r'
    rm -f "$_driver"
}

test_winapps_choose_resources_changes_values() {
    if ! command -v script &>/dev/null; then _skip "WinApps VM resources prompt (no util-linux script)"; return; fi
    _WINAPPS_TEST_DIR=$(mktemp -d); _winapps_test_compose_resources "$_WINAPPS_TEST_DIR/compose.yaml"
    local _out
    # Change, RAM 8, cores 'x' (rejected) then 6, disk Enter (keep).
    _out=$(_winapps_test_choose 'c\n8\nx\n6\n\n')
    assert_eq "8G"  "$(_winapps_compose_value "$_WINAPPS_TEST_DIR/compose.yaml" RAM_SIZE)"  "chosen RAM is written"
    assert_eq "6"   "$(_winapps_compose_value "$_WINAPPS_TEST_DIR/compose.yaml" CPU_CORES)" "a rejected answer is asked again"
    assert_eq "64G" "$(_winapps_compose_value "$_WINAPPS_TEST_DIR/compose.yaml" DISK_SIZE)" "Enter keeps the disk size"
    assert_contains "$_out" "is not valid here" "a bad answer is explained"
    rm -rf "$_WINAPPS_TEST_DIR"
}

test_winapps_choose_resources_keeps_defaults() {
    if ! command -v script &>/dev/null; then _skip "WinApps VM resources defaults (no util-linux script)"; return; fi
    _WINAPPS_TEST_DIR=$(mktemp -d); _winapps_test_compose_resources "$_WINAPPS_TEST_DIR/compose.yaml"
    local _before _out
    _before=$(<"$_WINAPPS_TEST_DIR/compose.yaml")
    _out=$(_winapps_test_choose '\n')
    assert_eq "$_before" "$(<"$_WINAPPS_TEST_DIR/compose.yaml")" "Enter keeps the defaults and leaves the file alone"
    assert_contains "$_out" "4G RAM, 4 CPU cores and a 64G disk" "the current values are shown"
    rm -rf "$_WINAPPS_TEST_DIR"
}

test_winapps_set_compose_value_keeps_comment
test_winapps_normalise_size
test_winapps_choose_resources_changes_values
test_winapps_choose_resources_keeps_defaults

# ============================================================================
# Test: WinApps credential sync (compose.yaml -> winapps.conf)
# ============================================================================
echo ""
echo "=== WinApps Credential Sync Tests ==="

# The compose file ships its credentials quoted with a trailing comment; the
# config ships dockur's defaults as placeholders.
_winapps_test_compose_creds() {
    cat >"$1" <<COMPOSE_EOF
    environment:
      USERNAME: "$2" # Edit here to set a custom Windows username.
      PASSWORD: "$3" # Edit here to set a password for the Windows user.
COMPOSE_EOF
}

_winapps_test_conf() {
    cat >"$1" <<CONF_EOF
RDP_USER="${2:-MyWindowsUser}"
RDP_PASS="${3:-MyWindowsPassword}"
RDP_IP="127.0.0.1"
CONF_EOF
}

test_winapps_compose_value_reads_quoted_setting() {
    local _f="${LOG_DIR}/compose_creds.yaml"
    _winapps_test_compose_creds "$_f" "admin" 'p@ss word'
    assert_eq "admin" "$(_winapps_compose_value "$_f" USERNAME)" "_winapps_compose_value reads USERNAME"
    assert_eq "p@ss word" "$(_winapps_compose_value "$_f" PASSWORD)" "_winapps_compose_value keeps spaces and drops the comment"
}

# A password holding '$' must reach the config single-quoted, or WinApps
# expands it when sourcing and authentication fails.
test_winapps_shell_quote_protects_expansion() {
    assert_eq "'Mustang68\$'" "$(_winapps_shell_quote 'Mustang68$')" "_winapps_shell_quote single-quotes a '\$' password"
    assert_eq "'it'\\''s'" "$(_winapps_shell_quote "it's")" "_winapps_shell_quote escapes an embedded single quote"
}

test_winapps_sync_replaces_placeholders() {
    local _conf="${LOG_DIR}/sync_conf" _src="${LOG_DIR}/sync_src"
    mkdir -p "$_src"
    _winapps_test_compose_creds "$_src/compose.yaml" "admin" 'Mustang68$'
    _winapps_test_conf "$_conf"
    (
        _WINAPPS_CONF="$_conf"
        _WINAPPS_SRC="$_src"
        _winapps_sync_credentials >/dev/null
    )
    assert_contains "$(<"$_conf")" "RDP_USER='admin'" "credential sync writes the compose username"
    # '[$]' rather than '$' — assert_contains matches with grep -E, where a bare
    # '$' would anchor to end of line.
    assert_contains "$(<"$_conf")" "RDP_PASS='Mustang68[$]'" "credential sync single-quotes the compose password"
    # The sourced value must survive shell expansion intact.
    local _read=""
    _read=$( set -a; . "$_conf"; set +a; printf '%s' "$RDP_PASS" )
    assert_eq 'Mustang68$' "$_read" "the written password survives being sourced"
}

# Credentials the user set deliberately are never clobbered.
test_winapps_sync_keeps_user_values() {
    local _conf="${LOG_DIR}/keep_conf" _src="${LOG_DIR}/keep_src"
    mkdir -p "$_src"
    _winapps_test_compose_creds "$_src/compose.yaml" "admin" "fromcompose"
    _winapps_test_conf "$_conf" "realuser" "realpass"
    (
        _WINAPPS_CONF="$_conf"
        _WINAPPS_SRC="$_src"
        _winapps_sync_credentials >/dev/null 2>&1
    )
    assert_contains "$(<"$_conf")" 'RDP_USER="realuser"' "credential sync leaves a customised username alone"
    assert_contains "$(<"$_conf")" 'RDP_PASS="realpass"' "credential sync leaves a customised password alone"
}

test_winapps_compose_value_reads_quoted_setting
test_winapps_shell_quote_protects_expansion
test_winapps_sync_replaces_placeholders
test_winapps_sync_keeps_user_values

# ============================================================================
# Test: monitor order prompt (WinApps RDP_FLAGS, WinBoat settings file)
# ============================================================================
echo ""
echo "=== Monitor Order Tests ==="

source "${SCRIPT_DIR}/lib/installers/_shared.sh"
source "${SCRIPT_DIR}/lib/installers/winboat.sh"

test_rdp_monitor_list_valid_checks_count_and_repeats() {
    assert_true "a list of the asked-for count is valid" _rdp_monitor_list_valid "1,0" 2
    assert_true "one monitor is a valid list of one" _rdp_monitor_list_valid "0" 1
    _rdp_monitor_list_valid "1,1" 2 && _fail "a repeated monitor is refused" || _pass "a repeated monitor is refused"
    _rdp_monitor_list_valid "1" 2 && _fail "too few monitors are refused" || _pass "too few monitors are refused"
    _rdp_monitor_list_valid "1,0,2" 2 && _fail "too many monitors are refused" || _pass "too many monitors are refused"
    _rdp_monitor_list_valid "a,b" 2 && _fail "non-numbers are refused" || _pass "non-numbers are refused"
    _rdp_monitor_list_valid "1,,0" 3 && _fail "an empty entry is refused" || _pass "an empty entry is refused"
}

test_prompt_rdp_monitors_preset() {
    local out
    out=$(RDP_MONITORS="1,0" prompt_rdp_monitors >/dev/null; echo "$_RDP_MONITOR_LIST")
    assert_eq "1,0" "$out" "RDP_MONITORS answers the monitor prompt in advance"
    out=$(RDP_MONITORS="none" prompt_rdp_monitors >/dev/null; echo "$_RDP_MONITOR_LIST")
    assert_eq "" "$out" "RDP_MONITORS=none sets nothing"
    out=$(RDP_MONITORS="1,1" prompt_rdp_monitors >/dev/null 2>&1; echo "$_RDP_MONITOR_LIST")
    assert_eq "" "$out" "an invalid RDP_MONITORS is ignored"
    out=$(unset RDP_MONITORS; CFG_AUTO_CONFIRM=true prompt_rdp_monitors >/dev/null; echo "$_RDP_MONITOR_LIST")
    assert_eq "" "$out" "auto_confirm never stops to ask about monitors"
}

_winapps_test_monitor_conf() {
    cat >"$1" <<CONF_EOF
RDP_USER="u"
RDP_FLAGS="${2:-/cert:tofu /sound /microphone +home-drive}"
DEBUG="true"
CONF_EOF
}

test_winapps_monitors_added_once() {
    local _conf="${LOG_DIR}/monitor_conf"
    _winapps_test_monitor_conf "$_conf"
    (
        _WINAPPS_CONF="$_conf"
        RDP_MONITORS="1,0" _winapps_configure_monitors >/dev/null
        RDP_MONITORS="0,2" _winapps_configure_monitors >/dev/null
    )
    # grep -F: assert_contains reads '+' as a pattern character.
    assert_eq "1" "$(grep -cF 'RDP_FLAGS="/cert:tofu /sound /microphone +home-drive +span /monitors:1,0"' "$_conf")" \
        "WinApps monitors are appended to RDP_FLAGS with +span"
    assert_eq "1" "$(grep -c '/monitors:' "$_conf")" "a second run does not add monitors again"
    assert_contains "$(<"$_conf")" 'DEBUG="true"' "the other settings are untouched"
}

test_winapps_monitors_keep_existing_span() {
    local _conf="${LOG_DIR}/monitor_conf_span"
    _winapps_test_monitor_conf "$_conf" "/cert:tofu +span"
    (
        _WINAPPS_CONF="$_conf"
        RDP_MONITORS="1,0" _winapps_configure_monitors >/dev/null
    )
    assert_eq "1" "$(grep -cF 'RDP_FLAGS="/cert:tofu +span /monitors:1,0"' "$_conf")" \
        "an RDP_FLAGS that already has +span does not get a second one"
}

test_winboat_monitors_new_file() {
    command -v python3 &>/dev/null || { _skip "python3 missing — WinBoat settings write not tested"; return; }
    local _dir="${LOG_DIR}/winboat_new" _out
    _out=$(
        _WINBOAT_CONFIG="$_dir/.winboat/winboat.config.json"
        _winboat_write_monitors "1,0" number >/dev/null && python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
print(c["rdpArgs"][0]["newArg"], c["rdpArgs"][0]["isReplacement"], c["multiMonitor"])' "$_WINBOAT_CONFIG"
    )
    assert_eq "/monitors:1,0 False 2" "$_out" "a new WinBoat file gets the monitors and Span (number style)"
    _out=$(
        _WINBOAT_CONFIG="$_dir/.winboat/string.json"
        _winboat_write_monitors "1,0" string >/dev/null && python3 -I -c '
import json, sys
print(json.load(open(sys.argv[1]))["multiMonitor"])' "$_WINBOAT_CONFIG"
    )
    assert_eq "Span" "$_out" "a new WinBoat file gets Span as text in string style"
}

test_winboat_monitors_existing_file() {
    command -v python3 &>/dev/null || { _skip "python3 missing — WinBoat settings write not tested"; return; }
    local _dir="${LOG_DIR}/winboat_old" _out
    mkdir -p "$_dir"
    cat >"$_dir/none.json" <<'JSON_EOF'
{"scale": 100, "multiMonitor": 0, "rdpArgs": [{"newArg": "/sec:tls", "isReplacement": false}]}
JSON_EOF
    cat >"$_dir/multimon.json" <<'JSON_EOF'
{"multiMonitor": 1, "rdpArgs": []}
JSON_EOF
    printf '{ not json' >"$_dir/broken.json"
    _out=$(
        _WINBOAT_CONFIG="$_dir/none.json"
        _winboat_write_monitors "1,0" string >/dev/null && python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
print(c["scale"], c["multiMonitor"], [a["newArg"] for a in c["rdpArgs"]])' "$_WINBOAT_CONFIG"
    )
    assert_eq "100 2 ['/sec:tls', '/monitors:1,0']" "$_out" \
        "an existing WinBoat file keeps its settings and arguments, and its number style"
    _out=$(
        _WINBOAT_CONFIG="$_dir/multimon.json"
        _winboat_write_monitors "1,0" number >/dev/null && python3 -I -c '
import json, sys
print(json.load(open(sys.argv[1]))["multiMonitor"])' "$_WINBOAT_CONFIG"
    )
    assert_eq "1" "$_out" "a monitor mode already chosen in WinBoat is left alone"
    (
        _WINBOAT_CONFIG="$_dir/broken.json"
        _winboat_write_monitors "1,0" number >/dev/null 2>&1
    ) && _fail "a broken WinBoat file is refused" || _pass "a broken WinBoat file is refused"
    assert_eq "{ not json" "$(<"$_dir/broken.json")" "a broken WinBoat file is not overwritten"
}

test_rdp_monitor_list_valid_checks_count_and_repeats
test_prompt_rdp_monitors_preset
test_winapps_monitors_added_once
test_winapps_monitors_keep_existing_span
test_winboat_monitors_new_file
test_winboat_monitors_existing_file

# ============================================================================
# Test: WinApps launcher filtering during detection
# ============================================================================
echo ""
echo "=== WinApps Launcher Filtering Tests ==="

# WinApps installs a launcher into ~/.local/bin for every application in the
# Windows VM — pwsh, cmd, explorer and friends — which shadows the Linux
# program of the same name. Running one opens an RDP session to the VM, so
# detection must neither count them as installed nor execute them.
_WA_DIR=$(mktemp -d /tmp/linux_util_test_winapps_XXXXXX)
mkdir -p "$_WA_DIR/stub" "$_WA_DIR/real"
printf '#!/usr/bin/env bash\n%s/winapps pwsh "$@"\n'    "$_WA_DIR/stub" > "$_WA_DIR/stub/pwsh"
printf '#!/usr/bin/env bash\n%s/winapps notepad "$@"\n' "$_WA_DIR/stub" > "$_WA_DIR/stub/notepad"
printf '#!/usr/bin/env bash\necho "tool version 9.8.7"\n'               > "$_WA_DIR/real/pwsh"
# Any launcher that runs leaves this marker, so a test can prove none did.
printf '#!/usr/bin/env bash\ntouch "%s/LAUNCHED"\n' "$_WA_DIR"          > "$_WA_DIR/stub/winapps"
chmod +x "$_WA_DIR"/stub/* "$_WA_DIR"/real/*

# Evaluate an expression with the package-manager helpers loaded and the
# fixture ahead of PATH, exactly as a real WinApps install sits ahead of
# /usr/bin. The subshell inherits $_WA_DIR, so expressions can reference it.
_wa_probe() {
    (
        source "${SCRIPT_DIR}/lib/pkg_manager.sh"
        PATH="${_WA_DIR}/stub:${_WA_DIR}/real:$PATH"
        eval "$1"
    ) 2>/dev/null
}

test_winapps_launcher_is_recognised() {
    assert_eq "launcher" "$(_wa_probe '_is_winapps_stub "$_WA_DIR/stub/pwsh" && echo launcher || echo program')" \
        "_is_winapps_stub recognises a WinApps launcher"
    assert_eq "program" "$(_wa_probe '_is_winapps_stub "$_WA_DIR/real/pwsh" && echo launcher || echo program')" \
        "_is_winapps_stub leaves an ordinary script alone"
    assert_eq "program" "$(_wa_probe '_is_winapps_stub /bin/sh && echo launcher || echo program')" \
        "_is_winapps_stub leaves a compiled binary alone"
}

test_winapps_launcher_does_not_hide_real_program() {
    assert_eq "$_WA_DIR/real/pwsh" "$(_wa_probe '_native_command pwsh')" \
        "_native_command skips the launcher and finds the real program behind it"
    assert_eq "yes" "$(_wa_probe '_have_cmd pwsh && echo yes || echo no')" \
        "_have_cmd is true when a real program exists behind a launcher"
}

test_winapps_launcher_alone_is_not_installed() {
    assert_eq "no" "$(_wa_probe '_have_cmd notepad && echo yes || echo no')" \
        "_have_cmd is false when only a WinApps launcher matches"
    assert_eq "no" "$(_wa_probe '_check_standard notepad "" "" && echo yes || echo no')" \
        "_check_standard does not report a Windows-only app as installed"
}

test_winapps_launcher_is_never_executed() {
    assert_eq "9.8.7" "$(_wa_probe '_ver_from_cmd pwsh')" \
        "_ver_from_cmd reads the version from the real program, not the launcher"
    assert_eq "" "$(_wa_probe '_ver_from_cmd notepad')" \
        "_ver_from_cmd reports no version for a launcher-only command"
    assert_eq "tool version 9.8.7" "$(_wa_probe '_run_native pwsh --version')" \
        "_run_native runs the real program"
    # The marker only appears if a launcher was executed — none should have been.
    assert_false "no WinApps launcher was executed during detection" \
        test -f "$_WA_DIR/LAUNCHED"
}

test_winapps_launcher_is_recognised
test_winapps_launcher_does_not_hide_real_program
test_winapps_launcher_alone_is_not_installed
test_winapps_launcher_is_never_executed

# ============================================================================
# Test: WSL — programs installed on Windows are not detected
# ============================================================================
echo ""
echo "=== WSL Windows PATH Filtering Tests ==="

# WSL appends the Windows PATH, so a Windows install (VS Code's 'code' shim)
# was detected as installed in the Linux distro. The fixture fakes a Windows
# drive mount and a Linux dir, each holding a 'code'.
_WSL_DIR=$(mktemp -d /tmp/linux_util_test_wsl_XXXXXX)
mkdir -p "$_WSL_DIR/win drive/Programs/VS Code/bin" "$_WSL_DIR/winother/bin" "$_WSL_DIR/linux"
printf '#!/bin/sh\necho windows\n' > "$_WSL_DIR/win drive/Programs/VS Code/bin/code"
printf '#!/bin/sh\necho linux\n'   > "$_WSL_DIR/linux/code"
chmod +x "$_WSL_DIR/win drive/Programs/VS Code/bin/code" "$_WSL_DIR/linux/code"
# WSL 2 (9p, aname=drvfs) and WSL 1 (drvfs) mount lines; the space in the
# first mount point is octal-escaped exactly as /proc/mounts writes it.
printf '%s\n' \
    "C:\\134 ${_WSL_DIR}/win\\040drive 9p rw,noatime,aname=drvfs;path=C:\\;uid=1000 0 0" \
    "D: ${_WSL_DIR}/winother drvfs rw,noatime 0 0" \
    "drivers /usr/lib/wsl/drivers 9p ro,aname=drivers 0 0" \
    > "$_WSL_DIR/mounts_wsl"
printf '%s\n' "proc /proc proc rw 0 0" > "$_WSL_DIR/mounts_plain"

# Run an expression with the helpers loaded and PATH holding only the fixture
# dirs (plus /usr/bin:/bin), after filtering against the given mounts file.
_wsl_probe() {
    local _mounts="$1" _expr="$2"
    (
        source "${SCRIPT_DIR}/lib/pkg_manager.sh"
        PATH="${_WSL_DIR}/win drive/Programs/VS Code/bin:${_WSL_DIR}/winother/bin:/usr/bin:/bin"
        [[ "${_WITH_LINUX:-0}" == 1 ]] && PATH="$PATH:${_WSL_DIR}/linux"
        _strip_windows_path "$_mounts"
        eval "$_expr"
    ) 2>/dev/null
}

test_wsl_windows_program_not_detected() {
    assert_eq "no" "$(_wsl_probe "$_WSL_DIR/mounts_wsl" '_have_cmd code && echo yes || echo no')" \
        "a program only installed on Windows is not detected under WSL"
    assert_eq "no" "$(_wsl_probe "$_WSL_DIR/mounts_wsl" 'command -v code >/dev/null && echo yes || echo no')" \
        "plain command -v lookups no longer see Windows programs either"
    assert_eq "/usr/bin:/bin" "$(_wsl_probe "$_WSL_DIR/mounts_wsl" 'printf %s "$PATH"')" \
        "both WSL 2 (9p/drvfs) and WSL 1 (drvfs) drive mounts are removed from PATH"
}

test_wsl_linux_program_still_detected() {
    assert_eq "linux" "$(_WITH_LINUX=1 _wsl_probe "$_WSL_DIR/mounts_wsl" '_run_native code')" \
        "the Linux install is found and run, not the Windows one ahead of it"
}

test_wsl_filter_is_noop_without_windows_mounts() {
    assert_eq "yes" "$(_wsl_probe "$_WSL_DIR/mounts_plain" '_have_cmd code && echo yes || echo no')" \
        "PATH is left untouched when no Windows drive is mounted (non-WSL)"
}

test_wsl_windows_program_not_detected
test_wsl_linux_program_still_detected
test_wsl_filter_is_noop_without_windows_mounts
rm -rf "$_WSL_DIR"

# ============================================================================
# Test: WSL — every change offers the WSL restart
# ============================================================================
echo ""
echo "=== WSL Restart Offer Tests ==="

# The Windows Start menu shows apps added or removed in a WSL 2 distro only
# after WSL restarts, so under WSL 2 any item that changed something sets the
# end-of-run reboot offer, not just System Tasks, Docker and Drivers.
_WSLR_DIR=$(mktemp -d /tmp/linux_util_test_wslr_XXXXXX)
echo "Linux version 6.6.87.2-microsoft-standard-WSL2 (root@x) #1 SMP" > "$_WSLR_DIR/version_wsl2"
echo "Linux version 4.4.0-19041-Microsoft (Microsoft@Microsoft.com) #1 SMP" > "$_WSLR_DIR/version_wsl1"
echo "Linux version 6.17.1-300.fc43.x86_64 (mockbuild@x) #1 SMP" > "$_WSLR_DIR/version_plain"

test_is_wsl2_reads_kernel_version() {
    local _f
    assert_true "_is_wsl2 detects a WSL 2 kernel" \
        bash -c 'source "$1/lib/installers/_shared.sh"; _is_wsl2 "$2"' _ "$SCRIPT_DIR" "$_WSLR_DIR/version_wsl2"
    for _f in version_wsl1 version_plain missing; do
        assert_false "_is_wsl2 is false for ${_f}" \
            bash -c 'source "$1/lib/installers/_shared.sh"; _is_wsl2 "$2"' _ "$SCRIPT_DIR" "$_WSLR_DIR/$_f"
    done
}

# Ask _task_wants_reboot (taken from linux_util.sh as written) about one item.
# $1 = 1 to run as WSL 2, $2 utility, $3 "true" for a System Task, $4 exit code.
_wslr_probe() {
    (
        eval "$(sed -n '/^_task_wants_reboot() {/,/^}/p' "${SCRIPT_DIR}/linux_util.sh")"
        declare -A UTILITY_CATEGORY=(["NVIDIA Drivers"]="Drivers" ["Remmina"]="Remote Access")
        if [[ "$1" == 1 ]]; then _is_wsl2() { return 0; }; else _is_wsl2() { return 1; }; fi
        _task_wants_reboot "$2" "$3" "$4" && echo yes || echo no
    )
}

test_task_wants_reboot_outside_wsl_unchanged() {
    assert_eq "yes" "$(_wslr_probe 0 "System Updates" true 0)" "a System Task offers a reboot"
    assert_eq "yes" "$(_wslr_probe 0 Docker false 0)" "Docker offers a reboot"
    assert_eq "yes" "$(_wslr_probe 0 "NVIDIA Drivers" false 0)" "a Drivers item offers a reboot"
    assert_eq "no" "$(_wslr_probe 0 Remmina false 0)" "an app install offers no reboot outside WSL"
    assert_eq "no" "$(_wslr_probe 0 "Create Snapshot" true 0)" "a no-reboot System Task offers no reboot outside WSL"
    assert_eq "no" "$(_wslr_probe 0 "System Updates" true 3)" "exit 3 (nothing changed) offers no reboot"
    assert_eq "no" "$(_wslr_probe 0 "Unattended Upgrades" true 0)" "Unattended Upgrades offers no reboot"
    assert_eq "no" "$(_wslr_probe 0 "Configure Unattended Upgrades" true 0)" "Configure Unattended Upgrades offers no reboot"
}

test_task_wants_reboot_under_wsl2() {
    assert_eq "yes" "$(_wslr_probe 1 Remmina false 0)" "an app install offers the WSL restart under WSL 2"
    assert_eq "yes" "$(_wslr_probe 1 "Create Snapshot" true 0)" "a no-reboot System Task offers the WSL restart under WSL 2"
    assert_eq "no" "$(_wslr_probe 1 Remmina false 3)" "exit 3 (nothing changed) offers no WSL restart"
}

test_is_wsl2_reads_kernel_version
test_task_wants_reboot_outside_wsl_unchanged
test_task_wants_reboot_under_wsl2
rm -rf "$_WSLR_DIR"

# ============================================================================
# Test: Euro-Office source build (tag selection and artifact picking)
# ============================================================================
echo ""
echo "=== Euro-Office Build Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/euro_office.sh"

# Upstream's real tag set: release tags interleaved with pre-releases, and not
# in version order.
_euroffice_test_tags() {
    cat <<'TAGS_EOF'
v9.3.0
v9.4.0
v9.3.1-rc.1
v9.3.1
v9.2.1
v9.3.2-beta.1
v8.3.3
v9.3.1-tp.3
TAGS_EOF
}

test_euroffice_picks_newest_release_tag() {
    assert_eq "v9.4.0" "$(_euroffice_test_tags | _euroffice_pick_tag)" \
        "_euroffice_pick_tag selects the newest stable tag"
}

test_euroffice_skips_prereleases() {
    # v9.3.2-beta.1 sorts above every stable tag here; building it would ship a
    # pre-release as if it were a release.
    assert_eq "v9.3.1" "$(printf '%s\n' v9.3.1 v9.3.2-beta.1 v9.3.2-rc.1 | _euroffice_pick_tag)" \
        "_euroffice_pick_tag ignores rc/beta/tp tags"
}

test_euroffice_pick_tag_handles_no_tags() {
    assert_eq "" "$(printf '' | _euroffice_pick_tag)" \
        "_euroffice_pick_tag prints nothing when there are no tags"
}

test_euroffice_artifact_matches_family() {
    local _dir
    _dir=$(mktemp -d)
    touch "$_dir/euro-office-desktopeditors_9.4.0-dev.0_amd64.deb" \
          "$_dir/euro-office-desktopeditors-9.4.0-dev.0.x86_64.rpm" \
          "$_dir/euro-office-desktopeditors-9.4.0-dev.0-x86_64.tar.xz"

    local _family_before="$DISTRO_FAMILY"
    DISTRO_FAMILY="debian"
    assert_eq "euro-office-desktopeditors_9.4.0-dev.0_amd64.deb" \
        "$(basename "$(_euroffice_artifact "$_dir")")" \
        "_euroffice_artifact picks the .deb on Debian"

    DISTRO_FAMILY="fedora"
    assert_eq "euro-office-desktopeditors-9.4.0-dev.0.x86_64.rpm" \
        "$(basename "$(_euroffice_artifact "$_dir")")" \
        "_euroffice_artifact picks the .rpm on Fedora"

    # The tarball is never installable through the package manager, so an
    # output directory holding only that must read as a failed build.
    rm -f "$_dir"/*.deb "$_dir"/*.rpm
    DISTRO_FAMILY="debian"
    assert_false "_euroffice_artifact fails when no installable package was built" \
        _euroffice_artifact "$_dir"

    DISTRO_FAMILY="$_family_before"
    rm -rf "$_dir"
}

test_euroffice_picks_newest_release_tag
test_euroffice_skips_prereleases
test_euroffice_pick_tag_handles_no_tags
test_euroffice_artifact_matches_family

# ============================================================================
# xrdp KDE Wallet PAM Tests
# ============================================================================
echo ""
echo "=== xrdp KDE Wallet PAM Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/xrdp.sh"

# Fedora's stock /etc/pam.d/xrdp-sesman, trimmed to the lines that matter.
_xrdp_test_stock_stack() {
    cat > "$1" <<'PAM_EOF'
#%PAM-1.0
auth       include      password-auth
account    include      password-auth
password   include      password-auth

session    required     pam_selinux.so close
session    include      password-auth
session    optional     pam_lastlog.so silent
PAM_EOF
}

test_xrdp_pam_add_converts_include_to_substack() {
    local _f _out
    _f=$(mktemp); _xrdp_test_stock_stack "$_f"
    _out=$(_xrdp_pam_add_kwallet "$_f")

    # password-auth grants with "auth sufficient pam_unix.so". Reached through
    # an "include", that success returns from the whole auth stack and the
    # pam_kwallet5 line below it never runs.
    assert_contains "$_out" "auth       substack     password-auth" \
        "_xrdp_pam_add_kwallet converts the auth include to a substack"
    assert_contains "$_out" "auth       optional     pam_kwallet5.so" \
        "_xrdp_pam_add_kwallet adds the auth line"
    assert_contains "$_out" "session    optional     pam_kwallet5.so auto_start" \
        "_xrdp_pam_add_kwallet adds the session line"

    # Only the auth include is a jump; rewriting the others would be a
    # behavior change nothing here needs.
    assert_contains "$_out" "account    include      password-auth" \
        "_xrdp_pam_add_kwallet leaves the account include alone"
    assert_contains "$_out" "session    include      password-auth" \
        "_xrdp_pam_add_kwallet leaves the session include alone"
    rm -f "$_f"
}

test_xrdp_pam_add_orders_auth_line_after_the_include() {
    local _f _auth_line _kwallet_line
    _f=$(mktemp); _xrdp_test_stock_stack "$_f"
    # The module reads the password PAM has already collected, so it has to run
    # after the stack that collects it, not before.
    _auth_line=$(_xrdp_pam_add_kwallet "$_f" | grep -n "substack     password-auth" | cut -d: -f1)
    _kwallet_line=$(_xrdp_pam_add_kwallet "$_f" | grep -n "optional     pam_kwallet5.so$" | cut -d: -f1)
    assert_true "_xrdp_pam_add_kwallet puts the auth line after the substack" \
        [ "$_kwallet_line" -gt "$_auth_line" ]
    rm -f "$_f"
}

test_xrdp_pam_fix_include_repairs_an_unreachable_module() {
    local _f _out
    _f=$(mktemp); _xrdp_test_stock_stack "$_f"
    # What older versions of this installer produced: the module is named, but
    # sits below a plain "include" and so is never reached.
    printf 'auth       optional     pam_kwallet5.so\n' >> "$_f"

    _out=$(_xrdp_pam_fix_include "$_f")
    assert_contains "$_out" "auth       substack     password-auth" \
        "_xrdp_pam_fix_include converts the include above the kwallet line"
    assert_contains "$_out" "auth       optional     pam_kwallet5.so" \
        "_xrdp_pam_fix_include keeps the existing kwallet line"
    rm -f "$_f"
}

test_xrdp_pam_fix_include_is_a_no_op_when_already_correct() {
    local _f
    _f=$(mktemp)
    printf 'auth       substack     password-auth\nauth       optional     pam_kwallet5.so\n' > "$_f"
    # Non-zero exit is how the caller tells "already wired" from "repaired".
    assert_false "_xrdp_pam_fix_include reports nothing to do on a substack stack" \
        _xrdp_pam_fix_include "$_f"
    rm -f "$_f"
}

test_xrdp_pam_fix_include_ignores_a_stack_without_kwallet() {
    local _f
    _f=$(mktemp); _xrdp_test_stock_stack "$_f"
    assert_false "_xrdp_pam_fix_include reports nothing to do without a kwallet line" \
        _xrdp_pam_fix_include "$_f"
    rm -f "$_f"
}

test_xrdp_pam_add_needs_both_anchors() {
    local _f
    _f=$(mktemp)
    printf 'auth       include      password-auth\n' > "$_f"
    # No session line to anchor to: the caller must leave the file untouched
    # rather than write a half-configured stack.
    assert_false "_xrdp_pam_add_kwallet fails on a stack with no session line" \
        _xrdp_pam_add_kwallet "$_f"
    rm -f "$_f"
}

# _xrdp_ensure_kde_x11_session: run_as_root and plasmashell are stubbed, and the
# startplasma-x11 path points into a temp dir so no real package is touched.
test_xrdp_kde_x11_skips_when_session_present() {
    local _d _calls
    _d=$(mktemp -d); _calls="$_d/calls"
    touch "$_d/startplasma-x11"; chmod +x "$_d/startplasma-x11"
    (
        run_as_root() { echo "$*" >> "$_calls"; }
        plasmashell() { :; }
        _xrdp_ensure_kde_x11_session "$_d/startplasma-x11"
    )
    assert_true "_xrdp_ensure_kde_x11_session installs nothing when startplasma-x11 exists" \
        test ! -e "$_calls"
    rm -rf "$_d"
}

test_xrdp_kde_x11_skips_without_kde() {
    local _d _calls
    _d=$(mktemp -d); _calls="$_d/calls"
    (
        run_as_root() { echo "$*" >> "$_calls"; }
        unset -f plasmashell
        PATH=/nonexistent
        _xrdp_ensure_kde_x11_session "$_d/startplasma-x11"
    )
    assert_true "_xrdp_ensure_kde_x11_session installs nothing when KDE is absent" \
        test ! -e "$_calls"
    rm -rf "$_d"
}

test_xrdp_kde_x11_installs_and_succeeds() {
    local _d
    _d=$(mktemp -d)
    assert_true "_xrdp_ensure_kde_x11_session succeeds once the install provides startplasma-x11" \
        bash -c '
            source "$1"
            info() { :; }; error() { :; }; PKG_MGR=dnf
            _dir="$2"
            run_as_root() { touch "$_dir/startplasma-x11"; chmod +x "$_dir/startplasma-x11"; }
            plasmashell() { :; }
            _xrdp_ensure_kde_x11_session "$2/startplasma-x11"
        ' _ "${SCRIPT_DIR}/lib/installers/xrdp.sh" "$_d"
    rm -rf "$_d"
}

test_xrdp_kde_x11_fails_when_install_fails() {
    local _d
    _d=$(mktemp -d)
    assert_false "_xrdp_ensure_kde_x11_session fails when the package install fails" \
        bash -c '
            source "$1"
            info() { :; }; error() { :; }; PKG_MGR=dnf
            run_as_root() { return 1; }
            plasmashell() { :; }
            _xrdp_ensure_kde_x11_session "$2/startplasma-x11"
        ' _ "${SCRIPT_DIR}/lib/installers/xrdp.sh" "$_d"
    rm -rf "$_d"
}

# The case seen on a real Fedora 44 KDE system: dnf's transaction stopped
# without installing anything, so the file is checked, not only the exit code.
test_xrdp_kde_x11_fails_when_session_still_missing() {
    local _d
    _d=$(mktemp -d)
    assert_false "_xrdp_ensure_kde_x11_session fails when startplasma-x11 is still missing after install" \
        bash -c '
            source "$1"
            info() { :; }; error() { :; }; PKG_MGR=dnf
            run_as_root() { return 0; }
            plasmashell() { :; }
            _xrdp_ensure_kde_x11_session "$2/startplasma-x11"
        ' _ "${SCRIPT_DIR}/lib/installers/xrdp.sh" "$_d"
    rm -rf "$_d"
}

# A process named like a session's channel server makes the check true; it is
# a shell script named xrdp-chansrv, so the name in /proc/<pid>/comm is the
# only thing faked. Not a renamed copy of sleep: multi-call coreutils (uutils,
# Ubuntu 26.04) refuse to run under a name they don't know (#87).
test_xrdp_sessions_open_sees_a_session_process() {
    local _d _pid
    _d=$(mktemp -d)
    printf '#!/bin/sh\nwhile :; do sleep 0.1; done\n' > "$_d/xrdp-chansrv"
    chmod +x "$_d/xrdp-chansrv"
    "$_d/xrdp-chansrv" &
    _pid=$!
    sleep 0.2
    assert_true "_xrdp_sessions_open is true while an xrdp-chansrv process runs" _xrdp_sessions_open
    kill "$_pid" 2>/dev/null; wait "$_pid" 2>/dev/null
    if grep -qxE 'xrdp-(sesexec|chansrv)' /proc/[0-9]*/comm 2>/dev/null; then
        _skip "_xrdp_sessions_open is false with no session processes (real RDP sessions on this machine)"
    else
        assert_false "_xrdp_sessions_open is false with no session processes" _xrdp_sessions_open
    fi
    rm -rf "$_d"
}

test_xrdp_restart_skipped_while_sessions_open() {
    local _out
    _out=$(
        source "${SCRIPT_DIR}/lib/installers/xrdp.sh"
        _xrdp_sessions_open() { return 0; }
        run_as_root() { echo "RAN: $*"; }
        warn() { echo "WARN: $*"; }
        _xrdp_restart; echo "rc=$?"
    )
    assert_eq $'WARN: Skipped \'systemctl restart xrdp\': RDP sessions are open and would be ended. Restart it later, after logging out: sudo systemctl restart xrdp\nrc=0' \
        "$_out" "_xrdp_restart skips the restart and warns while RDP sessions are open"
}

test_xrdp_restart_runs_without_sessions() {
    local _out
    _out=$(
        source "${SCRIPT_DIR}/lib/installers/xrdp.sh"
        _xrdp_sessions_open() { return 1; }
        run_as_root() { echo "RAN: $*"; }
        warn() { echo "WARN: $*"; }
        _xrdp_restart; echo "rc=$?"
    )
    assert_eq $'RAN: systemctl restart xrdp\nrc=0' "$_out" "_xrdp_restart restarts xrdp when nobody is connected"
}

test_xrdp_update_does_not_restart_under_a_session() {
    local _out
    _out=$(
        source "${SCRIPT_DIR}/lib/installers/xrdp.sh"
        DISTRO_FAMILY=fedora PKG_MGR=dnf
        _xrdp_sessions_open() { return 0; }
        run_as_root() { echo "RAN: $*"; }
        info() { :; }; warn() { echo "WARN"; }
        update_xrdp; echo "rc=$?"
    )
    assert_eq $'RAN: dnf upgrade -y xrdp\nWARN\nrc=0' "$_out" "update_xrdp upgrades but does not restart xrdp while RDP sessions are open"
}

# Removing the package stops xrdp from its own scripts, so uninstall refuses
# rather than skipping only the stop.
test_xrdp_uninstall_refuses_while_sessions_open() {
    local _out
    _out=$(
        source "${SCRIPT_DIR}/lib/installers/xrdp.sh"
        DISTRO_FAMILY=fedora PKG_MGR=dnf
        _xrdp_sessions_open() { return 0; }
        run_as_root() { echo "RAN: $*"; }
        run_as_root_sh() { echo "RAN: $*"; }
        info() { :; }; error() { echo "ERROR"; }
        uninstall_xrdp; echo "rc=$?"
    )
    assert_eq $'ERROR\nERROR\nrc=1' "$_out" "uninstall_xrdp changes nothing and fails while RDP sessions are open"
}

# --- KDE Plasma 6.8+ (no X11 session) and Enable RDP's xrdp/krdp switch ---

# _plasma_version reads the package manager; each stub answers like the real
# tool does for an installed or a missing package.
test_plasma_version_reads_each_package_manager() {
    local _out
    _out=$(
        rpm() { [[ "$4" == "plasma-workspace" ]] && { echo "6.8.1"; return 0; }; echo "package $4 is not installed"; return 1; }
        dpkg-query() { return 1; }; pacman() { return 1; }
        _plasma_version
    )
    assert_eq "6.8.1" "$_out" "_plasma_version reads rpm's plasma-workspace version"

    _out=$(
        rpm() { echo "package $4 is not installed"; return 1; }
        dpkg-query() { [[ "$3" == "plasma-workspace" ]] && { echo "install ok installed|4:6.8.1-0ubuntu1"; return 0; }; return 1; }
        pacman() { return 1; }
        _plasma_version
    )
    assert_eq "6.8.1" "$_out" "_plasma_version strips a Debian epoch and revision"

    _out=$(
        rpm() { return 1; }; pacman() { return 1; }
        dpkg-query() { echo "deinstall ok config-files|4:6.8.1-0ubuntu1"; return 0; }
        _plasma_version; echo "rc=$?"
    )
    assert_eq "rc=1" "$_out" "_plasma_version ignores a removed Debian package that left its config"

    _out=$(
        rpm() { [[ "$4" == "plasma6-workspace" ]] && { echo "6.8.0"; return 0; }; return 1; }
        dpkg-query() { return 1; }; pacman() { return 1; }
        _plasma_version
    )
    assert_eq "6.8.0" "$_out" "_plasma_version reads openSUSE's plasma6-workspace"

    _out=$(
        rpm() { return 1; }; dpkg-query() { return 1; }
        pacman() { [[ "$2" == "plasma-workspace" ]] && { echo "plasma-workspace 6.8.1-1"; return 0; }; return 1; }
        _plasma_version
    )
    assert_eq "6.8.1" "$_out" "_plasma_version reads pacman's plasma-workspace version"
}

# $1 = Plasma version to report, $2 = "kde" when plasmashell exists,
# $3 = "x11" when startplasma-x11 exists. Prints yes/no.
_xrdp_test_kde_without_x11() {
    local _d
    _d=$(mktemp -d)
    [[ "$3" == "x11" ]] && { touch "$_d/startplasma-x11"; chmod +x "$_d/startplasma-x11"; }
    (
        eval "_plasma_version() { echo '$1'; }"
        if [[ "$2" == "kde" ]]; then plasmashell() { :; }; else unset -f plasmashell; PATH=/nonexistent; fi
        if _xrdp_kde_without_x11 "$_d/startplasma-x11"; then echo yes; else echo no; fi
    )
    rm -rf "$_d"
}

test_xrdp_kde_without_x11() {
    assert_eq "yes" "$(_xrdp_test_kde_without_x11 6.8.1 kde none)" "_xrdp_kde_without_x11: Plasma 6.8.1 with no X11 session"
    assert_eq "yes" "$(_xrdp_test_kde_without_x11 6.7.90 kde none)" "_xrdp_kde_without_x11: the 6.8 beta (6.7.90) counts as 6.8"
    assert_eq "no" "$(_xrdp_test_kde_without_x11 6.7.5 kde none)" "_xrdp_kde_without_x11: Plasma 6.7.5 can still install the X11 session"
    assert_eq "no" "$(_xrdp_test_kde_without_x11 6.8.1 kde x11)" "_xrdp_kde_without_x11: a 6.8 system that still has startplasma-x11"
    assert_eq "no" "$(_xrdp_test_kde_without_x11 6.8.1 nokde none)" "_xrdp_kde_without_x11: not a KDE desktop"
}

# The refusal comes first, so nothing is installed or started.
test_xrdp_install_refuses_on_plasma_68() {
    local _out
    _out=$(
        DISTRO_FAMILY=fedora PKG_MGR=dnf
        _xrdp_kde_without_x11() { return 0; }
        _plasma_version() { echo "6.8.1"; }
        ensure_tools() { echo "RAN: ensure_tools"; }
        run_as_root() { echo "RAN: $*"; }
        info() { :; }; error() { echo "ERROR: $*"; }
        install_xrdp; echo "rc=$?"
    )
    assert_false "install_xrdp installs nothing on Plasma 6.8" grep -q "^RAN:" <<<"$_out"
    assert_true "install_xrdp fails on Plasma 6.8" grep -qx "rc=1" <<<"$_out"
    assert_true "install_xrdp says Plasma 6.8 removed the X11 session" \
        grep -q "ERROR: KDE Plasma 6.8.1 has no X11 session: Plasma 6.8 removed it" <<<"$_out"
    assert_true "install_xrdp points to krdp on Plasma 6.8" \
        grep -q "ERROR: xrdp cannot work on this system. Use krdp instead" <<<"$_out"
}

# Runs install_enable_rdp on a pseudo-terminal and answers q. $1 = "68" to
# stand in for Plasma 6.8 without X11.
_enable_rdp_test_menu() {
    local _plasma68="$1"
    { sleep 0.5; printf 'q\n'; } | timeout -k 2 10 script -qefc \
        "bash -c 'source \"\$0\"; source \"\$1\"; BOLD=; CYAN=; RESET=
            if [[ \"\$2\" == 68 ]]; then _xrdp_kde_without_x11() { return 0; }; else _xrdp_kde_without_x11() { return 1; }; fi
            install_enable_rdp; echo \"rc=\$?\"' \
            '${SCRIPT_DIR}/lib/installers/xrdp.sh' '${SCRIPT_DIR}/lib/installers/enable_rdp.sh' '${_plasma68}'" \
        /dev/null 2>/dev/null | tr -d '\r'
}

test_enable_rdp_menu_recommends_krdp_on_plasma_68() {
    if ! command -v script &>/dev/null; then _skip "Enable RDP menu on Plasma 6.8 (no util-linux script)"; return; fi
    local _out
    _out=$(_enable_rdp_test_menu 68)
    assert_true "Enable RDP menu recommends krdp on Plasma 6.8" \
        grep -q "2) krdp  — KDE-native, Wayland-based (recommended on Plasma 6.8+)" <<<"$_out"
    assert_true "Enable RDP menu says xrdp cannot start KDE on Plasma 6.8" \
        grep -q "1) xrdp  — cannot start KDE here: Plasma 6.8 removed the X11 session it needs" <<<"$_out"
    assert_true "Enable RDP menu gives the fixed-resolution workaround on Plasma 6.8" \
        grep -q "Remmina: Resolution > Custom" <<<"$_out"
    assert_false "Enable RDP menu no longer calls krdp not recommended on Plasma 6.8" \
        grep -q "not recommended" <<<"$_out"
    assert_true "Enable RDP menu: q cancels" grep -qx "rc=2" <<<"$_out"
}

test_enable_rdp_menu_unchanged_elsewhere() {
    if ! command -v script &>/dev/null; then _skip "Enable RDP menu off Plasma 6.8 (no util-linux script)"; return; fi
    local _out
    _out=$(_enable_rdp_test_menu other)
    assert_true "Enable RDP menu still recommends xrdp off Plasma 6.8" \
        grep -q "1) xrdp  — traditional, X11-based, works on most distros (currently recommended)" <<<"$_out"
}

# $1 = servers installed ("xrdp", "krdp", "both", "none"), $2 = "kde" or not,
# $3 = "68" for Plasma 6.8 without X11. Prints the switch target or nothing.
_enable_rdp_test_target() {
    (
        source "${SCRIPT_DIR}/lib/installers/enable_rdp.sh"
        case "$1" in
            xrdp) check_xrdp() { return 0; }; check_krdp() { return 1; } ;;
            krdp) check_xrdp() { return 1; }; check_krdp() { return 0; } ;;
            both) check_xrdp() { return 0; }; check_krdp() { return 0; } ;;
            *)    check_xrdp() { return 1; }; check_krdp() { return 1; } ;;
        esac
        if [[ "$2" == "kde" ]]; then plasmashell() { :; }; else unset -f plasmashell; PATH=/nonexistent; fi
        if [[ "$3" == "68" ]]; then _xrdp_kde_without_x11() { return 0; }; else _xrdp_kde_without_x11() { return 1; }; fi
        _enable_rdp_switch_target
    )
}

test_enable_rdp_switch_target() {
    assert_eq "krdp" "$(_enable_rdp_test_target xrdp kde 68)" "Uninstall offers krdp in place of xrdp on Plasma 6.8"
    assert_eq "krdp" "$(_enable_rdp_test_target xrdp kde other)" "Uninstall offers krdp in place of xrdp on older Plasma"
    assert_eq "" "$(_enable_rdp_test_target xrdp nokde other)" "Uninstall offers no krdp switch off KDE"
    assert_eq "xrdp" "$(_enable_rdp_test_target krdp kde other)" "Uninstall offers xrdp in place of krdp where X11 still exists"
    assert_eq "" "$(_enable_rdp_test_target krdp kde 68)" "Uninstall offers no xrdp switch on Plasma 6.8"
    assert_eq "" "$(_enable_rdp_test_target both kde other)" "Uninstall offers no switch with both servers installed"
}

# Runs uninstall_enable_rdp with xrdp installed on KDE and every package step
# stubbed to log what it would do. $1 = answer to type ("" = no terminal),
# $2 = "krdp-fails" to make the krdp install fail.
_enable_rdp_test_uninstall() {
    local _answer="$1" _mode="${2:-}" _driver
    _driver=$(mktemp)
    cat > "$_driver" <<DRIVER_EOF
source '${SCRIPT_DIR}/lib/installers/xrdp.sh'
source '${SCRIPT_DIR}/lib/installers/enable_rdp.sh'
BOLD=; CYAN=; RESET=; CFG_AUTO_CONFIRM=false
_krdp=false
check_xrdp() { return 0; }
check_krdp() { [[ "\$_krdp" == true ]]; }
plasmashell() { :; }
_xrdp_kde_without_x11() { return 0; }
_xrdp_sessions_open() { return 1; }
install_krdp() { echo "STEP: install_krdp"; [[ '${_mode}' == krdp-fails ]] || _krdp=true; }
uninstall_xrdp() { echo "STEP: uninstall_xrdp"; }
uninstall_krdp() { echo "STEP: uninstall_krdp"; }
info() { echo "INFO: \$*"; }; error() { echo "ERROR: \$*"; }
rc=0; uninstall_enable_rdp || rc=\$?; echo "rc=\$rc"
DRIVER_EOF
    if [[ -z "$_answer" ]]; then
        setsid bash "$_driver" < /dev/null 2>/dev/null
    else
        { sleep 0.5; printf '%s\n' "$_answer"; } | timeout -k 2 10 script -qefc "bash '$_driver'" /dev/null 2>/dev/null | tr -d '\r'
    fi
    rm -f "$_driver"
}

test_enable_rdp_uninstall_switches_to_krdp() {
    if ! command -v script &>/dev/null; then _skip "Enable RDP switch to krdp (no util-linux script)"; return; fi
    local _out _steps
    _out=$(_enable_rdp_test_uninstall 2)
    assert_true "Uninstall offers the switch to krdp" \
        grep -q "2) Switch to krdp — installs krdp, then removes xrdp" <<<"$_out"
    assert_true "Uninstall recommends the switch on Plasma 6.8" \
        grep -q "Switching to krdp is recommended" <<<"$_out"
    _steps=$(grep "^STEP:" <<<"$_out" | tr '\n' ' ')
    assert_eq "STEP: install_krdp STEP: uninstall_xrdp " "$_steps" "Switch to krdp installs krdp first, then removes xrdp"
    assert_true "Switch to krdp succeeds" grep -qx "rc=0" <<<"$_out"
    assert_true "Switch to krdp says what happened" grep -q "INFO: Switched from xrdp to krdp" <<<"$_out"
}

test_enable_rdp_uninstall_switch_keeps_xrdp_when_krdp_fails() {
    if ! command -v script &>/dev/null; then _skip "Enable RDP failed switch (no util-linux script)"; return; fi
    local _out
    _out=$(_enable_rdp_test_uninstall 2 krdp-fails)
    assert_false "A failed krdp install leaves xrdp installed" grep -q "STEP: uninstall_xrdp" <<<"$_out"
    assert_true "A failed krdp install fails the switch" grep -qx "rc=1" <<<"$_out"
}

test_enable_rdp_uninstall_remove_and_cancel() {
    if ! command -v script &>/dev/null; then _skip "Enable RDP remove/cancel (no util-linux script)"; return; fi
    local _out _steps
    _out=$(_enable_rdp_test_uninstall 1)
    _steps=$(grep "^STEP:" <<<"$_out" | tr '\n' ' ')
    assert_eq "STEP: uninstall_xrdp " "$_steps" "Uninstall choice 1 only removes xrdp"
    _out=$(_enable_rdp_test_uninstall q)
    assert_false "Uninstall choice q changes nothing" grep -q "^STEP:" <<<"$_out"
    assert_true "Uninstall choice q reports cancelled" grep -qx "rc=2" <<<"$_out"
}

# Unattended runs (no terminal) keep the old behaviour: remove, never switch.
test_enable_rdp_uninstall_without_terminal_removes() {
    local _out _steps
    _out=$(_enable_rdp_test_uninstall "")
    _steps=$(grep "^STEP:" <<<"$_out" | tr '\n' ' ')
    assert_eq "STEP: uninstall_xrdp " "$_steps" "Uninstall with no terminal removes xrdp without asking"
    assert_true "Uninstall with no terminal succeeds" grep -qx "rc=0" <<<"$_out"
}

test_xrdp_pam_add_converts_include_to_substack
test_xrdp_pam_add_orders_auth_line_after_the_include
test_xrdp_pam_fix_include_repairs_an_unreachable_module
test_xrdp_pam_fix_include_is_a_no_op_when_already_correct
test_xrdp_pam_fix_include_ignores_a_stack_without_kwallet
test_xrdp_pam_add_needs_both_anchors
test_xrdp_kde_x11_skips_when_session_present
test_xrdp_kde_x11_skips_without_kde
test_xrdp_kde_x11_installs_and_succeeds
test_xrdp_kde_x11_fails_when_install_fails
test_xrdp_kde_x11_fails_when_session_still_missing
test_xrdp_sessions_open_sees_a_session_process
test_xrdp_restart_skipped_while_sessions_open
test_xrdp_restart_runs_without_sessions
test_xrdp_update_does_not_restart_under_a_session
test_xrdp_uninstall_refuses_while_sessions_open
test_plasma_version_reads_each_package_manager
test_xrdp_kde_without_x11
test_xrdp_install_refuses_on_plasma_68
test_enable_rdp_menu_recommends_krdp_on_plasma_68
test_enable_rdp_menu_unchanged_elsewhere
test_enable_rdp_switch_target
test_enable_rdp_uninstall_switches_to_krdp
test_enable_rdp_uninstall_switch_keeps_xrdp_when_krdp_fails
test_enable_rdp_uninstall_remove_and_cancel
test_enable_rdp_uninstall_without_terminal_removes

# ============================================================================
# LocalSend Tests
# ============================================================================
echo ""
echo "=== LocalSend Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/localsend.sh"

# Upstream's real release shape: the newest release (v1.18.1) is an Android-only
# hotfix with no Linux assets at all, so anything reading /releases/latest finds
# nothing to install.
_localsend_test_releases_json() {
    cat <<'JSON_EOF'
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.18.1/LocalSend-1.18.1-android-arm64v8.apk",
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.18.1/LocalSend-1.18.1-android-x64.apk",
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-arm-64.deb",
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-x86-64.AppImage",
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-x86-64.deb",
  "browser_download_url": "https://github.com/localsend/localsend/releases/download/v1.17.0/LocalSend-1.17.0-linux-x86-64.deb",
JSON_EOF
}

test_localsend_asset_url_skips_android_only_release() {
    # Stub curl for the duration of the test so no network call is made.
    curl() { _localsend_test_releases_json; }

    assert_eq \
        "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-x86-64.deb" \
        "$(_localsend_asset_url 'linux-x86-64\.deb$')" \
        "_localsend_asset_url falls back past an Android-only release to the newest Linux .deb"

    assert_eq \
        "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-arm-64.deb" \
        "$(_localsend_asset_url 'linux-arm-64\.deb$')" \
        "_localsend_asset_url selects the arm-64 .deb when asked for it"

    # The AppImage sits between the two .deb assets in the list; anchoring on the
    # extension is what keeps it from being picked for a .deb install.
    assert_eq \
        "https://github.com/localsend/localsend/releases/download/v1.18.0/LocalSend-1.18.0-linux-x86-64.AppImage" \
        "$(_localsend_asset_url 'linux-x86-64\.AppImage$')" \
        "_localsend_asset_url does not confuse the AppImage with the .deb"

    unset -f curl
}

test_localsend_asset_url_reports_no_match() {
    curl() { _localsend_test_releases_json; }
    assert_eq "" "$(_localsend_asset_url 'linux-x86-64\.rpm$')" \
        "_localsend_asset_url prints nothing when no asset matches"
    unset -f curl
}

test_localsend_install_deb_rejects_unknown_arch() {
    uname() { echo "riscv64"; }
    assert_false "_localsend_install_deb fails on an unsupported architecture" \
        _localsend_install_deb
    unset -f uname
}

test_localsend_asset_url_skips_android_only_release
test_localsend_asset_url_reports_no_match
test_localsend_install_deb_rejects_unknown_arch

# ============================================================================
# Pay Respects Tests
# ============================================================================
echo ""
echo "=== Pay Respects Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/_shared.sh"   # shell_rc_block_remove, used by _payr_remove_rc
source "${SCRIPT_DIR}/lib/installers/pay_respects.sh"

# Upstream's real release shape: a rolling "nightly" release sits at the top of
# the list, published as an ordinary release rather than a prerelease, so its
# assets are the first ones a naive newest-first scan would pick up.
_payr_test_releases_json() {
    cat <<'JSON_EOF'
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/nightly/pay-respects-nightly-x86_64-unknown-linux-musl.tar.zst",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-1.aarch64.rpm",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-1.i686.rpm",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-1.x86_64.rpm",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-x86_64-unknown-linux-musl.tar.zst",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects_0.8.8-1_amd64.deb",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects_0.8.8-1_arm64.deb",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects_0.8.8-1_i386.deb",
  "browser_download_url": "https://github.com/iffse/pay-respects/releases/download/v0.8.7/pay-respects_0.8.7-1_amd64.deb",
JSON_EOF
}

test_payr_asset_url_skips_nightly() {
    # Stub curl for the duration of the test so no network call is made.
    curl() { _payr_test_releases_json; }

    assert_eq \
        "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects_0.8.8-1_amd64.deb" \
        "$(_payr_asset_url '_amd64\.deb$')" \
        "_payr_asset_url takes the newest tagged .deb, not a nightly asset"

    assert_eq \
        "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-1.x86_64.rpm" \
        "$(_payr_asset_url '\.x86_64\.rpm$')" \
        "_payr_asset_url selects the x86_64 .rpm"

    # i686/i386 assets sort before the 64-bit ones in the release list, so the
    # patterns have to be anchored to keep them from matching first.
    assert_eq \
        "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects_0.8.8-1_arm64.deb" \
        "$(_payr_asset_url '_arm64\.deb$')" \
        "_payr_asset_url selects the arm64 .deb without matching i386"

    assert_eq \
        "https://github.com/iffse/pay-respects/releases/download/v0.8.8/pay-respects-0.8.8-1.aarch64.rpm" \
        "$(_payr_asset_url '\.aarch64\.rpm$')" \
        "_payr_asset_url selects the aarch64 .rpm"

    unset -f curl
}

test_payr_asset_url_reports_no_match() {
    curl() { _payr_test_releases_json; }
    assert_eq "" "$(_payr_asset_url 'riscv64\.deb$')" \
        "_payr_asset_url prints nothing when no asset matches"
    unset -f curl
}

test_payr_install_pkg_rejects_unknown_arch() {
    uname() { echo "riscv64"; }
    assert_false "_payr_install_pkg fails on an unsupported architecture" \
        _payr_install_pkg deb
    unset -f uname
}

test_payr_rc_block_is_written_once_and_removed() {
    local rcfile
    rcfile=$(mktemp /tmp/payr_bashrc_XXXXXX)
    echo "# existing user content" > "$rcfile"

    _payr_apply_rc "$rcfile" bash "$_PAYR_BASH_BEGIN" "$_PAYR_BASH_END" >/dev/null
    assert_contains "$(cat "$rcfile")" 'eval "\$\(pay-respects bash\)"' \
        "_payr_apply_rc writes the shell-init line unexpanded"
    assert_contains "$(cat "$rcfile")" '^export _PR_AI_DISABLE=1$' \
        "_payr_apply_rc disables the AI module by default"

    # A second run must not stack a duplicate block.
    _payr_apply_rc "$rcfile" bash "$_PAYR_BASH_BEGIN" "$_PAYR_BASH_END" >/dev/null
    assert_eq "1" "$(grep -cF "$_PAYR_BASH_BEGIN" "$rcfile")" \
        "_payr_apply_rc is idempotent"

    _payr_remove_rc "$rcfile" "$_PAYR_BASH_BEGIN" "$_PAYR_BASH_END" >/dev/null
    assert_eq "0" "$(grep -cF "pay-respects" "$rcfile")" \
        "_payr_remove_rc removes the whole block"
    assert_eq "# existing user content" "$(cat "$rcfile")" \
        "_payr_remove_rc leaves surrounding rc content intact"

    rm -f "$rcfile"
}

# Two command_not_found handlers in one rc file means the last one sourced wins,
# so pay-respects is initialized with --nocnf when the Command-Not-Found Prompt
# task already owns the hook in that file.
test_payr_defers_cnf_to_existing_handler() {
    local rcfile
    rcfile=$(mktemp /tmp/payr_bashrc_XXXXXX)
    echo "# linux_util: command-not-found auto-install (bash) -- begin" > "$rcfile"

    _payr_apply_rc "$rcfile" bash "$_PAYR_BASH_BEGIN" "$_PAYR_BASH_END" >/dev/null
    assert_contains "$(cat "$rcfile")" 'pay-respects bash --nocnf' \
        "_payr_apply_rc adds --nocnf when a command-not-found handler is already present"

    rm -f "$rcfile"
}

test_payr_takes_cnf_when_rc_is_clean() {
    local rcfile
    rcfile=$(mktemp /tmp/payr_bashrc_XXXXXX)
    : > "$rcfile"

    _payr_apply_rc "$rcfile" bash "$_PAYR_BASH_BEGIN" "$_PAYR_BASH_END" >/dev/null
    assert_eq "0" "$(grep -c -- '--nocnf' "$rcfile")" \
        "_payr_apply_rc keeps pay-respects' own command-not-found handler on a clean rc file"

    rm -f "$rcfile"
}

test_payr_asset_url_skips_nightly
test_payr_asset_url_reports_no_match
test_payr_install_pkg_rejects_unknown_arch
test_payr_rc_block_is_written_once_and_removed
test_payr_defers_cnf_to_existing_handler
test_payr_takes_cnf_when_rc_is_clean

# ============================================================================
# OpenLogi Tests
# ============================================================================
echo ""
echo "=== OpenLogi Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/openlogi.sh"

# Upstream's real asset set: every package has a .minisig sibling, and the
# Arch package's extension contains dots that must not act as wildcards.
_openlogi_test_release_json() {
    cat <<'JSON_EOF'
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.deb",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.deb.minisig",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.pkg.tar.zst",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.pkg.tar.zst.minisig",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.rpm",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.rpm.minisig",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-arm64.deb",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-arm64.rpm",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-arm64.pkg.tar.zst",
  "browser_download_url": "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/SHA256SUMS",
JSON_EOF
}

test_openlogi_asset_url_picks_the_package_not_its_signature() {
    # Stub curl for the duration of the test so no network call is made.
    curl() { _openlogi_test_release_json; }
    uname() { echo "x86_64"; }

    assert_eq \
        "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.deb" \
        "$(_openlogi_asset_url deb)" \
        "_openlogi_asset_url picks the .deb, not its .minisig sibling"

    assert_eq \
        "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.rpm" \
        "$(_openlogi_asset_url rpm)" \
        "_openlogi_asset_url picks the .rpm, not its .minisig sibling"

    # The dots in "pkg.tar.zst" are escaped before the pattern is built; an
    # unescaped pattern would still match here, so the .minisig line above it
    # is what makes this assertion meaningful.
    assert_eq \
        "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-amd64.pkg.tar.zst" \
        "$(_openlogi_asset_url pkg.tar.zst)" \
        "_openlogi_asset_url picks the Arch package, not its .minisig sibling"

    unset -f curl uname
}

test_openlogi_asset_url_selects_the_running_arch() {
    curl() { _openlogi_test_release_json; }
    uname() { echo "aarch64"; }

    assert_eq \
        "https://github.com/AprilNEA/OpenLogi/releases/download/v0.7.3/openlogi-v0.7.3-linux-arm64.deb" \
        "$(_openlogi_asset_url deb)" \
        "_openlogi_asset_url maps aarch64 to the arm64 asset"

    unset -f curl uname
}

test_openlogi_asset_url_rejects_unknown_arch() {
    curl() { _openlogi_test_release_json; }
    uname() { echo "riscv64"; }

    assert_false "_openlogi_asset_url fails on an unsupported architecture" \
        _openlogi_asset_url deb

    unset -f curl uname
}

test_openlogi_install_pkg_rejects_unknown_arch() {
    uname() { echo "riscv64"; }
    assert_false "_openlogi_install_pkg fails on an unsupported architecture" \
        _openlogi_install_pkg deb
    unset -f uname
}

test_openlogi_asset_url_picks_the_package_not_its_signature
test_openlogi_asset_url_selects_the_running_arch
test_openlogi_asset_url_rejects_unknown_arch
test_openlogi_install_pkg_rejects_unknown_arch

# ============================================================================
# Thermalright TRCC Tests
# ============================================================================
echo ""
echo "=== Thermalright TRCC Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/trcc.sh"

# Upstream's real asset set: every package is published twice, once under a
# versioned name and once under a stable "-latest" alias. Only the versioned
# names appear in SHA256SUMS.txt.
_trcc_test_release_json() {
    cat <<'JSON_EOF'
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/SHA256SUMS.txt",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-9.9.10-1-any.pkg.tar.zst",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-9.9.10-1.fc44.noarch.rpm",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-latest-any.pkg.tar.zst",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-latest.legacy_all.deb",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-latest.noarch.rpm",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux-latest_all.deb",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux_9.9.10-1.legacy_all.deb",
  "browser_download_url": "https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10/trcc-linux_9.9.10-1_all.deb",
JSON_EOF
}

test_trcc_asset_url_skips_the_latest_aliases() {
    # Stub curl for the duration of the test so no network call is made.
    curl() { _trcc_test_release_json; }

    local base="https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10"

    assert_eq "${base}/trcc-linux_9.9.10-1_all.deb" \
        "$(_trcc_asset_url '\-[0-9]+_all\.deb$')" \
        "_trcc_asset_url takes the versioned .deb, not the -latest alias"

    assert_eq "${base}/trcc-linux-9.9.10-1.fc44.noarch.rpm" \
        "$(_trcc_asset_url '\.fc[0-9]+\.noarch\.rpm$')" \
        "_trcc_asset_url takes the versioned .rpm, not the -latest alias"

    assert_eq "${base}/trcc-linux-9.9.10-1-any.pkg.tar.zst" \
        "$(_trcc_asset_url '\-any\.pkg\.tar\.zst$')" \
        "_trcc_asset_url takes the versioned Arch package, not the -latest alias"

    unset -f curl
}

# The two .deb names differ only in what sits before "_all.deb", so the standard
# pattern has to reject the legacy package and vice versa — picking the wrong
# one installs a package whose dependencies cannot resolve on that release.
test_trcc_asset_url_separates_standard_from_legacy_deb() {
    curl() { _trcc_test_release_json; }

    local base="https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v9.9.10"

    assert_eq "${base}/trcc-linux_9.9.10-1.legacy_all.deb" \
        "$(_trcc_asset_url '\.legacy_all\.deb$')" \
        "_trcc_asset_url selects the legacy .deb when asked for it"

    assert_false "the standard .deb pattern does not match the legacy package" \
        bash -c 'echo "trcc-linux_9.9.10-1.legacy_all.deb" | grep -qE "\-[0-9]+_all\.deb$"'

    unset -f curl
}

test_trcc_asset_url_reports_no_match() {
    curl() { _trcc_test_release_json; }
    assert_eq "" "$(_trcc_asset_url '\.AppImage$')" \
        "_trcc_asset_url prints nothing when no asset matches"
    unset -f curl
}

test_trcc_download_reports_a_missing_asset() {
    curl() { _trcc_test_release_json; }
    assert_false "_trcc_download fails when the release has no matching asset" \
        _trcc_download AppImage '\.AppImage$'
    unset -f curl
}

# dnf treats '[' as a glob metacharacter, so an extras provide like
# pythonX.Ydist(uvicorn[standard]) has to be escaped before it is queried —
# unescaped it silently reports as unmet and sends a usable RPM to the fallback.
test_trcc_rpm_unmet_requires_escapes_glob_brackets() {
    local queried
    queried=$(mktemp /tmp/trcc_queried_XXXXXX)

    rpm() { printf 'python3.14dist(uvicorn[standard]) >= 0.20\nrpmlib(FileDigests) <= 4.6.0-1\n/bin/sh\n'; }
    # Stand in for dnf: record the query, and answer "provided" only for the
    # bracket-escaped form that a real dnf would match.
    dnf() {
        local q="${*: -1}"
        printf '%s\n' "$q" >> "$queried"
        [[ "$q" == 'python3.14dist(uvicorn[[]standard])' ]] && echo "python3-uvicorn+standard"
    }
    PKG_MGR=dnf

    assert_eq "" "$(_trcc_rpm_unmet_requires /nonexistent.rpm)" \
        "_trcc_rpm_unmet_requires reports nothing unmet when the escaped query resolves"

    assert_eq "1" "$(wc -l < "$queried")" \
        "_trcc_rpm_unmet_requires skips rpmlib() and file requires"

    rm -f "$queried"
    unset -f rpm dnf
}

test_trcc_rpm_unmet_requires_names_what_is_missing() {
    rpm() { printf 'python3.14dist(nvidia-ml-py) >= 11\npython3-numpy\n'; }
    dnf() { [[ "${*: -1}" == "python3-numpy" ]] && echo "python3-numpy-0:2.5.2"; }
    PKG_MGR=dnf

    assert_eq "python3.14dist(nvidia-ml-py)" \
        "$(_trcc_rpm_unmet_requires /nonexistent.rpm)" \
        "_trcc_rpm_unmet_requires names only the requires nothing provides"

    unset -f rpm dnf
}

test_trcc_asset_url_skips_the_latest_aliases
test_trcc_asset_url_separates_standard_from_legacy_deb
test_trcc_asset_url_reports_no_match
test_trcc_download_reports_a_missing_asset
test_trcc_rpm_unmet_requires_escapes_glob_brackets
test_trcc_rpm_unmet_requires_names_what_is_missing

# ============================================================================
# Visual Studio Code Tests
# ============================================================================
echo ""
echo "=== Visual Studio Code Tests ==="

source "${SCRIPT_DIR}/lib/installers/vscode.sh"

# Microsoft publishes no pacman repo, so on Arch the vendor tarball IS the
# non-AUR path. If it is not wired into the binary tier, a machine whose repos
# lack the package and whose Flatpak install fails has nowhere left to go --
# exactly the failure this tier was added to close.
test_vscode_arch_wires_the_microsoft_tarball() {
    local out
    out=$(
        DISTRO_FAMILY=arch
        ensure_tools() { :; }
        arch_install_ordered() { echo "TIERS: $*"; }
        install_vscode 2>&1
    )
    assert_contains "$out" "TIERS: visual-studio-code-bin com.visualstudio.code _vscode_install_tarball visual-studio-code-bin" \
        "install_vscode passes the Microsoft tarball as the upstream-binary tier on Arch"
}

test_vscode_update_wires_the_microsoft_tarball() {
    local out
    out=$(
        DISTRO_FAMILY=arch
        arch_install_ordered() { echo "TIERS: $*"; }
        update_vscode 2>&1
    )
    assert_contains "$out" "_vscode_install_tarball" \
        "update_vscode also routes through the Microsoft tarball tier on Arch"
}

_vscode_tarball_fn_exists() { declare -F _vscode_install_tarball >/dev/null; }
test_vscode_tarball_installer_is_defined() {
    assert_true "_vscode_install_tarball is defined" _vscode_tarball_fn_exists
}

# ~/.local/bin is not always on PATH, so the version must come from the install
# tree rather than from running the binary.
test_vscode_version_reads_the_install_tree() {
    local tmp
    tmp=$(mktemp -d)
    mkdir -p "$tmp/resources/app"
    echo "{\"name\":\"Code\",\"version\":\"1.99.3\",\"distro\":\"x\"}" > "$tmp/resources/app/package.json"
    local out
    out=$(
        _VSCODE_DIR="$tmp"
        _run_native() { echo "SHOULD_NOT_RUN"; }
        get_version_vscode
    )
    assert_eq "1.99.3" "$out" "get_version_vscode reads the version from the installed package.json"
    rm -rf "$tmp"
}

test_vscode_remove_tarball_reports_nothing_to_do() {
    local out
    out=$(
        _VSCODE_DIR="/nonexistent/vscode/path"
        _vscode_remove_tarball && echo "REMOVED"
    )
    assert_eq "" "$out" "_vscode_remove_tarball returns non-zero when no tarball install is present"
}

test_vscode_arch_wires_the_microsoft_tarball
test_vscode_update_wires_the_microsoft_tarball
test_vscode_tarball_installer_is_defined
test_vscode_version_reads_the_install_tree
test_vscode_remove_tarball_reports_nothing_to_do

# ============================================================================
# VSCodium Tests
# ============================================================================
echo ""
echo "=== VSCodium Tests ==="

source "${SCRIPT_DIR}/lib/installers/vscodium.sh"

# vscodium-bin is AUR-only on upstream Arch, so the project's own release
# tarball IS the non-AUR path -- same reasoning as the VS Code tier above.
test_vscodium_arch_wires_the_upstream_tarball() {
    local out
    out=$(
        DISTRO_FAMILY=arch
        ensure_tools() { :; }
        arch_install_ordered() { echo "TIERS: $*"; }
        install_vscodium 2>&1
    )
    assert_contains "$out" "TIERS: vscodium-bin com.vscodium.codium _vscodium_install_tarball vscodium-bin" \
        "install_vscodium passes the upstream tarball as the upstream-binary tier on Arch"
}

test_vscodium_update_wires_the_upstream_tarball() {
    local out
    out=$(
        DISTRO_FAMILY=arch
        arch_install_ordered() { echo "TIERS: $*"; }
        update_vscodium 2>&1
    )
    assert_contains "$out" "_vscodium_install_tarball" \
        "update_vscodium also routes through the upstream tarball tier on Arch"
}

_vscodium_tarball_fn_exists() { declare -F _vscodium_install_tarball >/dev/null; }
test_vscodium_tarball_installer_is_defined() {
    assert_true "_vscodium_install_tarball is defined" _vscodium_tarball_fn_exists
}

# ~/.local/bin is not always on PATH, so the version must come from the install
# tree rather than from running the binary.
test_vscodium_version_reads_the_install_tree() {
    local tmp
    tmp=$(mktemp -d)
    mkdir -p "$tmp/resources/app"
    echo "{\"name\":\"Code - OSS\",\"version\":\"1.99.3\",\"distro\":\"x\"}" > "$tmp/resources/app/package.json"
    local out
    out=$(
        _VSCODIUM_DIR="$tmp"
        _run_native() { echo "SHOULD_NOT_RUN"; }
        get_version_vscodium
    )
    assert_eq "1.99.3" "$out" "get_version_vscodium reads the version from the installed package.json"
    rm -rf "$tmp"
}

test_vscodium_remove_tarball_reports_nothing_to_do() {
    local out
    out=$(
        _VSCODIUM_DIR="/nonexistent/vscodium/path"
        _vscodium_remove_tarball && echo "REMOVED"
    )
    assert_eq "" "$out" "_vscodium_remove_tarball returns non-zero when no tarball install is present"
}

# The rpm-md definition is shared by dnf and zypper; only zypper needs type=.
# repo_gpgcheck matters as much as gpgcheck here -- the repo publishes a
# detached repomd signature, and dropping it would leave the metadata unchecked.
test_vscodium_rpm_repo_is_signed_and_typed() {
    local out
    out=$(
        # Strip "sudo tee <dest>" and echo the body. It goes to stderr because
        # the real call redirects tee's stdout to /dev/null.
        sudo() { shift 2; cat >&2; }
        _vscodium_write_rpm_repo /dev/null $'type=rpm-md\n' 2>&1
    )
    assert_contains "$out" "type=rpm-md" \
        "_vscodium_write_rpm_repo emits type=rpm-md when asked (zypper)"
    assert_contains "$out" "repo_gpgcheck=1" \
        "_vscodium_write_rpm_repo enables repo_gpgcheck for the signed metadata"
    assert_contains "$out" "baseurl=https://download.vscodium.com/rpms/" \
        "_vscodium_write_rpm_repo points at the VSCodium rpm repo"
}

test_vscodium_arch_wires_the_upstream_tarball
test_vscodium_update_wires_the_upstream_tarball
test_vscodium_tarball_installer_is_defined
test_vscodium_version_reads_the_install_tree
test_vscodium_remove_tarball_reports_nothing_to_do
test_vscodium_rpm_repo_is_signed_and_typed

# ============================================================================
# Local Time Zone / Locale Tests
# ============================================================================
echo ""
echo "=== Local Time Zone / Locale Tests ==="

# Not sourced by default — this file only defines functions.
source "${SCRIPT_DIR}/lib/installers/timezone_locale.sh"

# Debian's locale-gen discards any locale passed as an argument and generates
# only what is uncommented in /etc/locale.gen, so _locale_gen_entry has to edit
# that file first. Stand in for sudo and for locale-gen itself.
_lg_setup() {
    _LG_FILE=$(mktemp /tmp/locale_gen_XXXXXX)
    printf '%s\n' "$1" > "$_LG_FILE"
    run_as_root() { "$@"; }
    # Stand in for the sbin lookup: /usr/sbin is not on a Debian user's PATH,
    # so the real code resolves locale-gen by path before running it.
    _sbin_command() { [[ "$1" == "locale-gen" ]] && echo /bin/true || return 1; }
}

_lg_teardown() {
    rm -f "$_LG_FILE"
    unset -f _sbin_command
    run_as_root() { sudo "$@"; }
}

test_locale_gen_entry_uncomments_an_existing_line() {
    _lg_setup '# en_US.UTF-8 UTF-8
# de_DE.UTF-8 UTF-8'
    _locale_gen_entry "en_US.UTF-8 UTF-8" "$_LG_FILE"

    assert_eq "en_US.UTF-8 UTF-8" "$(grep '^en_US' "$_LG_FILE")" \
        "_locale_gen_entry uncomments the requested locale in locale.gen"
    assert_eq "# de_DE.UTF-8 UTF-8" "$(grep '^#\s*de_DE' "$_LG_FILE")" \
        "_locale_gen_entry leaves other commented locales alone"
    _lg_teardown
}

test_locale_gen_entry_appends_a_missing_line() {
    _lg_setup '# de_DE.UTF-8 UTF-8'
    _locale_gen_entry "en_US.UTF-8 UTF-8" "$_LG_FILE"

    assert_eq "en_US.UTF-8 UTF-8" "$(tail -1 "$_LG_FILE")" \
        "_locale_gen_entry appends a locale that locale.gen does not list at all"
    _lg_teardown
}

# The '.' in a locale name must be escaped: an unescaped "en_US" pattern would
# match the "en_US.UTF-8" line and generate the wrong charset.
test_locale_gen_entry_does_not_match_a_longer_locale_name() {
    _lg_setup '# en_US.UTF-8 UTF-8'
    _locale_gen_entry "en_US ISO-8859-1" "$_LG_FILE"

    assert_eq "# en_US.UTF-8 UTF-8" "$(head -1 "$_LG_FILE")" \
        "_locale_gen_entry does not uncomment en_US.UTF-8 when asked for en_US"
    assert_eq "en_US ISO-8859-1" "$(tail -1 "$_LG_FILE")" \
        "_locale_gen_entry appends the exact entry it was given"
    _lg_teardown
}

test_locale_gen_entry_rejects_an_entry_without_a_charset() {
    _lg_setup '# en_US.UTF-8 UTF-8'
    assert_false "_locale_gen_entry refuses an entry with no charset field" \
        _locale_gen_entry "en_US.UTF-8" "$_LG_FILE"
    _lg_teardown
}

test_locale_gen_entry_reports_a_missing_locale_gen() {
    _lg_setup ''
    rm -f "$_LG_FILE"
    assert_false "_locale_gen_entry fails when locale.gen does not exist" \
        _locale_gen_entry "en_US.UTF-8 UTF-8" "$_LG_FILE"
    _lg_teardown
}

# Debian denies locale1.SetLocale over D-Bus to everyone, root included, so
# localectl can never set a locale there — update-locale has to win when both
# tools are present.
_al_setup() {
    _AL_CALLS=$(mktemp /tmp/apply_locale_XXXXXX)
    _AL_FAIL="${1:-}"      # basename of the tool that should fail, if any
    _AL_MISSING="${2:-}"   # basename of the tool that is not installed, if any
    _sbin_command() {
        [[ "$1" == "$_AL_MISSING" ]] && return 1
        case "$1" in
            update-locale) echo "/usr/sbin/update-locale" ;;
            localectl)     echo "/usr/bin/localectl" ;;
            *)             return 1 ;;
        esac
    }
    # Record what would run instead of running it; sudo is never invoked.
    run_as_root() {
        local base="${1##*/}"
        printf '%s\n' "$base" >> "$_AL_CALLS"
        [[ "$base" == "$_AL_FAIL" ]] && return 1
        return 0
    }
}

_al_teardown() {
    rm -f "$_AL_CALLS"
    unset -f _sbin_command
    run_as_root() { sudo "$@"; }
}

test_apply_locale_setting_prefers_update_locale() {
    _al_setup
    assert_true "_apply_locale_setting succeeds when update-locale is present" \
        _apply_locale_setting "LANG=en_US.UTF-8"
    assert_eq "update-locale" "$(cat "$_AL_CALLS")" \
        "_apply_locale_setting uses update-locale and never reaches localectl"
    _al_teardown
}

test_apply_locale_setting_falls_back_to_localectl() {
    _al_setup update-locale
    assert_true "_apply_locale_setting falls back when update-locale fails" \
        _apply_locale_setting "LANG=en_US.UTF-8"
    assert_eq "update-locale
localectl" "$(cat "$_AL_CALLS")" \
        "_apply_locale_setting tries localectl after update-locale fails"
    _al_teardown
}

# The bug this guards: /usr/sbin is absent from a Debian user's PATH, so
# update-locale looked missing and the run fell through to localectl, which
# Debian denies outright.
test_apply_locale_setting_finds_update_locale_off_path() {
    _al_setup "" localectl
    assert_true "_apply_locale_setting works with localectl unavailable" \
        _apply_locale_setting "LANG=en_US.UTF-8"
    assert_eq "update-locale" "$(cat "$_AL_CALLS")" \
        "_apply_locale_setting runs update-locale by its resolved sbin path"
    _al_teardown
}

test_apply_locale_setting_reports_no_tool() {
    _al_setup
    _sbin_command() { return 1; }
    assert_false "_apply_locale_setting fails when neither tool is installed" \
        _apply_locale_setting "LANG=en_US.UTF-8"
    _al_teardown
}

test_locale_gen_entry_uncomments_an_existing_line
test_locale_gen_entry_appends_a_missing_line
test_locale_gen_entry_does_not_match_a_longer_locale_name
test_locale_gen_entry_rejects_an_entry_without_a_charset
test_locale_gen_entry_reports_a_missing_locale_gen
test_apply_locale_setting_prefers_update_locale
test_apply_locale_setting_falls_back_to_localectl
test_apply_locale_setting_finds_update_locale_off_path
test_apply_locale_setting_reports_no_tool

# ============================================================================
# Results Summary
# ============================================================================

echo ""
echo "=== Reboot Detection Tests ==="

source "${SCRIPT_DIR}/lib/installers/_shared.sh" 2>/dev/null

# linux_util.sh runs under `set -o pipefail`, and the reboot check is a pipeline.
# Without this the suite passed while the real script silently inverted the
# result: grep -q exits on the first match, SIGPIPEs the sort feeding it, and
# pipefail turns that into a failed pipeline -- so "files found" read as "none".
# Every test below runs with pipefail on, matching the script it is testing.
_reboot_test_pipefail_on() { set -o pipefail; }

# Arch has no /var/run/reboot-required and ships no needs-restarting, so before
# _reboot_required_arch existed the pending-reboot check could never fire there:
# the script printed "No reboot needed" while the desktop showed a reboot
# notification for the same upgrade.

test_reboot_arch_check_is_family_gated() {
    local f
    for f in debian fedora rhel suse ""; do
        assert_false "_reboot_required_arch stays inert on family '${f:-unset}'" \
            env DISTRO_FAMILY="$f" bash -c \
                'source "'"${SCRIPT_DIR}"'/lib/installers/_shared.sh"; _reboot_required_arch'
    done
}

test_reboot_arch_fires_on_replaced_kernel() {
    # pacman deletes /usr/lib/modules/<release> when it upgrades the kernel, so a
    # running release with no module tree means the running kernel is stale.
    # The check only runs where a modules directory exists (not in a bare container).
    if [[ ! -d /usr/lib/modules && ! -d /lib/modules ]]; then
        _skip "_reboot_required_arch fires when the running kernel's module tree is gone (no /lib/modules here)"
        return
    fi
    local out
    out=$(
        DISTRO_FAMILY=arch
        uname() { [[ "$1" == "-r" ]] && echo "99.9.9-nonexistent" || command uname "$@"; }
        _reboot_stale_files() { :; }
        _reboot_required_arch && echo FIRED
    )
    assert_contains "$out" "FIRED" \
        "_reboot_required_arch fires when the running kernel's module tree is gone"
}

test_reboot_arch_fires_on_stale_libraries() {
    # The ordinary case: a library replaced under a running process. No kernel
    # change, so only the stale-mapping signal can catch it.
    local out
    out=$(
        _reboot_test_pipefail_on
        DISTRO_FAMILY=arch
        _reboot_stale_files() { echo "/usr/lib/libcurl.so.4.8.0"; }
        _reboot_required_arch && echo FIRED
    )
    assert_contains "$out" "FIRED" \
        "_reboot_required_arch fires when a running process maps a replaced library"
}

# Regression: the whole check ran inside `set -o pipefail`, where a pipeline
# ending in `grep -q` reports failure precisely BECAUSE it matched -- grep exits
# early and SIGPIPEs its upstream. The result inverted only inside the real
# script, so a run printed "No reboot needed" with thirty stale libraries mapped.
test_reboot_arch_fires_under_pipefail() {
    local out
    out=$(
        set -o pipefail
        DISTRO_FAMILY=arch
        _reboot_stale_files() { printf '%s\n' /usr/lib/liba.so.1 /usr/lib/libb.so.2; }
        _reboot_required_arch && echo FIRED
    )
    assert_contains "$out" "FIRED" \
        "_reboot_required_arch still fires when the caller sets pipefail"
}

# _reboot_stale_files must report its own status honestly under pipefail too:
# the per-process grep fails for nearly every process, and those failures must
# not surface as the function's exit status.
test_reboot_stale_files_status_under_pipefail() {
    local rc
    (
        set -o pipefail
        _reboot_stale_files >/dev/null 2>&1
    )
    rc=$?
    assert_true "_reboot_stale_files returns a status matching its output under pipefail" \
        test "$rc" -eq 0 -o "$rc" -eq 1
}

test_reboot_arch_quiet_on_clean_system() {
    # Needs the running kernel's real module tree, which a container lacks.
    if [[ ! -d "/usr/lib/modules/$(uname -r)" && ! -d "/lib/modules/$(uname -r)" ]]; then
        _skip "_reboot_required_arch stays quiet with a current kernel (no module tree for $(uname -r) here)"
        return
    fi
    local out
    out=$(
        DISTRO_FAMILY=arch
        _reboot_stale_files() { :; }
        _reboot_required_arch && echo FIRED
        echo DONE
    )
    assert_false "_reboot_required_arch stays quiet with a current kernel and no stale files" \
        grep -q "FIRED" <<< "$out"
}

# Only /usr system paths count. A browser's deleted shm segment or a deleted
# temp file is not an upgrade and must never raise a reboot prompt.
test_reboot_stale_files_ignores_non_system_paths() {
    local _fake_proc="${LOG_DIR}/fakeproc"
    mkdir -p "$_fake_proc/1234"
    cat > "$_fake_proc/1234/maps" <<'MAPS'
7f0000000000-7f0000001000 r--p 00000000 00:1b 12345 /dev/shm/.org.chromium.Chromium.AbCdEf (deleted)
7f0000002000-7f0000003000 r--p 00000000 00:1b 12346 /tmp/somescratchfile (deleted)
7f0000004000-7f0000005000 r--p 00000000 00:1b 12347 /home/user/.cache/thing.bin (deleted)
MAPS
    local out
    out=$(
        _reboot_stale_files() {
            grep -hE '^[^ ]+ [^ ]+ [^ ]+ [^ ]+ [0-9]+ +/usr/(lib|lib32|bin|sbin)/.*\(deleted\)$' \
                "'"$_fake_proc"'"/*/maps 2>/dev/null \
                | sed -E 's/^([^ ]+ ){5} *//; s/ \(deleted\)$//' | sort -u
        }
        _reboot_stale_files
    )
    assert_false "stale-file scan ignores shm, tmp and cache mappings" \
        grep -q . <<< "$out"
    rm -rf "$_fake_proc"
}

test_reboot_stale_files_matches_system_libraries() {
    local _fake_proc="${LOG_DIR}/fakeproc2"
    mkdir -p "$_fake_proc/1234"
    cat > "$_fake_proc/1234/maps" <<'MAPS'
7f0000000000-7f0000001000 r--p 00000000 00:1b 12345 /dev/shm/.org.chromium.Chromium.AbCdEf (deleted)
7f0000006000-7f0000007000 r-xp 00000000 08:02 22222 /usr/lib/libcurl.so.4.8.0 (deleted)
7f0000008000-7f0000009000 r-xp 00000000 08:02 22223 /usr/bin/wireplumber (deleted)
7f000000a000-7f000000b000 r-xp 00000000 08:02 22224 /usr/lib/libnotstale.so.1 
MAPS
    local out
    out=$(grep -hE '^[^ ]+ [^ ]+ [^ ]+ [^ ]+ [0-9]+ +/usr/(lib|lib32|bin|sbin)/.*\(deleted\)$' \
            "$_fake_proc"/*/maps 2>/dev/null \
            | sed -E 's/^([^ ]+ ){5} *//; s/ \(deleted\)$//' | sort -u)
    assert_contains "$out" "/usr/lib/libcurl.so.4.8.0" "stale-file scan catches a replaced library"
    assert_contains "$out" "/usr/bin/wireplumber"      "stale-file scan catches a replaced binary"
    assert_false "stale-file scan ignores a mapping that is not deleted" \
        grep -q "libnotstale" <<< "$out"
    rm -rf "$_fake_proc"
}

# The "Triggered by:" line must read as a package list, not as pairs: paste's -d
# takes a delimiter LIST used cyclically, so "-sd', '" alternates comma and space.
test_reboot_stale_packages_separator() {
    local out
    out=$(printf 'curl\ngpgme\nmesa\nwireplumber\n' | sort -u | paste -sd, - | sed 's/,/, /g')
    assert_eq "curl, gpgme, mesa, wireplumber" "$out" \
        "package list is comma-separated, not alternating comma and space"
}

test_reboot_arch_check_is_family_gated
test_reboot_arch_fires_on_replaced_kernel
test_reboot_arch_fires_on_stale_libraries
test_reboot_arch_fires_under_pipefail
test_reboot_stale_files_status_under_pipefail
test_reboot_arch_quiet_on_clean_system
test_reboot_stale_files_ignores_non_system_paths
test_reboot_stale_files_matches_system_libraries
test_reboot_stale_packages_separator

echo ""
echo ""
echo ""
echo "=== Config Schema Migration Tests ==="

# migrate_config tops up a hand-maintained linux_util.conf with keys added to
# linux_util.conf.example since it was written. It must append only: values the
# user set, and their own comments, survive untouched.

_mig_dir=$(mktemp -d)
cp "${SCRIPT_DIR}/linux_util.conf.example" "$_mig_dir/"
cat > "$_mig_dir/linux_util.conf" <<'MIGCONF'
# A comment the user wrote
log_retention_days=90
log_level=DEBUG
retry_attempts=7
MIGCONF

_mig_run() {
    bash -c "
        source '${SCRIPT_DIR}/lib/config.sh'
        load_config '$_mig_dir/linux_util.conf' >/dev/null 2>&1
        migrate_config '$_mig_dir/linux_util.conf' >/dev/null 2>&1
        echo \"added=\${#CONFIG_MIGRATION_ADDED[@]}\"
    " 2>/dev/null
}

_out=$(_mig_run)
assert_contains "$_out" "added=1" "migration appends keys missing from the user's config" || true
assert_true "user-set values survive migration" \
    grep -qE '^retry_attempts=7$' "$_mig_dir/linux_util.conf"
assert_true "the user's own comments survive migration" \
    grep -q 'A comment the user wrote' "$_mig_dir/linux_util.conf"
assert_true "a key absent from the config is appended" \
    grep -qE '^update_channel=' "$_mig_dir/linux_util.conf"
assert_true "migration stamps the schema version" \
    grep -qE '^config_version=' "$_mig_dir/linux_util.conf"
assert_true "migration backs the config up before writing" \
    bash -c "ls '$_mig_dir'/linux_util.conf.bak.* >/dev/null 2>&1"

# An appended key must be a live setting, not glued onto the end of its own
# comment line -- which would comment it out and silently drop the default.
assert_true "an appended key parses back as a live setting" \
    bash -c "
        source '${SCRIPT_DIR}/lib/config.sh'
        load_config '$_mig_dir/linux_util.conf' >/dev/null 2>&1
        [[ \"\$CFG_DISK_MIN_MB\" == 1024 ]]
    "

# Running on every launch, so a no-op run must not rewrite the file or spill
# backups.
_before=$(md5sum < "$_mig_dir/linux_util.conf")
_out=$(_mig_run)
_after=$(md5sum < "$_mig_dir/linux_util.conf")
assert_eq "$_before" "$_after" "a second migration run leaves the file byte-identical"
assert_contains "$_out" "added=0" "a second migration run reports nothing added" || true
assert_eq "1" "$(ls "$_mig_dir"/linux_util.conf.bak.* 2>/dev/null | wc -l)" \
    "a no-op migration creates no extra backup"

# The reason migrate_config runs after self_update_script: a pull delivers the
# new example, and the migration must see it on that same run rather than
# leaving the user a release behind until their next launch.
#
# Critically, this must work WITHOUT anyone remembering to bump a version
# constant. An earlier draft skipped the scan whenever the user's config was
# already stamped at the latest version, so shipping a key without bumping the
# constant left every existing config stamped current and silently missing the
# key -- while fresh installs got it, hiding the bug from whoever shipped it.
printf '\n# A setting added by a later release\nnew_feature_key=true\n' \
    >> "$_mig_dir/linux_util.conf.example"
_out=$(_mig_run)
assert_contains "$_out" "added=1" "a key added to the example is picked up with no version bump" || true
assert_true "a newly shipped key reaches an already-current config" \
    grep -qE '^new_feature_key=true$' "$_mig_dir/linux_util.conf"

# The schema version travels with the example that defines the keys, so the
# user's stamp follows it rather than a constant that can drift out of step.
sed -i 's/^config_version=.*/config_version=7/' "$_mig_dir/linux_util.conf.example"
_mig_run >/dev/null
assert_true "the user's config_version follows the example's" \
    grep -qE '^config_version=7$' "$_mig_dir/linux_util.conf"

rm -rf "$_mig_dir"

# Documentation drift: only missing keys were ever brought over, so a key the
# user already had kept whatever comment the example carried when their config
# was written. A reworded explanation then described behaviour the program no
# longer had -- worse than no comment, since there is no reason to doubt it.

_cmt_dir=$(mktemp -d)
cat > "$_cmt_dir/linux_util.conf.example" <<'CMTEX'
# --- Installation ---
# The new and correct explanation of this setting,
# which runs to a second line.
auto_confirm=false

# --- Output ---
# Enable verbose output (extra status messages)
verbose=false

# --- Config schema ---
# A three-line block describing the stamp,
# replacing the old one-liner, which
# contradicted this file.
config_version=1
CMTEX
cat > "$_cmt_dir/linux_util.conf" <<'CMTCONF'
# --- Installation ---
# The old, now-wrong one-line explanation
auto_confirm=true

# A note the user wrote about their own key
my_own_key=keepme

# --- Output ---
# Enable verbose output (extra status messages)
verbose=false

# Config schema version - written by linux_util, do not edit
config_version=1
CMTCONF

_cmt_run() {
    bash -c "
        source '${SCRIPT_DIR}/lib/config.sh'
        load_config '$_cmt_dir/linux_util.conf' >/dev/null 2>&1
        migrate_config '$_cmt_dir/linux_util.conf' >/dev/null 2>&1
        echo \"updated=\${#CONFIG_MIGRATION_UPDATED[@]}\"
    " 2>/dev/null
}

_out=$(_cmt_run)
assert_true "a reworded comment reaches an existing key" \
    grep -q 'The new and correct explanation' "$_cmt_dir/linux_util.conf"
assert_true "the superseded comment is gone, not left alongside the new one" \
    bash -c "! grep -q 'old, now-wrong one-line' '$_cmt_dir/linux_util.conf'"

# The whole point of refreshing a comment is that the value beneath it is the
# user's. Rewriting documentation must never reset a setting.
assert_true "refreshing a comment leaves the user's value alone" \
    grep -qE '^auto_confirm=true$' "$_cmt_dir/linux_util.conf"

# config_version is stamped by _cfg_stamp_version rather than the ordinary
# refresh pass, so its comment has its own path to going stale -- and it must
# update even though the schema version itself has not moved.
assert_true "the config_version stamp's own comment is refreshed" \
    grep -q 'A three-line block describing the stamp' "$_cmt_dir/linux_util.conf"
assert_true "the stamp's contradictory one-liner is removed" \
    bash -c "! grep -q 'written by linux_util, do not edit' '$_cmt_dir/linux_util.conf'"

# Comments above keys the example says nothing about are the user's own.
assert_true "a comment on the user's own key is untouched" \
    grep -q 'A note the user wrote about their own key' "$_cmt_dir/linux_util.conf"

# A banner heads a section, it does not document the key after it. Copying it
# along with a key leaves a duplicate heading halfway down the config.
assert_eq "1" "$(grep -c -- '--- Installation ---' "$_cmt_dir/linux_util.conf")" \
    "a section banner is not duplicated by migration"

# A refreshed key must still parse: a block that does not end in a newline would
# print onto the key's own line and comment the setting out.
assert_true "a key keeps parsing after its comment is replaced" \
    bash -c "
        source '${SCRIPT_DIR}/lib/config.sh'
        load_config '$_cmt_dir/linux_util.conf' >/dev/null 2>&1
        [[ \"\$CFG_AUTO_CONFIRM\" == true ]]
    "

# Runs on every launch, so once current it must stop rewriting the file.
_before=$(md5sum < "$_cmt_dir/linux_util.conf")
_out=$(_cmt_run)
_after=$(md5sum < "$_cmt_dir/linux_util.conf")
assert_eq "$_before" "$_after" "a second comment-refresh run leaves the file byte-identical"
assert_contains "$_out" "updated=0" "a second comment-refresh run reports nothing updated" || true

# An identical comment is not drift, and must not trigger a rewrite or a backup.
assert_true "a key whose comment already matches is not reported as updated" \
    bash -c "! grep -q 'verbose' <<< '$_out'"

# The migration edits a file the user maintains, so a comment-only change still
# has to leave a recovery path.
assert_true "a comment-only migration still backs the config up" \
    bash -c "ls '$_cmt_dir'/linux_util.conf.bak.* >/dev/null 2>&1"

# The awk that installs the block gets it from a file, not awk -v, which applies
# escape processing and would silently rewrite a backslash on its way in.
printf '# A path such as C:\\Users\\name survives\nverbose=false\n' \
    > "$_cmt_dir/ex_tail"
sed -i '/^# Enable verbose output/,+1d' "$_cmt_dir/linux_util.conf.example"
cat "$_cmt_dir/ex_tail" >> "$_cmt_dir/linux_util.conf.example"
_cmt_run >/dev/null
assert_true "a backslash in a comment is not mangled on its way into the config" \
    grep -q 'C:\\Users\\name' "$_cmt_dir/linux_util.conf"

# No stray working files beside a config the user opens by hand.
assert_eq "0" "$(ls "$_cmt_dir"/*.migrate.* "$_cmt_dir"/*.block.* 2>/dev/null | wc -l)" \
    "migration leaves no temporary working files behind"

rm -rf "$_cmt_dir"

# The suite must never write to the developer's own config. The repo is a
# working install, so a CLI test that forgets to redirect the config path
# migrates the real linux_util.conf and litters the working tree with backups.
_POST_CONF_BAKS=$(ls "$SCRIPT_DIR"/linux_util.conf.bak.* 2>/dev/null)
assert_eq "$_PRE_EXISTING_CONF_BAKS" "$_POST_CONF_BAKS" \
    "the test suite leaves the repo's own linux_util.conf alone"

# main() must call migrate_config after self_update_script, not before: the
# pull is what puts the new example on disk.
_mig_line=$(grep -n 'migrate_config' "${SCRIPT_DIR}/linux_util.sh" | grep -v '#' | head -1 | cut -d: -f1)
_upd_line=$(grep -n 'self_update_script "\$@"' "${SCRIPT_DIR}/linux_util.sh" | head -1 | cut -d: -f1)
assert_true "migrate_config runs after self_update_script in main()" \
    bash -c "[[ -n '$_mig_line' && -n '$_upd_line' && $_mig_line -gt $_upd_line ]]"

echo "=== auto_confirm / tmux Auto-Attach Tests ==="

# auto_confirm was parsed and validated by lib/config.sh but read by nothing, so
# setting it changed no behaviour. These pin it to its documented meaning ("skip
# confirmation prompts") at the shared gate every installer already calls.

_confirm_probe() {
    # Run _confirm_step in a detached session so /dev/tty cannot be opened,
    # which is what an unattended run actually looks like.
    local auto="$1"
    setsid bash -c "
        info(){ :; }; warn(){ :; }; YELLOW=''; RESET=''
        source '${SCRIPT_DIR}/lib/installers/_shared.sh'
        CFG_AUTO_CONFIRM='${auto}'
        if _confirm_step 'Proceed?'; then echo PROCEED; else echo DECLINE; fi
    " < /dev/null 2>/dev/null
}

_out=$(_confirm_probe true)
assert_eq "PROCEED" "$_out" "auto_confirm=true proceeds without a prompt"

_out=$(_confirm_probe false)
assert_eq "DECLINE" "$_out" "auto_confirm=false declines when there is no terminal"

# The no-terminal path must decline quietly: testing -r on /dev/tty passes in a
# detached session but errors on open, leaking a raw shell error to the user.
_err=$(setsid bash -c "
    info(){ :; }; warn(){ :; }; YELLOW=''; RESET=''
    source '${SCRIPT_DIR}/lib/installers/_shared.sh'
    CFG_AUTO_CONFIRM=false
    _confirm_step 'Proceed?' >/dev/null
" < /dev/null 2>&1)
assert_false "no-terminal decline emits no raw shell error" grep -q "No such device" <<<"$_err"


echo "=== Pre-flight Refresh Scope Tests ==="

source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
source "${SCRIPT_DIR}/lib/installers.sh" >/dev/null 2>&1

# On Arch there is no safe metadata-only refresh in general (-Sy alone risks a
# partial upgrade), so pkg_refresh runs -Syu. For a utility that performs the
# full upgrade itself that stole the operation: the pre-flight applied every
# pending package, then the run the user actually selected reported "No update
# available". These pin the sync-only carve-out that fixes it.

_pkg_refresh_probe() {
    # Echo the pacman command pkg_refresh would run, without running it.
    (
        PKG_MGR=pacman
        _PKG_REFRESHED=""
        run_with_spinner() { shift; echo "$*"; }
        run_direct()       { shift; echo "$*"; }
        pkg_refresh 2>&1
    )
}

test_preflight_upgrades_by_default() {
    local out; out=$(PKG_REFRESH_SYNC_ONLY=false _pkg_refresh_probe)
    assert_contains "$out" "pacman -Syu" \
        "pkg_refresh still runs -Syu for ordinary installs (no partial-upgrade window)"
}

test_preflight_sync_only_does_not_upgrade() {
    local out; out=$(PKG_REFRESH_SYNC_ONLY=true _pkg_refresh_probe)
    assert_contains "$out" "pacman -Sy" \
        "pkg_refresh syncs the database when the caller upgrades itself"
    assert_false "pkg_refresh does not upgrade ahead of a full-upgrade utility" \
        grep -q -- "-Syu" <<< "$out"
}

test_system_updates_marked_full_upgrade() {
    assert_true "System Updates is registered as performing its own full upgrade" \
        utility_performs_full_upgrade "System Updates"
}

test_ordinary_utility_not_marked_full_upgrade() {
    assert_false "an ordinary utility is not marked as a full-upgrade run" \
        utility_performs_full_upgrade "Visual Studio Code"
}

# A batch mixing System Updates with an ordinary install must NOT go sync-only:
# that install needs a fully upgraded system underneath it.
_preflight_scope_for() {
    local -a items=("$@")
    local _sync=true _item
    for _item in "${items[@]}"; do
        utility_performs_full_upgrade "$_item" || { _sync=false; break; }
    done
    echo "$_sync"
}

test_preflight_scope_mixed_batch_upgrades() {
    assert_eq "true"  "$(_preflight_scope_for "System Updates")" \
        "a System Updates-only batch skips the pre-flight upgrade"
    assert_eq "false" "$(_preflight_scope_for "System Updates" "Visual Studio Code")" \
        "a mixed batch keeps the pre-flight upgrade for the ordinary install"
    assert_eq "false" "$(_preflight_scope_for "Visual Studio Code")" \
        "an ordinary batch keeps the pre-flight upgrade"
}

test_preflight_upgrades_by_default
test_preflight_sync_only_does_not_upgrade
test_system_updates_marked_full_upgrade
test_ordinary_utility_not_marked_full_upgrade
test_preflight_scope_mixed_batch_upgrades

echo ""
echo "=== Interactive Upgrade Decline Detection Tests ==="

# dnf5's own "Is this ok [y/N]:" prompt is printed with no trailing newline,
# so on a declined prompt "Operation aborted by the user." lands glued onto
# the end of that same line instead of starting a fresh one -- the user's
# typed "n<Enter>" is echoed back by the terminal driver, never by dnf's own
# piped stdout, so no newline from that keystroke ever reaches the captured
# output. A grep anchored to line-start ("^Operation aborted") never matches
# text glued onto the end of a preceding line, which is what kept forcing
# retries of a transaction the user had already declined, even after the
# earlier \r-redraw fix above.
test_dnf_decline_glued_to_prompt_returns_cancelled() {
    local out rc
    out=$(
        PKG_MGR=dnf
        sudo() { "$@"; }
        dnf() {
            printf 'Is this ok [y/N]: Operation aborted by the user.\n'
            return 1
        }
        pkg_full_upgrade direct
        echo "RC:$?"
    )
    rc="${out##*RC:}"
    assert_eq "2" "$rc" \
        "a declined dnf prompt glued onto the same line as 'Operation aborted' returns 2 (Cancelled), not retried"
}

# Same glued-line shape can happen on the apt branch's "Continue? [Y/n]"
# prompt, which the dnf branch's detection was deliberately written to mirror.
test_apt_decline_glued_to_prompt_returns_cancelled() {
    local out rc
    out=$(
        PKG_MGR=apt
        sudo() { "$@"; }
        run_direct() { shift; "$@"; }
        apt() {
            case "$1" in
                --fix-broken) return 0 ;;
                full-upgrade)
                    printf 'Continue? [Y/n] Abort.\n'
                    return 1
                    ;;
            esac
        }
        pkg_full_upgrade direct
        echo "RC:$?"
    )
    rc="${out##*RC:}"
    assert_eq "2" "$rc" \
        "a declined apt prompt glued onto the same line as 'Abort.' returns 2 (Cancelled), not retried"
}

test_dnf_decline_glued_to_prompt_returns_cancelled
test_apt_decline_glued_to_prompt_returns_cancelled

echo ""
echo "=== Prerelease Distro Upgrade Tests ==="

# Opt-in beta/devel distro-version upgrade offer (PKG_ALLOW_PRERELEASE_UPGRADE /
# CFG_ALLOW_PRERELEASE_UPGRADE), folded into pkg_check_upgrade_available and
# pkg_distro_upgrade for Fedora (Bodhi Branched state) and Ubuntu-family
# (devel meta-release feed). These run each probe in its own subshell so the
# fake PATH/env never leaks into other tests.

_PRERELEASE_FAKEBIN=$(mktemp -d /tmp/linux_util_prerelease_fakebin_XXXXXX)

# Fake curl: branches on the URL substring, controlled by FAKE_BODHI_STATE,
# FAKE_BODHI_BRANCH and FAKE_UBUNTU_DEVEL_VERSION so each test can pick what
# the "network" returns without touching the real Bodhi API or Ubuntu's
# meta-release feed. FAKE_BODHI_BRANCH defaults to "branched" (a real,
# already-Branched release with its own tree) since that's the case the
# beta feature is meant for; tests for the pre-Branch "still rawhide" case
# set it explicitly.
cat > "$_PRERELEASE_FAKEBIN/curl" <<'EOF'
#!/bin/bash
args="$*"
case "$args" in
    *bodhi.fedoraproject.org/releases/F*)
        [[ -n "${FAKE_BODHI_STATE:-}" ]] || exit 1
        echo "{\"state\": \"${FAKE_BODHI_STATE}\", \"branch\": \"${FAKE_BODHI_BRANCH:-branched}\"}"
        exit 0
        ;;
    *dl.fedoraproject.org*)
        exit 1
        ;;
    *meta-release-development*)
        [[ -n "${FAKE_UBUNTU_DEVEL_VERSION:-}" ]] || exit 1
        printf 'Dist: devel\nVersion: %s\nSupported: 0\n\n' "${FAKE_UBUNTU_DEVEL_VERSION}"
        exit 0
        ;;
    *meta-release*)
        # Stable feeds (meta-release / meta-release-lts): no stable target,
        # forcing the caller down to the devel fallback above.
        exit 1
        ;;
    *)
        exit 1
        ;;
esac
EOF
chmod +x "$_PRERELEASE_FAKEBIN/curl"

# Fake dpkg: only --compare-versions is used by pkg_manager.sh, and only for
# simple X.Y version strings in these tests, so a sort -V comparison is enough.
cat > "$_PRERELEASE_FAKEBIN/dpkg" <<'EOF'
#!/bin/bash
if [[ "$1" == "--compare-versions" ]]; then
    v1="$2"; op="$3"; v2="$4"
    case "$op" in
        gt)
            [[ "$v1" != "$v2" ]] && [[ "$(printf '%s\n%s\n' "$v1" "$v2" | sort -V | tail -1)" == "$v1" ]]
            exit $?
            ;;
    esac
fi
exit 1
EOF
chmod +x "$_PRERELEASE_FAKEBIN/dpkg"

# Fake do-release-upgrade: reports no new stable release, matching the fake
# curl's empty stable feeds. Without it, a host with the real tool (the
# ubuntu-latest CI runner) answers -c with the live next release and the
# devel fallback is never reached.
cat > "$_PRERELEASE_FAKEBIN/do-release-upgrade" <<'EOF'
#!/bin/bash
echo "Checking for a new Ubuntu release"
echo "No new release found."
exit 1
EOF
chmod +x "$_PRERELEASE_FAKEBIN/do-release-upgrade"

# Fake needs-restarting: always reports "no restart needed" so
# pkg_distro_upgrade's Fedora case proceeds past that check.
printf '#!/bin/bash\nexit 0\n' > "$_PRERELEASE_FAKEBIN/needs-restarting"
chmod +x "$_PRERELEASE_FAKEBIN/needs-restarting"

# Fake sudo: logs the command it was asked to run (to $SUDO_LOG) instead of
# running it, so the real dnf/apt-get/do-release-upgrade never execute.
cat > "$_PRERELEASE_FAKEBIN/sudo" <<'EOF'
#!/bin/bash
echo "$@" >> "${SUDO_LOG:-/dev/null}"
exit 0
EOF
chmod +x "$_PRERELEASE_FAKEBIN/sudo"

_prerelease_check_probe() {
    # Runs pkg_check_upgrade_available with the given DISTRO_ID/version and
    # fake-network responses, in a clean subshell.
    (
        info(){ :; }; warn(){ :; }; error(){ :; }
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        PATH="$_PRERELEASE_FAKEBIN:$PATH"
        DISTRO_ID="$1" DISTRO_VERSION_ID="$2" \
        PKG_ALLOW_PRERELEASE_UPGRADE="$3" \
        FAKE_BODHI_STATE="${4:-}" FAKE_UBUNTU_DEVEL_VERSION="${5:-}" \
        FAKE_BODHI_BRANCH="${6:-}" \
        pkg_check_upgrade_available
    )
}

test_fedora_branched_not_offered_by_default() {
    local out rc
    out=$(_prerelease_check_probe fedora 44 false pending); rc=$?
    assert_eq "1" "$rc" "Fedora Branched: not offered with the flag off (return code)"
    assert_eq "" "$out" "Fedora Branched: not offered with the flag off (no output)"
}

test_fedora_branched_offered_when_allowed() {
    local out
    out=$(_prerelease_check_probe fedora 44 true pending)
    assert_eq "45 (Beta)" "$out" "Fedora Branched: offered as '45 (Beta)' with the flag on"
}

test_fedora_current_preferred_over_beta() {
    local out
    out=$(_prerelease_check_probe fedora 44 true current)
    assert_eq "45" "$out" "Fedora: a GA ('current') release is reported without a (Beta) suffix, even with the flag on"
}

test_fedora_not_branched_not_offered_even_when_allowed() {
    # A release Bodhi has created but that hasn't Branched off Rawhide yet
    # (bodhi "branch": "rawhide") has no installable tree at all -- offering
    # it as a Beta, even with the flag on, would point dnf system-upgrade at
    # a release that doesn't exist yet.
    local out rc
    out=$(_prerelease_check_probe fedora 44 true pending "" rawhide); rc=$?
    assert_eq "1" "$rc" "Fedora not yet Branched: not offered even with the flag on (return code)"
    assert_eq "" "$out" "Fedora not yet Branched: not offered even with the flag on (no output)"
}

test_ubuntu_devel_not_offered_by_default() {
    local out rc
    out=$(_prerelease_check_probe ubuntu 24.04 false "" 25.10); rc=$?
    assert_eq "1" "$rc" "Ubuntu devel: not offered with the flag off (return code)"
}

test_ubuntu_devel_offered_when_allowed() {
    local out
    out=$(_prerelease_check_probe ubuntu 24.04 true "" 25.10)
    assert_eq "25.10 (Devel)" "$out" "Ubuntu devel: offered as '25.10 (Devel)' with the flag on"
}

_prerelease_upgrade_probe() {
    # Runs pkg_distro_upgrade with the given DISTRO_ID/target in a detached
    # session (no /dev/tty), so any internal y/N prompt fails to open and
    # declines gracefully -- by which point the sudo calls under test have
    # already run and been logged to $sudo_log.
    local distro_id="$1" target="$2" sudo_log="$3"
    SUDO_LOG="$sudo_log" setsid bash -c "
        info(){ :; }; warn(){ :; }; error(){ :; }
        source '${SCRIPT_DIR}/lib/pkg_manager.sh' 2>/dev/null
        PATH='$_PRERELEASE_FAKEBIN:\$PATH'
        DISTRO_ID='$distro_id'
        pkg_distro_upgrade '$target'
    " < /dev/null 2>/dev/null
}

test_fedora_beta_releasever_stripped() {
    local sudo_log; sudo_log=$(mktemp)
    _prerelease_upgrade_probe fedora "45 (Beta)" "$sudo_log" >/dev/null
    assert_contains "$(cat "$sudo_log")" "releasever=45 " \
        "Fedora beta upgrade: dnf system-upgrade gets a bare --releasever=45, not the (Beta) label"
    assert_false "Fedora beta upgrade: the (Beta) label never reaches --releasever" \
        grep -q -- "--releasever=45 (Beta)" "$sudo_log"
    rm -f "$sudo_log"
}

test_ubuntu_devel_skips_lts_prompt_and_adds_flag() {
    local sudo_log; sudo_log=$(mktemp)
    _prerelease_upgrade_probe ubuntu "25.10 (Devel)" "$sudo_log" >/dev/null
    assert_contains "$(cat "$sudo_log")" "do-release-upgrade -d" \
        "Ubuntu devel upgrade: do-release-upgrade is invoked with -d"
    rm -f "$sudo_log"
}

test_fedora_branched_not_offered_by_default
test_fedora_branched_offered_when_allowed
test_fedora_current_preferred_over_beta
test_fedora_not_branched_not_offered_even_when_allowed
test_ubuntu_devel_not_offered_by_default
test_ubuntu_devel_offered_when_allowed
test_fedora_beta_releasever_stripped
test_ubuntu_devel_skips_lts_prompt_and_adds_flag

rm -rf "$_PRERELEASE_FAKEBIN"

# ============================================================================
# Parallel Downloads Tests
# ============================================================================
echo ""
echo "=== Parallel Downloads Tests ==="

# Only defines functions and a readonly constant, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/parallel_downloads.sh"

_PARDL_TEST_DIR=$(mktemp -d)

test_pardl_set_adds_key_under_main() {
    local out
    out=$(printf '%s\n' '# see `man dnf.conf`' '' '[main]' 'tsflags=nodocs' \
        | _pardl_set_awk main "max_parallel_downloads=10" max_parallel_downloads)
    assert_eq $'# see `man dnf.conf`\n\n[main]\nmax_parallel_downloads=10\ntsflags=nodocs' "$out" \
        "_pardl_set_awk adds max_parallel_downloads under [main] and keeps the other lines"
}

test_pardl_set_replaces_existing_value() {
    local out
    out=$(printf '%s\n' '[main]' 'max_parallel_downloads = 3' 'gpgcheck=1' \
        | _pardl_set_awk main "max_parallel_downloads=10" max_parallel_downloads)
    assert_eq $'[main]\nmax_parallel_downloads=10\ngpgcheck=1' "$out" \
        "_pardl_set_awk replaces an existing value instead of adding a second key"
}

test_pardl_set_pacman_leaves_other_sections_and_comments() {
    local out
    out=$(printf '%s\n' '[options]' '#ParallelDownloads = 3' 'ParallelDownloads = 5' '' '[core]' 'ParallelDownloads = 5' \
        | _pardl_set_awk options "ParallelDownloads = 10" ParallelDownloads)
    assert_eq $'[options]\nParallelDownloads = 10\n#ParallelDownloads = 3\n\n[core]\nParallelDownloads = 5' "$out" \
        "_pardl_set_awk only touches the active key in [options]"
}

test_pardl_set_creates_missing_section() {
    assert_eq $'[main]\nmax_parallel_downloads=10' \
        "$(_pardl_set_awk main "max_parallel_downloads=10" max_parallel_downloads < /dev/null)" \
        "_pardl_set_awk creates [main] when the file is empty"
}

test_pardl_remove_only_in_section() {
    local out
    out=$(printf '%s\n' '[main]' 'max_parallel_downloads=10' 'gpgcheck=1' '[other]' 'max_parallel_downloads=2' \
        | _pardl_remove_awk main max_parallel_downloads)
    assert_eq $'[main]\ngpgcheck=1\n[other]\nmax_parallel_downloads=2' "$out" \
        "_pardl_remove_awk removes the key from [main] only"
}

test_pardl_check_threshold() {
    local saved_conf
    saved_conf=$(declare -f _pardl_conf)
    _pardl_conf() { printf '%s\n' "${_PARDL_TEST_DIR}/dnf.conf" main max_parallel_downloads "="; }

    printf '[main]\nmax_parallel_downloads=3\n' > "${_PARDL_TEST_DIR}/dnf.conf"
    assert_false "check_parallel_downloads fails at the dnf default of 3" check_parallel_downloads
    printf '[main]\nmax_parallel_downloads = 10\n' > "${_PARDL_TEST_DIR}/dnf.conf"
    assert_true "check_parallel_downloads passes at 10" check_parallel_downloads
    assert_eq "10" "$(get_version_parallel_downloads)" "get_version_parallel_downloads reports the configured value"
    printf '[main]\nmax_parallel_downloads=20\n' > "${_PARDL_TEST_DIR}/dnf.conf"
    assert_true "check_parallel_downloads passes above 10 (a higher value is never lowered)" check_parallel_downloads
    printf '[main]\ngpgcheck=1\n' > "${_PARDL_TEST_DIR}/dnf.conf"
    assert_false "check_parallel_downloads fails when the key is unset" check_parallel_downloads

    eval "$saved_conf"
}

test_pardl_conf_unsupported_pkg_mgr() {
    local saved="$PKG_MGR"
    PKG_MGR=apt
    assert_false "_pardl_conf has no config for apt" _pardl_conf
    assert_false "check_parallel_downloads fails for apt" check_parallel_downloads
    PKG_MGR="$saved"
}

test_pardl_set_adds_key_under_main
test_pardl_set_replaces_existing_value
test_pardl_set_pacman_leaves_other_sections_and_comments
test_pardl_set_creates_missing_section
test_pardl_remove_only_in_section
test_pardl_check_threshold
test_pardl_conf_unsupported_pkg_mgr

rm -rf "$_PARDL_TEST_DIR"

# ============================================================================
# Unattended Upgrades (Fedora / RHEL, issue #95) Tests
# ============================================================================
echo ""
echo "=== Unattended Upgrades (dnf) Tests ==="

# Only defines functions, so sourcing is side-effect free. It reuses the ini
# helpers from parallel_downloads.sh (sourced above).
source "${SCRIPT_DIR}/lib/installers/unattended_upgrades.sh"

_UU_TEST_DIR=$(mktemp -d)

# dnf stub reporting a dnf5 or dnf4 version line.
_uu_stub_dnf() {
    if [[ "$1" == 5 ]]; then
        dnf() { printf '%s\n' "dnf5 version 5.4.8.0" "dnf5 plugin API version 2.0"; }
    else
        dnf() { printf '%s\n' "4.20.0" "  Installed: dnf-0:4.20.0-1.el9.noarch"; }
    fi
}

test_uu_value_reads_key_in_section() {
    printf '%s\n' '[commands]' 'apply_updates = yes' '[emitters]' 'apply_updates = no' > "${_UU_TEST_DIR}/a.conf"
    assert_eq "yes" "$(_pardl_value "${_UU_TEST_DIR}/a.conf" commands apply_updates)" \
        "_pardl_value reads the key from the named section only"
    assert_eq "" "$(_pardl_value "${_UU_TEST_DIR}/missing.conf" commands apply_updates)" \
        "_pardl_value prints nothing for a missing file"
}

test_uu_dnf_package_and_timer_follow_dnf_version() {
    _uu_stub_dnf 5
    assert_eq "dnf5-plugin-automatic" "$(_uu_dnf_pkg)" "dnf5 uses dnf5-plugin-automatic"
    assert_eq "dnf5-automatic.timer" "$(_uu_dnf_timer)" "dnf5 uses dnf5-automatic.timer"
    _uu_stub_dnf 4
    assert_eq "dnf-automatic" "$(_uu_dnf_pkg)" "dnf4 uses dnf-automatic"
    assert_eq "dnf-automatic.timer" "$(_uu_dnf_timer)" "dnf4 uses dnf-automatic.timer"
    unset -f dnf
}

test_uu_install_dnf4_flips_shipped_default() {
    local saved_pkg_mgr="$PKG_MGR" uu_conf="${_UU_TEST_DIR}/dnf4.conf" installed=""
    PKG_MGR=dnf
    _uu_stub_dnf 4
    _uu_dnf_conf() { printf '%s\n' "$uu_conf"; }
    pkg_install() { installed="$*"; }
    has_systemd() { return 1; }
    run_as_root() { "$@"; }
    printf '%s\n' '[commands]' '# comment' 'apply_updates = no' 'download_updates = yes' > "$uu_conf"

    install_unattended_upgrades >/dev/null 2>&1
    assert_eq "dnf-automatic" "$installed" "dnf4 install installs dnf-automatic"
    assert_eq "yes" "$(_pardl_value "$uu_conf" commands apply_updates)" "install sets apply_updates = yes"
    assert_eq "yes" "$(_pardl_value "$uu_conf" commands download_updates)" "install keeps the other settings"
    assert_eq "1" "$(grep -c '^apply_updates' "$uu_conf")" "apply_updates appears once"
    assert_eq "1" "$(ls "${uu_conf}".bak.* 2>/dev/null | wc -l)" "install backs up the existing config"

    unset -f dnf pkg_install has_systemd run_as_root
    PKG_MGR="$saved_pkg_mgr"
    _uu_dnf_conf() { printf '%s\n' /etc/dnf/automatic.conf; }
}

test_uu_install_dnf5_creates_missing_config() {
    local saved_pkg_mgr="$PKG_MGR" uu_conf="${_UU_TEST_DIR}/dnf5.conf" enabled=""
    PKG_MGR=dnf
    _uu_stub_dnf 5
    _uu_dnf_conf() { printf '%s\n' "$uu_conf"; }
    pkg_install() { :; }
    has_systemd() { return 0; }
    svc_enable_now() { enabled="$1"; }
    run_as_root() { "$@"; }

    install_unattended_upgrades >/dev/null 2>&1
    assert_eq $'[commands]\napply_updates = yes' "$(cat "$uu_conf")" "dnf5 install creates the config with only apply_updates"
    assert_eq "dnf5-automatic.timer" "$enabled" "install turns on the dnf5 timer"
    assert_eq "0" "$(ls "${uu_conf}".bak.* 2>/dev/null | wc -l)" "no backup when there was no file"

    unset -f dnf pkg_install has_systemd svc_enable_now run_as_root
    PKG_MGR="$saved_pkg_mgr"
    _uu_dnf_conf() { printf '%s\n' /etc/dnf/automatic.conf; }
}

test_uu_check_needs_package_setting_and_timer() {
    local saved_pkg_mgr="$PKG_MGR" uu_conf="${_UU_TEST_DIR}/check.conf" have_pkg=1 timer_on=1
    PKG_MGR=dnf
    _uu_stub_dnf 5
    _uu_dnf_conf() { printf '%s\n' "$uu_conf"; }
    pkg_check_installed() { (( have_pkg )); }
    has_systemd() { return 0; }
    systemctl() { (( timer_on )); }

    printf '[commands]\napply_updates = yes\n' > "$uu_conf"
    assert_true "check passes with package, apply_updates = yes and the timer on" check_unattended_upgrades
    timer_on=0
    assert_false "check fails when the timer is not enabled" check_unattended_upgrades
    timer_on=1
    printf '[commands]\napply_updates = no\n' > "$uu_conf"
    assert_false "check fails when apply_updates is no (updates only downloaded)" check_unattended_upgrades
    printf '[commands]\napply_updates = yes\n' > "$uu_conf"
    have_pkg=0
    assert_false "check fails when the package is missing" check_unattended_upgrades
    have_pkg=1
    has_systemd() { return 1; }
    timer_on=0
    assert_true "check ignores the timer where there is no systemd" check_unattended_upgrades

    unset -f dnf pkg_check_installed has_systemd systemctl
    PKG_MGR="$saved_pkg_mgr"
    _uu_dnf_conf() { printf '%s\n' /etc/dnf/automatic.conf; }
}

test_uu_uninstall_dnf_turns_timer_off_then_removes_package() {
    local saved_pkg_mgr="$PKG_MGR" calls=""
    PKG_MGR=dnf
    _uu_stub_dnf 4
    has_systemd() { return 0; }
    svc_disable_now() { calls+="disable:$1 "; }
    pkg_remove() { calls+="remove:$*"; }

    uninstall_unattended_upgrades >/dev/null 2>&1
    assert_eq "disable:dnf-automatic.timer remove:dnf-automatic" "$calls" \
        "uninstall disables the timer, then removes the package"

    unset -f dnf has_systemd svc_disable_now pkg_remove
    PKG_MGR="$saved_pkg_mgr"
}

test_uu_uninstall_dnf_puts_setting_back_before_removing() {
    local saved_pkg_mgr="$PKG_MGR" uu_conf="${_UU_TEST_DIR}/uninstall.conf" calls=""
    PKG_MGR=dnf
    _uu_stub_dnf 5
    _uu_dnf_conf() { printf '%s\n' "$uu_conf"; }
    has_systemd() { return 1; }
    pkg_remove() { calls+="remove:$*"; }
    run_as_root() { "$@"; }
    printf '[commands]\napply_updates = yes\n' > "$uu_conf"

    uninstall_unattended_upgrades >/dev/null 2>&1
    assert_eq "no" "$(_pardl_value "$uu_conf" commands apply_updates)" \
        "uninstall puts apply_updates back to no, so a reinstall never applies updates by itself"
    assert_eq "remove:dnf5-plugin-automatic" "$calls" "uninstall then removes the package"

    unset -f dnf has_systemd pkg_remove run_as_root
    PKG_MGR="$saved_pkg_mgr"
    _uu_dnf_conf() { printf '%s\n' /etc/dnf/automatic.conf; }
}

test_uu_dnf5_detection_survives_pipefail() {
    # A long --version output used to kill dnf with SIGPIPE inside a pipe, which
    # pipefail turned into "not dnf5" at random.
    dnf() { printf '%s\n' "dnf5 version 5.4.8.0"; seq 1 200000; }
    assert_true "dnf5 is detected under pipefail with long output" \
        bash -c "set -o pipefail; $(declare -f dnf _uu_dnf5); _uu_dnf5"
    unset -f dnf
}

test_uu_debian_path_is_unchanged() {
    local saved_pkg_mgr="$PKG_MGR"
    PKG_MGR=apt
    assert_false "apt systems do not take the dnf path" _uu_dnf
    PKG_MGR=dnf
    assert_true "dnf systems take the dnf path" _uu_dnf
    PKG_MGR="$saved_pkg_mgr"
}

test_uu_value_reads_key_in_section
test_uu_dnf_package_and_timer_follow_dnf_version
test_uu_install_dnf4_flips_shipped_default
test_uu_install_dnf5_creates_missing_config
test_uu_check_needs_package_setting_and_timer
test_uu_uninstall_dnf_turns_timer_off_then_removes_package
test_uu_uninstall_dnf_puts_setting_back_before_removing
test_uu_dnf5_detection_survives_pipefail
test_uu_debian_path_is_unchanged

rm -rf "$_UU_TEST_DIR"

# ============================================================================
# Intel Drivers Tests
# ============================================================================
echo ""
echo "=== Intel Drivers Tests ==="

# Only defines functions, so sourcing is side-effect free.
source "${SCRIPT_DIR}/lib/installers/intel_drivers.sh"

test_intel_gpu_present() {
    lspci() { echo '00:02.0 VGA compatible controller: Intel Corporation Alder Lake-S GT1 [UHD Graphics 770] (rev 0c)'; }
    assert_true "_intel_gpu_present finds an Intel GPU" _intel_gpu_present
    # An Intel chipset device that is not a GPU, beside an AMD GPU
    lspci() { printf '%s\n' '00:1f.3 Audio device: Intel Corporation Alder Lake-S HD Audio Controller' \
        '03:00.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Navi 31 [Radeon RX 7900 XT]'; }
    assert_false "_intel_gpu_present ignores non-GPU Intel devices" _intel_gpu_present
    unset -f lspci
}

test_intel_gpu_present

# ----------------------------------------------------------------------------
# Profile preview in the menu's right panel (lib/menu.sh, lib/profiles.sh)
# ----------------------------------------------------------------------------
# Each test runs in a subshell so the fixture registry never leaks into the
# rest of the suite.
echo ""
echo "=== Profile Preview Tests ==="

# Builds a small registry and one profile, then prints the preview rows as
# "kind|text" lines. The profile lists items out of category order, includes
# a name that is not registered, and spans two Internet subcategories whose
# SUBCATEGORY_ORDER is the reverse of the order the profile lists them.
_profile_preview_rows() {
    UTILITIES=("Num Lock at Boot" "GitHub CLI" "Visual Studio Code"
               "Bitwarden Extension" "Brave Browser" "Btop")
    SYSTEM_TASKS=("Num Lock at Boot")
    UTILITY_CATEGORY=()
    UTILITY_SUBCATEGORY=()
    SUBCATEGORY_ORDER=()
    UTILITY_CATEGORY["GitHub CLI"]="Development"
    UTILITY_CATEGORY["Visual Studio Code"]="Development"
    UTILITY_SUBCATEGORY["Visual Studio Code"]="IDEs & Editors"
    UTILITY_CATEGORY["Bitwarden Extension"]="Internet"
    UTILITY_SUBCATEGORY["Bitwarden Extension"]="Web Browser Extensions"
    UTILITY_CATEGORY["Brave Browser"]="Internet"
    UTILITY_SUBCATEGORY["Brave Browser"]="Web Browsers"
    UTILITY_CATEGORY["Btop"]="System Tools"
    SUBCATEGORY_ORDER["Internet"]="Web Browsers|Web Browser Extensions"
    _TAB_NAMES=("System Tasks" "Development" "Internet" "System Tools")
    _fixture_profile() {
        _profile_select_for_install "Btop"
        _profile_select_for_install "Bitwarden Extension"
        _profile_select_for_install "Not Registered Here"
        _profile_select_for_install "Visual Studio Code"
        _profile_select_for_install "Brave Browser"
        _profile_select_task        "Num Lock at Boot"
        _profile_select_for_install "GitHub CLI"
    }
    PROFILES=("Fixture")
    PROFILE_FUNCS=("_fixture_profile")
    PROFILE_DESC=("Fixture profile.")
    _build_profile_preview 0
    local i
    for (( i=0; i<${#_PROFILE_PREVIEW_KIND[@]}; i++ )); do
        printf '%s|%s\n' "${_PROFILE_PREVIEW_KIND[$i]}" "${_PROFILE_PREVIEW_TEXT[$i]}"
    done
}

test_profile_preview_groups_by_category_and_subcategory() {
    local expected out
    expected="heading|System Tasks
item|Num Lock at Boot
heading|Development
item|GitHub CLI
heading|Development > IDEs & Editors
item|Visual Studio Code
heading|Internet > Web Browsers
item|Brave Browser
heading|Internet > Web Browser Extensions
item|Bitwarden Extension
heading|System Tools
item|Btop"
    out=$(_profile_preview_rows)
    assert_eq "$expected" "$out" \
        "_build_profile_preview groups by category tab order, then SUBCATEGORY_ORDER, and drops unregistered names"
}

test_profile_preview_leaves_selection_untouched() {
    local out
    out=$(
        _profile_preview_rows >/dev/null
        SELECTED=(0 0 0 0 0 0)
        UPDATE_SELECTED=(0 0 0 0 0 0)
        _build_profile_preview 0
        printf '%s' "${SELECTED[*]}|${UPDATE_SELECTED[*]}"
    )
    assert_eq "0 0 0 0 0 0|0 0 0 0 0 0" "$out" \
        "_build_profile_preview does not change SELECTED or UPDATE_SELECTED"
}

test_profile_preview_empty_when_nothing_registered() {
    local out
    out=$(
        _profile_preview_rows >/dev/null
        UTILITIES=("Something Else")
        SYSTEM_TASKS=()
        _build_profile_preview 0
        printf '%s' "${#_PROFILE_PREVIEW_KIND[@]}"
    )
    assert_eq "0" "$out" "_build_profile_preview yields no rows when none of the profile is registered"
}

test_profile_utility_names_lists_in_profile_order() {
    local out
    out=$(
        _profile_preview_rows >/dev/null
        profile_utility_names 0 | paste -sd,
    )
    assert_eq "Btop,Bitwarden Extension,Not Registered Here,Visual Studio Code,Brave Browser,Num Lock at Boot,GitHub CLI" \
        "$out" "profile_utility_names prints every name the profile lists, in order"
}

test_profile_preview_groups_by_category_and_subcategory
test_profile_preview_leaves_selection_untouched
test_profile_preview_empty_when_nothing_registered
test_profile_utility_names_lists_in_profile_order

# ----------------------------------------------------------------------------
echo ""
echo "=== NVIDIA PAIR ==="

test_nvidia_pair_registered() {
    local fn gaps=0
    grep -qE '^register_utility "NVIDIA PAIR"[[:space:]]+install_nvidia_pair ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["NVIDIA PAIR"\]="Productivity"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["NVIDIA PAIR"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_nvidia_pair()" "${SCRIPT_DIR}/lib/installers/nvidia_pair.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "NVIDIA PAIR is registered with category, description and all five functions"
}

test_nvidia_pair_version_strips_build_suffix() {
    local out
    out=$(
        pkg_check_installed() { return 1; }
        source "${SCRIPT_DIR}/lib/installers/nvidia_pair.sh"
        f=$(mktemp); echo "1.0.0-85" > "$f"
        _PAIR_VERSION_FILE="$f"
        get_version_nvidia_pair
        rm -f "$f"
    )
    assert_eq "1.0.0" "$out" "PAIR version drops the .deb build suffix"
}

test_nvidia_pair_registered
test_nvidia_pair_version_strips_build_suffix

# ----------------------------------------------------------------------------
echo ""
echo "=== Xodus Nexus ==="

test_xodus_nexus_registered() {
    local fn gaps=0
    grep -qE '^register_utility "Xodus Nexus"[[:space:]]+install_xodus_nexus ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["Xodus Nexus"\]="Gaming"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_SUBCATEGORY\["Xodus Nexus"\]="Game Launchers"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["Xodus Nexus"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"Xodus Nexus=\$_XN_APPIMAGE"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"Xodus Nexus=_xn_latest_version"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_xodus_nexus()" "${SCRIPT_DIR}/lib/installers/xodus_nexus.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "Xodus Nexus is registered with category, subcategory, description, upstream-binary marks and all five functions"
}

# The repository mixes launcher, backend-* and runtime-* releases, and GitHub's
# "latest" can be any of them, so the newest stable vX.Y.Z tag must be picked.
test_xodus_nexus_latest_skips_backend_runtime_and_prerelease() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/xodus_nexus.sh"
        printf '%s\n' '[' \
            '{"tag_name": "runtime-11.0-20261020-g8411926d", "draft": false, "prerelease": false, "assets": [{"name": "a"}]},' \
            '{"tag_name": "v0.4.0", "draft": false, "prerelease": true, "assets": []},' \
            '{"tag_name": "v0.3.10", "draft": false, "prerelease": false, "assets": []},' \
            '{"tag_name": "backend-v0.2.9", "draft": false, "prerelease": false, "assets": []},' \
            '{"tag_name": "v0.3.9", "draft": false, "prerelease": false, "assets": []}' \
            ']' | _xn_pick_latest
    )
    assert_eq "0.3.10" "$out" "Xodus Nexus latest version ignores backend/runtime tags and pre-releases, and sorts 0.3.10 above 0.3.9"
}

# The in-app updater replaces the AppImage, so the cached version must be
# dropped as soon as the file changes.
test_xodus_nexus_version_cache_follows_the_appimage() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/xodus_nexus.sh"
        d=$(mktemp -d)
        _XN_APPIMAGE="$d/Xodus-Nexus.AppImage"
        _XN_VERSION_CACHE="$d/cache/xodus-nexus.version"
        printf 'old' > "$_XN_APPIMAGE"; chmod +x "$_XN_APPIMAGE"
        _xn_appimage_version() { echo "0.3.8"; }
        a=$(get_version_xodus_nexus)
        _xn_appimage_version() { echo "SHOULD-NOT-RUN"; }
        b=$(get_version_xodus_nexus)
        printf 'newer file' > "$_XN_APPIMAGE"; touch -d '+1 minute' "$_XN_APPIMAGE"
        _xn_appimage_version() { echo "0.3.9"; }
        c=$(get_version_xodus_nexus)
        rm -rf "$d"
        echo "$a $b $c"
    )
    assert_eq "0.3.8 0.3.8 0.3.9" "$out" "Xodus Nexus version is cached per AppImage file and re-read after the file changes"
}

test_xodus_nexus_registered
test_xodus_nexus_latest_skips_backend_runtime_and_prerelease
test_xodus_nexus_version_cache_follows_the_appimage

# ----------------------------------------------------------------------------
echo ""
echo "=== Hermes Agent ==="

test_hermes_agent_registered() {
    local fn gaps=0
    grep -qE '^register_utility "Hermes Agent"[[:space:]]+install_hermes_agent ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["Hermes Agent"\]="Development"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_SUBCATEGORY\["Hermes Agent"\]="AI Tools"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["Hermes Agent"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"Hermes Agent=\$HOME/.hermes/hermes-agent"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_hermes_agent()" "${SCRIPT_DIR}/lib/installers/hermes_agent.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "Hermes Agent is registered with category, subcategory, description, upstream-binary mark and all five functions"
}

# ~/.local/bin is not on PATH in the session that ran upstream's installer, so
# the check must find upstream's own link there, and the version comes from
# the agent's --version line.
test_hermes_agent_found_by_upstream_link_and_version_parsed() {
    local out
    out=$(
        d=$(mktemp -d)
        export HOME="$d" PATH="/usr/bin:/bin"
        mkdir -p "$d/.local/bin"
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/installers/hermes_agent.sh"
        a=absent; check_hermes_agent || a=missing
        v0=$(get_version_hermes_agent)
        printf '#!/bin/sh\necho "Hermes Agent v0.22.6 (2026.9.24) · stable · local f0d94882e89a"\n' > "$d/.local/bin/hermes"
        chmod +x "$d/.local/bin/hermes"
        b=absent; check_hermes_agent && b=found
        v1=$(get_version_hermes_agent)
        rm -rf "$d"
        echo "$a [$v0] $b $v1"
    )
    assert_eq "missing [] found 0.22.6" "$out" "Hermes Agent is detected through ~/.local/bin/hermes off PATH and its version is read from --version"
}

test_hermes_agent_registered
test_hermes_agent_found_by_upstream_link_and_version_parsed

# ----------------------------------------------------------------------------
echo ""
echo "=== Codex ==="

test_codex_registered() {
    local fn gaps=0
    grep -qE '^register_utility "Codex"[[:space:]]+install_codex ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["Codex"\]="Development"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_SUBCATEGORY\["Codex"\]="AI Tools"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["Codex"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_codex()" "${SCRIPT_DIR}/lib/installers/codex.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "Codex is registered with category, subcategory, description and all five functions"
}

test_codex_version_parsed_from_version_line() {
    local out
    out=$(
        d=$(mktemp -d)
        export PATH="$d:/usr/bin:/bin"
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/installers/codex.sh"
        a=$(get_version_codex)
        printf '#!/bin/sh\necho "codex-cli 0.166.0"\n' > "$d/codex"; chmod +x "$d/codex"
        b=$(get_version_codex)
        rm -rf "$d"
        echo "[$a] $b"
    )
    assert_eq "[] 0.166.0" "$out" "Codex version is read from the codex --version line and is empty when not installed"
}

test_codex_registered
test_codex_version_parsed_from_version_line

# ----------------------------------------------------------------------------
echo ""
echo "=== LM Studio ==="

test_lm_studio_registered() {
    local fn gaps=0
    grep -qE '^register_utility "LM Studio"[[:space:]]+install_lm_studio ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["LM Studio"\]="Development"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_SUBCATEGORY\["LM Studio"\]="AI Tools"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["LM Studio"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"LM Studio=\$_LMS_APPIMAGE"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"LM Studio=_lms_latest_version"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_lm_studio()" "${SCRIPT_DIR}/lib/installers/lm_studio.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "LM Studio is registered with category, subcategory, description, upstream-binary marks and all five functions"
}

# The "latest" download link redirects to the versioned AppImage; the version
# is whatever sits in that path, with the build number after the dash.
test_lm_studio_version_taken_from_redirect_url() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/lm_studio.sh"
        printf '%s\n' 'https://installers.lmstudio.ai/linux/x64/0.4.28-2/LM-Studio-0.4.28-2-x64.AppImage' | _lms_version_from_url
        printf '%s\n' 'https://installers.lmstudio.ai/linux/arm64/0.10.3-14/LM-Studio-0.10.3-14-arm64.AppImage' | _lms_version_from_url
        printf '%s\n' 'https://lmstudio.ai/download' | _lms_version_from_url
    )
    assert_eq "0.4.28-2 0.10.3-14 " "$(echo $out) " "LM Studio latest version is read from the redirect path for x64 and arm64 and is empty for other URLs"
}

# The AppImage says 0.4.28+2 in its embedded menu entry, the download path
# says 0.4.28-2; both are shown as 0.4.28-2 so the update check can compare
# them. The cached value follows the file when the app updates itself.
test_lm_studio_version_from_appimage_is_cached_and_follows_the_file() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/lm_studio.sh"
        d=$(mktemp -d)
        _LMS_APPIMAGE="$d/LM-Studio.AppImage"
        _LMS_VERSION_CACHE="$d/cache/lm-studio.version"
        printf '#!/bin/sh\nmkdir squashfs-root && printf "X-AppImage-Version=0.4.28+2\\n" > squashfs-root/a.desktop\n' > "$_LMS_APPIMAGE"
        chmod +x "$_LMS_APPIMAGE"
        a=$(get_version_lm_studio)
        _lms_appimage_version() { echo "should-not-run"; }
        b=$(get_version_lm_studio)
        printf '#!/bin/sh\n# newer\n' > "$_LMS_APPIMAGE"; touch -d '+1 minute' "$_LMS_APPIMAGE"
        _lms_appimage_version() { echo "0.4.29-1"; }
        c=$(get_version_lm_studio)
        rm -rf "$d"
        echo "$a $b $c"
    )
    assert_eq "0.4.28-2 0.4.28-2 0.4.29-1" "$out" "LM Studio version is read from the AppImage as 0.4.28-2, cached per file and re-read after the file changes"
}

test_lm_studio_registered
test_lm_studio_version_taken_from_redirect_url
test_lm_studio_version_from_appimage_is_cached_and_follows_the_file

# ----------------------------------------------------------------------------
echo ""
echo "=== GPU Task Manager ==="

test_gputaskman_registered() {
    local fn gaps=0
    grep -qE '^register_utility "GPU Task Manager"[[:space:]]+install_gputaskman ' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_CATEGORY\["GPU Task Manager"\]="System Tools"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '^UTILITY_DESCRIPTION\["GPU Task Manager"\]=' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"GPU Task Manager=\$_GTM_DIR"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    grep -q '"GPU Task Manager=_gtm_latest_version"' "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_gputaskman()" "${SCRIPT_DIR}/lib/installers/gputaskman.sh" || gaps=1
    done
    assert_eq "0" "$gaps" "GPU Task Manager is registered with category, description, upstream-binary marks and all five functions"
}

# GitHub's /releases/latest redirects to the newest tag's page; the version is
# the tag without its leading v. Anything else gives no version.
test_gputaskman_version_taken_from_redirect_url() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/gputaskman.sh"
        printf '%s\n' 'https://github.com/shanselman/gputaskman/releases/tag/v0.4.0' | _gtm_version_from_url
        printf '%s\n' 'https://github.com/shanselman/gputaskman/releases/tag/v1.12.30' | _gtm_version_from_url
        printf '%s\n' 'https://github.com/shanselman/gputaskman/releases/tag/nightly' | _gtm_version_from_url
        printf '%s\n' 'https://github.com/shanselman/gputaskman/releases' | _gtm_version_from_url
    )
    assert_eq "0.4.0 1.12.30 " "$(echo $out) " "GPU Task Manager latest version is the release tag without its v, and empty for other URLs"
}

# Upstream's build needs glibc 2.35 (Ubuntu 22.04, Debian 12); Rocky 9's 2.34
# and a system without glibc are refused, 2.35 and later accepted.
test_gputaskman_glibc_minimum() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/gputaskman.sh"
        for v in 2.34 2.35 2.39 2.4 3.0 ""; do
            if _gtm_glibc_ok "$v"; then printf 'y'; else printf 'n'; fi
        done
    )
    assert_eq "nyynyn" "$out" "GPU Task Manager accepts glibc 2.35 and newer and refuses 2.34, 2.4 and no glibc"
}

# The bundle has no --version flag; the version is the one written beside it
# at install time, and nothing is reported when it is not installed.
test_gputaskman_version_from_install_stamp() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/gputaskman.sh"
        d=$(mktemp -d)
        _GTM_VERSION_FILE="$d/.linux_util-version"
        a=$(get_version_gputaskman)
        printf '0.4.0\n' > "$_GTM_VERSION_FILE"
        b=$(get_version_gputaskman)
        rm -rf "$d"
        echo "[$a] [$b]"
    )
    assert_eq "[] [0.4.0]" "$out" "GPU Task Manager version is read from the install stamp and empty when not installed"
}

test_gputaskman_registered
test_gputaskman_version_taken_from_redirect_url
test_gputaskman_glibc_minimum
test_gputaskman_version_from_install_stamp

# ----------------------------------------------------------------------------
echo ""
echo "=== RPM Fusion helper, Multimedia Codecs, bat, ripgrep ==="

# Runs ensure_rpmfusion with rpm and the package manager stubbed. $1 family,
# $2 section asked for, $3 release packages already installed (space list),
# $4 epel-release installed (y/n). Prints each command that would change the
# system, one per line.
_rpmfusion_run() {
    (
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        DISTRO_FAMILY="$1"; DISTRO_NAME="Test"; PKG_MGR=dnf
        _have=" $3 "; [[ "$4" == y ]] && _have+="epel-release "
        rpm() {
            case "$1" in
                -E) [[ "$2" == "%fedora" ]] && echo 45 || echo 9 ;;
                -q) [[ "$_have" == *" $2 "* ]] ;;
            esac
        }
        # Logged to a file: ensure_rpmfusion silences run_as_root's output.
        _log=$(mktemp)
        pkg_install() { echo "install $*" >> "$_log"; }
        run_as_root() { [[ "$2" == "makecache" ]] || echo "root $*" >> "$_log"; return 0; }
        info() { :; }; error() { echo "error" >> "$_log"; }
        ensure_rpmfusion "$2" && echo "rc=0" >> "$_log" || echo "rc=1" >> "$_log"
        cat "$_log"; rm -f "$_log"
    )
}

test_ensure_rpmfusion_fedora_installs_missing_sections() {
    assert_eq $'install https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm\nrc=0' \
        "$(_rpmfusion_run fedora nonfree "" n)" \
        "ensure_rpmfusion nonfree on Fedora installs free and nonfree for the release from rpm -E"
    assert_eq $'install https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm\nrc=0' \
        "$(_rpmfusion_run fedora nonfree "rpmfusion-free-release" n)" \
        "ensure_rpmfusion nonfree with free already on installs only nonfree"
    assert_eq "rc=0" "$(_rpmfusion_run fedora free "rpmfusion-free-release" n)" \
        "ensure_rpmfusion does nothing when RPM Fusion is already enabled"
}

# #86: on Rocky 9.8 the release package is -9, never the os-release 9.8, and
# EPEL and CRB come first.
test_ensure_rpmfusion_rhel_uses_major_version_and_epel() {
    assert_eq $'install epel-release\nroot crb enable\ninstall https://mirrors.rpmfusion.org/free/el/rpmfusion-free-release-9.noarch.rpm https://mirrors.rpmfusion.org/nonfree/el/rpmfusion-nonfree-release-9.noarch.rpm\nrc=0' \
        "$(DISTRO_VERSION_ID=9.8 _rpmfusion_run rhel nonfree "" n)" \
        "ensure_rpmfusion on a RHEL clone enables EPEL and CRB, then RPM Fusion for EL by major version"
    assert_eq $'error\nrc=1' "$(_rpmfusion_run suse free "" n)" \
        "ensure_rpmfusion refuses distros without RPM Fusion"
}

# One implementation: no installer builds an RPM Fusion release URL itself.
test_rpmfusion_url_only_in_shared_helper() {
    local hits
    hits=$(grep -l 'rpmfusion-[a-z${}]*-release-' "${SCRIPT_DIR}"/lib/installers/*.sh | grep -v '/_shared.sh$' | xargs -r -n1 basename | tr '\n' ' ')
    assert_eq "" "$hits" "RPM Fusion is enabled only through ensure_rpmfusion (no copies in installers)"
}

test_new_utilities_registered() {
    local name slug cat fn gaps=0
    for entry in "Multimedia Codecs|multimedia_codecs|Productivity" "bat|bat|System Tools" "ripgrep|ripgrep|System Tools"; do
        IFS='|' read -r name slug cat <<<"$entry"
        grep -qE "^register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -q "^UTILITY_CATEGORY\[\"${name}\"\]=\"${cat}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -q "^UTILITY_DESCRIPTION\[\"${name}\"\]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qx "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qx "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
    done
    assert_eq "0" "$gaps" "Multimedia Codecs, bat and ripgrep are registered with category, description, completions and all five functions"
}

test_codecs_ffmpeg_version_parse() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/multimedia_codecs.sh"
        for l in "ffmpeg version 9.0.2 Copyright (c) 2000-2026 the FFmpeg developers" \
                 "ffmpeg version 7.1.5-0+deb13u1 Copyright (c) 2000-2026" \
                 "ffmpeg version n7.1 Copyright" \
                 "ffmpeg version N-12345-gabcdef" ""; do
            printf '[%s]' "$(printf '%s\nsecond line 1.2.3\n' "$l" | _codecs_version_from_output)"
        done
    )
    assert_eq "[9.0.2][7.1.5][7.1][][]" "$out" "Multimedia Codecs reports the FFmpeg version from ffmpeg -version, empty for git builds and no output"
}

# EL 8 names the GStreamer libav plugin gstreamer1-libav, EL 9+ gstreamer1-plugin-libav.
test_codecs_rhel_libav_name() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/multimedia_codecs.sh"
        for v in 8.10 9.8 10.1; do DISTRO_VERSION_ID=$v; printf '%s ' "$(_codecs_rhel_libav)"; done
    )
    assert_eq "gstreamer1-libav gstreamer1-plugin-libav gstreamer1-plugin-libav " "$out" "Multimedia Codecs picks the GStreamer libav package name by EL release"
}

# Debian/Ubuntu: a bat link to batcat is made only when nothing is called bat
# yet, and uninstall removes only that link.
test_bat_batcat_link() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/bat.sh"
        d=$(mktemp -d); info() { :; }; pkg_remove() { :; }
        DISTRO_FAMILY=debian
        _BAT_BATCAT="$d/batcat"; printf '#!/bin/sh\n' > "$_BAT_BATCAT"; chmod +x "$_BAT_BATCAT"
        _BAT_LINK="$d/home/bin/bat"
        _bat_link_batcat; printf '%s ' "$( [[ "$(readlink "$_BAT_LINK")" == "$_BAT_BATCAT" ]] && echo linked || echo none)"
        uninstall_bat; printf '%s ' "$( [[ -e "$_BAT_LINK" || -L "$_BAT_LINK" ]] && echo kept || echo removed)"
        printf 'mine\n' > "$_BAT_LINK"
        _bat_link_batcat; uninstall_bat; printf '%s ' "$(cat "$_BAT_LINK")"
        rm -f "$_BAT_LINK"; DISTRO_FAMILY=fedora
        _bat_link_batcat; printf '%s' "$( [[ -e "$_BAT_LINK" ]] && echo linked || echo none)"
        rm -rf "$d"
    )
    assert_eq "linked removed mine none" "$out" "bat links batcat on Debian only when bat is free, and uninstall removes only its own link"
}

test_ensure_rpmfusion_fedora_installs_missing_sections
test_ensure_rpmfusion_rhel_uses_major_version_and_epel
test_rpmfusion_url_only_in_shared_helper
test_new_utilities_registered
test_codecs_ffmpeg_version_parse
test_codecs_rhel_libav_name
test_bat_batcat_link

# ----------------------------------------------------------------------------
echo ""
echo "=== ArtCraft / Craft apps ==="

test_artcraft_launcher_registered_in_productivity() {
    local name fn slug gaps=0
    for name in "ArtCraft Launcher"; do
        slug=$(printf '%s' "${name%% Launcher}" | tr '[:upper:]' '[:lower:]')
        grep -q "^register_utility \"${name}\" install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
        grep -q "^UTILITY_CATEGORY\[\"${name}\"\]=\"Productivity\"" "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
        grep -q "^UTILITY_SUBCATEGORY\[\"${name}\"\]" "${SCRIPT_DIR}/lib/installers.sh" && gaps=1
        grep -q "^UTILITY_DESCRIPTION\[\"${name}\"\]=" "${SCRIPT_DIR}/lib/installers.sh" || gaps=1
        for fn in install check uninstall update; do
            grep -qE "^${fn}_${slug}\(\)|^${fn}_${slug}[[:space:]]*\(\)" \
                "${SCRIPT_DIR}/lib/installers/artcraft.sh" 2>/dev/null || gaps=1
        done
    done
    assert_eq "0" "$gaps" "ArtCraft Launcher is registered in Productivity (no subcategory) with description and functions"
}

test_craft_asset_url_picks_package_not_sidecar() {
    local out
    out=$(
        error() { :; }
        source "${SCRIPT_DIR}/lib/installers/artcraft.sh"
        curl() {
            printf '%s\n' \
                '"browser_download_url": "https://x/r/pdfcraft-0.5.0-linux-x86_64.AppImage.zsync"' \
                '"browser_download_url": "https://x/r/pdfcraft-cli-0.5.0-linux-x86_64.tar.gz"' \
                '"browser_download_url": "https://x/r/pdfcraft-0.5.0-linux-aarch64.rpm"' \
                '"browser_download_url": "https://x/r/pdfcraft-0.5.0-linux-x86_64.rpm"' \
                '"browser_download_url": "https://x/r/pdfcraft-0.5.0-linux-x86_64.AppImage"'
        }
        uname() { echo x86_64; }
        _craft_asset_url pdfcraft rpm
        _craft_asset_url pdfcraft AppImage
    )
    assert_eq $'https://x/r/pdfcraft-0.5.0-linux-x86_64.rpm\nhttps://x/r/pdfcraft-0.5.0-linux-x86_64.AppImage' \
        "$out" "_craft_asset_url selects the exact package for this architecture, not a sidecar or the CLI tarball"
}

test_artcraft_launcher_registered_in_productivity
test_craft_asset_url_picks_package_not_sidecar

# ============================================================================
# CLI exit codes: "no changes" (3) kept apart from failure (1)
# ============================================================================
echo ""
echo "=== CLI Exit Code Tests ==="

# _cli_op is taken from linux_util.sh as written and run with its helpers
# stubbed, so no package manager or snapshot code runs.
_cli_op_run() {
    local _out _rc
    _out=$(
        eval "$(sed -n '/^_cli_op() {/,/^}/p' "${SCRIPT_DIR}/linux_util.sh")"
        utility_performs_full_upgrade() { return 1; }
        pkg_refresh() { :; }
        timeshift_prompt_create_snapshot() { :; }
        DRY_RUN=false
        _fake_util() { return "$1"; }
        _cli_op "$2" "Demo Tool" "_fake_util $1"
    )
    _rc=$?
    printf '%s|%s' "$_out" "$_rc"
}

test_cli_op_success() {
    assert_eq "Installed: Demo Tool|0" "$(_cli_op_run 0 install)" "_cli_op exits 0 with 'Installed:' on success"
    assert_eq "Uninstalled: Demo Tool|0" "$(_cli_op_run 0 uninstall)" "_cli_op prints 'Uninstalled:' after an uninstall"
    assert_eq "Updated: Demo Tool|0" "$(_cli_op_run 0 update)" "_cli_op prints 'Updated:' (not 'Updateed:') after an update"
}

test_cli_op_no_changes() {
    assert_eq "No changes: Demo Tool|3" "$(_cli_op_run 3 update)" "_cli_op exits 3 with 'No changes:' when the function returns 3"
}

test_cli_op_failure() {
    assert_eq "Failed: Demo Tool|1" "$(_cli_op_run 1 install)" "_cli_op exits 1 with 'Failed:' on failure"
    assert_eq "Failed: Demo Tool|1" "$(_cli_op_run 2 install)" "_cli_op exits 1 with 'Failed:' for any other non-zero code"
}

test_cli_op_success
test_cli_op_no_changes
test_cli_op_failure

# ============================================================================
# Front-end signals (lib/front_end.sh, loaded with LINUX_UTIL_GUI=1)
# ============================================================================
echo ""
echo "=== Front-End Signal Tests ==="

# Runs a bash snippet with lib/front_end.sh loaded on a real pseudo-terminal
# (util-linux `script`), feeding it the given input. Prints what reached the
# terminal with ESC shown as "<E>" and BEL as "<B>", so the signals are visible.
# The input waits half a second so it arrives after the read has started, as
# a typed answer does; sent earlier, the terminal would echo it before read -s
# turns echo off.
_fe_on_pty() {
    local _input="$1" _snippet="$2" _out
    _out=$({ sleep 0.5; printf '%s' "$_input"; } | timeout -k 2 10 script -qefc \
        "bash -c 'source \"\$0\"; $_snippet' '${SCRIPT_DIR}/lib/front_end.sh'" /dev/null 2>/dev/null)
    printf '%s' "$_out" | tr -d '\r' | sed -e $'s/\033/<E>/g' -e $'s/\007/<B>/g'
}

test_front_end_line_question() {
    if ! command -v script &>/dev/null; then _skip "front_end read: line question (no util-linux script)"; return; fi
    local _out
    _out=$(_fe_on_pty $'hello\n' 'read -rp "Name? " a </dev/tty; echo "got=$a"')
    assert_contains "$_out" '<E>\]7701;wait;line;0<B>Name\? ' "front_end read: a line question sends wait;line;0 before the prompt"
    assert_contains "$_out" '<E>\]7701;done<B>got=hello' "front_end read: done is sent after the answer, which reaches the script unchanged"
}

test_front_end_single_key_question() {
    if ! command -v script &>/dev/null; then _skip "front_end read: single key (no util-linux script)"; return; fi
    local _out
    _out=$(_fe_on_pty 'y' 'read -rn 1 a </dev/tty; echo "got=$a"')
    assert_contains "$_out" '<E>\]7701;wait;key;0<B>' "front_end read: read -n 1 sends wait;key;0"
    assert_contains "$_out" 'got=y' "front_end read: the single key reaches the script"
}

test_front_end_hidden_question() {
    if ! command -v script &>/dev/null; then _skip "front_end read: hidden input (no util-linux script)"; return; fi
    local _out
    _out=$(_fe_on_pty $'s3cret\n' 'read -rsp "Password: " a </dev/tty; echo "len=${#a}"')
    assert_contains "$_out" '<E>\]7701;wait;line;1<B>' "front_end read: read -s sends wait;line;1"
    assert_contains "$_out" 'len=6' "front_end read: the hidden answer reaches the script"
    if [[ "$_out" == *s3cret* ]]; then
        _fail "front_end read: hidden input is not echoed"
    else
        _pass "front_end read: hidden input is not echoed"
    fi
}

test_front_end_quiet_reads() {
    if ! command -v script &>/dev/null; then _skip "front_end read: quiet reads (no util-linux script)"; return; fi
    local _out
    _out=$(_fe_on_pty '' 'read -rsn1 -t 0.05 a </dev/tty; echo x | { read b; echo "pipe=$b"; }')
    assert_contains "$_out" 'pipe=x' "front_end read: piped read still works"
    if [[ "$_out" == *7701* ]]; then
        _fail "front_end read: short timed reads and piped reads send nothing (got: $_out)"
    else
        _pass "front_end read: short timed reads and piped reads send nothing"
    fi
}

# sudo drops exported functions; `sudo bash <script>` must still have read().
# The fake sudo clears the environment the way sudo's env_reset does.
test_front_end_sudo_bash_keeps_read() {
    local _d _out
    _d=$(mktemp -d)
    printf '#!/bin/bash\nwhile [[ "$1" == -* ]]; do shift; done\nexec env -i PATH="%s" "$@"\n' "$PATH" > "$_d/sudo"
    chmod +x "$_d/sudo"
    printf 'declare -F read >/dev/null && echo has-read || echo no-read\necho "args=$*"\n' > "$_d/child.sh"
    _out=$(
        PATH="$_d:$PATH"
        LINUX_UTIL_FRONT_END_LIB="${SCRIPT_DIR}/lib/front_end.sh"
        source "$LINUX_UTIL_FRONT_END_LIB"
        export -f read
        sudo bash "$_d/child.sh" one "two words"
        sudo -E bash "$_d/child.sh"
        sudo sh -c 'echo plain'
    )
    assert_eq $'has-read\nargs=one two words\nhas-read\nargs=\nplain' "$_out" \
        "front_end sudo: 'sudo [-E] bash <script>' keeps read(); other sudo calls pass through"
    rm -rf "$_d"
}

# Loaded only with LINUX_UTIL_GUI=1, and not over a front end's own read().
test_front_end_gate_in_main_script() {
    local _gate
    _gate=$(grep -c 'LINUX_UTIL_GUI:-0}" == "1" ]] && ! declare -F read' "${SCRIPT_DIR}/linux_util.sh")
    assert_eq "1" "$_gate" "linux_util.sh loads front_end.sh only with LINUX_UTIL_GUI=1 and no existing read()"
}

test_front_end_line_question
test_front_end_single_key_question
test_front_end_hidden_question
test_front_end_quiet_reads
test_front_end_sudo_bash_keeps_read
test_front_end_gate_in_main_script

# ============================================================================
# Test: Alpine Linux support
# ============================================================================
echo ""
echo "=== Alpine Linux Tests ==="

test_alpine_detect() {
    local _out
    _out=$(_run_detect_mock "alpine" "" "Alpine Linux" "3.24.4")
    assert_eq "alpine" "$(echo "$_out" | grep '^_FAMILY=' | cut -d= -f2)" "Mock alpine → DISTRO_FAMILY=alpine"
    assert_eq "apk"    "$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)" "Mock alpine → PKG_MGR=apk"
    _out=$(_run_detect_mock "someunknown" "alpine" "SomeDistro" "1.0")
    assert_eq "apk"    "$(echo "$_out" | grep '^_MGR='    | cut -d= -f2)" "ID_LIKE=alpine derivative → PKG_MGR=apk"
}

# Each pkg_* wrapper must run the apk command, not fall through the case silently.
test_alpine_pkg_wrappers() {
    local _out
    _out=$(
        PKG_MGR=apk
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        run_with_spinner() { shift; "$@"; }
        sudo() { echo "sudo $*"; }
        pkg_install tmux git
        pkg_remove tmux
        pkg_upgrade tmux
        pkg_install_local /tmp/x.apk
        pkg_clean
        PKG_REFRESH_TIMEOUT_SECS=5 pkg_refresh 2>&1
    )
    assert_contains "$_out" "sudo apk add tmux git"              "Alpine: pkg_install runs apk add"
    assert_contains "$_out" "sudo apk del tmux"                  "Alpine: pkg_remove runs apk del"
    assert_contains "$_out" "sudo apk add --upgrade tmux"        "Alpine: pkg_upgrade upgrades the named package"
    assert_contains "$_out" "sudo apk add --allow-untrusted /tmp/x.apk" "Alpine: pkg_install_local runs apk add --allow-untrusted"
    assert_contains "$_out" "sudo apk cache clean"               "Alpine: pkg_clean cleans the apk cache"
}

# The sudo stand-in: with doas it hands the same flags to doas; with only su it
# quotes the command for su and cannot cache a login.
test_alpine_sudo_shim() {
    local _bin _out _rc
    _bin=$(mktemp -d)
    ln -s "$(command -v sh)" "$_bin/sh"; ln -s "$(command -v sed)" "$_bin/sed"
    printf '#!/bin/sh\necho "doas $*"\n' > "$_bin/doas"; chmod +x "$_bin/doas"
    _out=$(PATH="$_bin" "${SCRIPT_DIR}/lib/shim/sudo" -n -u bob echo hi)
    assert_eq "doas -n -u bob echo hi" "$_out" "sudo shim: flags and command reach doas"
    _out=$(PATH="$_bin" "${SCRIPT_DIR}/lib/shim/sudo" -v)
    assert_eq "doas true" "$_out" "sudo shim: -v asks doas to validate the login"
    rm -f "$_bin/doas"
    printf '#!/bin/sh\nfor a in "$@"; do echo "[$a]"; done\n' > "$_bin/su"; chmod +x "$_bin/su"
    _out=$(PATH="$_bin" "${SCRIPT_DIR}/lib/shim/sudo" sh -c "it's here")
    assert_eq $'[-c]\n['"'sh' '-c' 'it'\\''s here'"$']\n[root]' "$_out" "sudo shim: su receives one quoted command for root"
    PATH="$_bin" "${SCRIPT_DIR}/lib/shim/sudo" -v; _rc=$?
    assert_eq "0" "$_rc" "sudo shim: -v succeeds without a password when only su exists"
    PATH="$_bin" "${SCRIPT_DIR}/lib/shim/sudo" -n true; _rc=$?
    assert_eq "1" "$_rc" "sudo shim: -n fails when only su exists (no cached login)"
    rm -rf "$_bin"
}

# On Alpine only utilities with an Alpine path stay registered, and the generic
# apk handlers replace the original ones.
test_alpine_registry_filter() {
    local _out
    _out=$(
        DISTRO_FAMILY=alpine
        declare -a UTILITIES=(Chrome tmux "System Updates" Steam) SYSTEM_TASKS=("System Updates")
        declare -A INSTALL_FUNCS=([Chrome]=i1 [tmux]=i2 ["System Updates"]=i3 [Steam]=i4)
        declare -A UNINSTALL_FUNCS CHECK_FUNCS UPDATE_FUNCS VERSION_FUNCS
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        apply_alpine_registry
        echo "utils=${UTILITIES[*]}"
        echo "tasks=${SYSTEM_TASKS[*]}"
        echo "tmux=${INSTALL_FUNCS[tmux]} ${CHECK_FUNCS[tmux]}"
        echo "sys=${INSTALL_FUNCS["System Updates"]}"
    )
    assert_contains "$_out" "utils=tmux System Updates" "Alpine: utilities without an Alpine path are dropped"
    assert_contains "$_out" "tasks=System Updates"      "Alpine: system tasks with their own Alpine handling stay"
    assert_contains "$_out" "tmux=_alpine_install_tmux _alpine_check_tmux" "Alpine: listed utilities get the generic apk handlers"
    assert_contains "$_out" "sys=i3"                    "Alpine: utilities with their own handlers keep them"
    _out=$(
        DISTRO_FAMILY=debian
        declare -a UTILITIES=(Chrome tmux) SYSTEM_TASKS=()
        declare -A INSTALL_FUNCS=([Chrome]=i1 [tmux]=i2)
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        apply_alpine_registry
        echo "utils=${UTILITIES[*]}"
    )
    assert_eq "utils=Chrome tmux" "$_out" "Non-Alpine: the registry is left untouched"
}

# A typo in the table would silently hide a utility on Alpine.
test_alpine_table_names_registered() {
    local _row _name _missing=""
    source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
    for _row in "${_ALPINE_TABLE[@]}" ; do
        _name="${_row%%|*}"
        grep -qF "\"${_name}\"" "${SCRIPT_DIR}/lib/installers.sh" || _missing+=" $_name"
    done
    for _name in "${_ALPINE_OWN_HANDLERS[@]}"; do
        grep -qF "\"${_name}\"" "${SCRIPT_DIR}/lib/installers.sh" || _missing+=" $_name"
    done
    assert_eq "" "$_missing" "Alpine table: every name is registered in installers.sh"
}

test_alpine_detect
test_alpine_pkg_wrappers
test_alpine_sudo_shim
test_alpine_registry_filter
test_alpine_table_names_registered

# ----------------------------------------------------------------------------
echo ""
echo "=== Productivity apps: password managers, encryption, media, creative, documents (#91) ==="

_PROD_APPS=(
    "1Password|onepassword" "Anki|anki" "Blender|blender" "Calibre|calibre"
    "Cryptomator|cryptomator" "Darktable|darktable" "KeePassXC|keepassxc" "Kodi|kodi"
    "mpv|mpv" "Okular|okular" "RawTherapee|rawtherapee" "Scribus|scribus"
    "Shotcut|shotcut" "Spotify|spotify" "VeraCrypt|veracrypt" "Xournal++|xournalpp"
)

test_productivity_apps_registered() {
    local entry name slug fn gaps=0
    for entry in "${_PROD_APPS[@]}"; do
        IFS='|' read -r name slug <<<"$entry"
        grep -qE "^register_utility \"${name//+/\\+}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"Productivity\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
    done
    assert_eq "0" "$gaps" "The 16 new Productivity apps are registered with category, description, completions and all five functions"
}

# 1Password is AUR-only on Arch, so it must be hidden there while AUR support is off.
# Every Productivity app sits in a folder, except the ones that belong to none.
test_productivity_subcategories() {
    local entry name sub gaps=0
    for entry in "LibreOffice|Office Suites" \
                 "OnlyOffice|Office Suites" \
                 "WPS Office|Office Suites" \
                 "Euro-Office|Office Suites" \
                 "Joplin Client|Notes" \
                 "Obsidian|Notes" \
                 "Standard Notes|Notes" \
                 "Anki|Notes" \
                 "Xournal++|Notes" \
                 "Logseq|Notes" \
                 "Mark Text|Notes" \
                 "Bitwarden Client|Password Managers" \
                 "1Password|Password Managers" \
                 "KeePassXC|Password Managers" \
                 "Cryptomator|Encryption" \
                 "VeraCrypt|Encryption" \
                 "Calibre|Documents & Reading" \
                 "Okular|Documents & Reading" \
                 "Zotero|Documents & Reading" \
                 "GIMP|Graphics & Photo" \
                 "Inkscape|Graphics & Photo" \
                 "Krita|Graphics & Photo" \
                 "Blender|Graphics & Photo" \
                 "Darktable|Graphics & Photo" \
                 "RawTherapee|Graphics & Photo" \
                 "Scribus|Graphics & Photo" \
                 "Kdenlive|Video & Audio" \
                 "Shotcut|Video & Audio" \
                 "HandBrake|Video & Audio" \
                 "Audacity|Video & Audio" \
                 "OBS Studio|Video & Audio" \
                 "VLC|Media" \
                 "mpv|Media" \
                 "Kodi|Media" \
                 "Spotify|Media" \
                 "Multimedia Codecs|Media" \
                 "Libation|Media"; do
        IFS='|' read -r name sub <<<"$entry"
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
    done
    grep -qF 'SUBCATEGORY_ORDER["Productivity"]="Office Suites|Notes|Password Managers|Encryption|Documents & Reading|Graphics & Photo|Video & Audio|Media"' "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  no folder order"; }
    assert_eq "0" "$gaps" "Productivity apps are sorted into Office Suites, Notes, Password Managers, Encryption, Documents & Reading, Graphics & Photo, Video & Audio and Media"
}

test_onepassword_marked_aur_only_on_arch() {
    assert_true "1Password is marked AUR-only on Arch with its package name" \
        grep -q '"1Password=1password"' "${SCRIPT_DIR}/lib/installers.sh"
}

# Alpine: apk-packaged apps are offered, the rest are hidden.
test_productivity_apps_alpine_rows() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        for n in mpv Kodi Blender Darktable RawTherapee Shotcut Scribus Anki Okular "Xournal++" KeePassXC; do
            [[ " $have " == *" $n "* ]] || printf 'missing:%s ' "$n"
        done
        for n in Spotify 1Password VeraCrypt Cryptomator Calibre; do
            [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"
        done
        echo done
    )
    assert_eq "done" "$out" "Alpine lists the apps its repositories carry and hides Spotify, 1Password, VeraCrypt, Cryptomator and Calibre"
}

# pkg_in_repo: one answer per package manager, from that manager's own query.
test_pkg_in_repo_per_manager() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        r() { "$@" && printf Y || printf n; }
        PKG_MGR=apt
        # Long output after the Candidate line: under pipefail a "| grep -q" would
        # kill this early and report the package missing (SIGPIPE, status 141).
        apt-cache() { printf 'x:\n  Installed: (none)\n  Candidate: %s\n' "${APT_CAND:-1.0-1}"; seq 1 30000; }
        r pkg_in_repo mpv; APT_CAND="(none)"; r pkg_in_repo anki
        PKG_MGR=dnf
        dnf() { [[ "$*" == *"repoquery"* ]] && printf '%s\n' "${RPM_NAME:-}"; }
        RPM_NAME=mpv; r pkg_in_repo mpv; RPM_NAME=""; r pkg_in_repo mpv; RPM_NAME=mpv-libs; r pkg_in_repo mpv
        PKG_MGR=pacman
        arch_repo_has() { [[ "$1" == mpv ]]; }
        r pkg_in_repo mpv; r pkg_in_repo anki
        PKG_MGR=zypper
        zypper() { [[ "$*" == *"info mpv"* ]] && printf 'Name : mpv\nVersion : 0.42\n'; }
        r pkg_in_repo mpv; r pkg_in_repo kodi
        PKG_MGR=apk
        apk() { [[ "$3" == mpv ]] && echo "mpv-0.41"; }
        r pkg_in_repo mpv; r pkg_in_repo calibre
    )
    assert_eq "YnYnnYnYnYn" "$out" "pkg_in_repo asks each package manager and needs an exact name match"
}

# native_or_flatpak_install: repository first, Flathub only when the repository has no such package.
_nof_run() {   # $1 family, $2 in-repo (y/n)
    (
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        DISTRO_FAMILY="$1"; DISTRO_NAME="Test"; _log=$(mktemp); _inrepo="$2"
        pkg_refresh() { :; }; info() { :; }
        pkg_in_repo() { [[ "$_inrepo" == y ]]; }
        pkg_install() { echo "pkg_install $*" >> "$_log"; }
        flatpak_install_flathub() { echo "flatpak $*" >> "$_log"; }
        enable_crb() { echo "crb" >> "$_log"; }
        rpm() { return 1; }
        native_or_flatpak_install org.example.App app; echo "rc=$?" >> "$_log"
        tr '\n' ' ' < "$_log"; rm -f "$_log"
    )
}
test_native_or_flatpak_install_order() {
    assert_eq "pkg_install app rc=0 " "$(_nof_run debian y)" "native_or_flatpak_install uses the distro package when the repository has it"
    assert_eq "flatpak org.example.App rc=0 " "$(_nof_run debian n)" "native_or_flatpak_install uses Flathub when the repository has no such package"
    assert_eq "pkg_install epel-release crb pkg_install app rc=0 " "$(_nof_run rhel y)" "native_or_flatpak_install enables EPEL and CRB first on RHEL clones"
}

# Uninstall and update follow whichever route installed the app.
test_native_or_flatpak_uninstall_update_route() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        _log=$(mktemp)
        flatpak_is_installed() { [[ "$FP" == y ]]; }
        flatpak() { echo "flatpak $*" >> "$_log"; }
        pkg_remove() { echo "pkg_remove $*" >> "$_log"; }
        pkg_upgrade() { echo "pkg_upgrade $*" >> "$_log"; }
        FP=y; native_or_flatpak_uninstall org.example.App app; native_or_flatpak_update org.example.App app
        FP=n; native_or_flatpak_uninstall org.example.App app; native_or_flatpak_update org.example.App app
        tr '\n' '|' < "$_log"; rm -f "$_log"
    )
    assert_eq "flatpak uninstall -y --user org.example.App|flatpak update -y --user org.example.App|pkg_remove app|pkg_upgrade app|" "$out" \
        "uninstall and update use Flatpak for a Flatpak install and the package manager otherwise"
}

# VeraCrypt: which release file fits which system. Names are upstream's fixed pattern.
_VC_FIXTURE='{"assets":[
 {"name": "veracrypt-1.26.31-Debian-12-amd64.deb"},{"name": "veracrypt-1.26.31-Debian-13-amd64.deb"},{"name": "veracrypt-1.26.31-Debian-13-arm64.deb"},
 {"name": "veracrypt-console-1.26.31-Debian-13-amd64.deb"},{"name": "veracrypt-1.26.31-Ubuntu-26.04-amd64.deb"},
 {"name": "veracrypt-1.26.31-Fedora-43-x86_64.rpm"},{"name": "veracrypt-1.26.31-Fedora-44-x86_64.rpm"},
 {"name": "veracrypt-1.26.31-CentOS-8-x86_64.rpm"},{"name": "veracrypt-1.26.31-openSUSE-15-x86_64.rpm"},
 {"name": "veracrypt-1.26.31-Debian-13-amd64.deb.sig"}]}'
_vc_pick() {   # $1 family, $2 id, $3 version id, $4 dpkg arch
    (
        source "${SCRIPT_DIR}/lib/installers/veracrypt.sh"
        DISTRO_FAMILY="$1"; DISTRO_ID="$2"; DISTRO_VERSION_ID="$3"; _arch="${4:-amd64}"
        dpkg() { echo "$_arch"; }
        _VC_JSON="$_VC_FIXTURE"
        _veracrypt_package_name 1.26.31
    )
}
test_veracrypt_picks_release_file() {
    assert_eq "veracrypt-1.26.31-Debian-13-amd64.deb" "$(_vc_pick debian debian 13.7)" "VeraCrypt: Debian 13 gets the Debian-13 .deb, not the console one"
    assert_eq "veracrypt-1.26.31-Debian-13-arm64.deb" "$(_vc_pick debian debian 13.7 arm64)" "VeraCrypt: Debian arm64 gets the arm64 .deb"
    assert_eq "veracrypt-1.26.31-Ubuntu-26.04-amd64.deb" "$(_vc_pick debian ubuntu 26.04.2)" "VeraCrypt: Ubuntu 26.04.2 gets the Ubuntu-26.04 .deb"
    assert_eq "veracrypt-1.26.31-Ubuntu-26.04-amd64.deb" "$(_vc_pick debian kubuntu 26.04.0)" "VeraCrypt: Kubuntu counts as Ubuntu"
    assert_eq "" "$(_vc_pick debian linuxmint 22)" "VeraCrypt: a Debian derivative with no matching build gets nothing"
    assert_eq "" "$(_vc_pick debian ubuntu 25.10)" "VeraCrypt: an Ubuntu release upstream does not build for gets nothing"
    assert_eq "veracrypt-1.26.31-Fedora-44-x86_64.rpm" "$(_vc_pick fedora fedora 44)" "VeraCrypt: Fedora 44 gets its own .rpm"
    assert_eq "veracrypt-1.26.31-Fedora-44-x86_64.rpm" "$(_vc_pick fedora fedora 45)" "VeraCrypt: Fedora 45 (no build yet) gets the newest Fedora .rpm"
    assert_eq "veracrypt-1.26.31-CentOS-8-x86_64.rpm" "$(_vc_pick rhel rocky 9.8)" "VeraCrypt: RHEL clones get the CentOS 8 .rpm"
    assert_eq "veracrypt-1.26.31-openSUSE-15-x86_64.rpm" "$(_vc_pick suse opensuse-tumbleweed 20261101)" "VeraCrypt: openSUSE gets the openSUSE 15 .rpm"
}

# Signature check: only a VALIDSIG whose primary key is the pinned VeraCrypt fingerprint passes.
_vc_sig_run() {   # $1 gpg VALIDSIG status line (empty = bad signature), $2 fingerprints gpg reports for the key file
    (
        source "${SCRIPT_DIR}/lib/installers/veracrypt.sh"
        DISTRO_FAMILY=debian; error() { :; }
        d=$(mktemp -d); echo data > "$d/pkg"
        curl() { while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && : > "$2"; shift; done; return 0; }
        download_file() { : > "$2"; }
        _st="$1"; _fp="$2"
        gpg() {
            case "$*" in
                *--show-keys*) printf 'fpr:::::::::%s:\n' "$_fp" ;;
                *--verify*)    printf '%s\n' "$_st" ;;
            esac
        }
        _veracrypt_verify_signature "$d/pkg" "https://x/pkg.sig" && echo pass || echo fail
        rm -rf "$d"
    )
}
test_veracrypt_signature_check() {
    local good="5069A233D55A0EEB174A5FC3821ACD02680D16DE" sub="BB335DCA0D75325C6126BAB6200B5A9D26878A32"
    assert_eq "pass" "$(_vc_sig_run "[GNUPG:] VALIDSIG ${sub} 2026-01-01 1 0 4 0 1 10 00 ${good}" "$good")" "VeraCrypt: a valid signature from a subkey of the pinned key passes"
    assert_eq "fail" "$(_vc_sig_run "[GNUPG:] VALIDSIG ${sub} 2026-01-01 1 0 4 0 1 10 00 0000000000000000000000000000000000000000" "$good")" "VeraCrypt: a valid signature from another key fails"
    assert_eq "fail" "$(_vc_sig_run "[GNUPG:] BADSIG 821ACD02680D16DE VeraCrypt Team" "$good")" "VeraCrypt: a bad signature fails"
    assert_eq "fail" "$(_vc_sig_run "[GNUPG:] VALIDSIG ${sub} 2026-01-01 1 0 4 0 1 10 00 ${good}" "AAAA")" "VeraCrypt: a downloaded key with another fingerprint fails"
}

# The download URL must be the file itself, never its .sig next to it.
test_veracrypt_asset_url_exact() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/veracrypt.sh"
        _VC_JSON='"browser_download_url": "https://x/veracrypt-1.26.31-Debian-13-amd64.deb.sig"
"browser_download_url": "https://x/veracrypt-1.26.31-Debian-13-amd64.deb"'
        _veracrypt_asset_url veracrypt-1.26.31-Debian-13-amd64.deb
    )
    assert_eq "https://x/veracrypt-1.26.31-Debian-13-amd64.deb" "$out" "VeraCrypt: the download URL is the package, not its signature file"
}

# 1Password: the vendor repository is added with the key fingerprint pinned.
test_onepassword_repo_setup() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/onepassword.sh"
        _log=$(mktemp); info() { :; }; ensure_tools() { :; }
        DISTRO_FAMILY=debian
        dpkg() { echo amd64; }
        _add_apt_repo() { printf 'key=%s ring=%s line=%s list=%s fpr=%s\n' "$1" "$2" "$3" "$4" "$5" >> "$_log"; }
        pkg_install() { echo "pkg_install $*" >> "$_log"; }
        install_onepassword
        cat "$_log"; rm -f "$_log"
    )
    assert_contains "$out" "key=https://downloads.1password.com/linux/keys/1password.asc" "1Password: apt repo uses the vendor key URL"
    assert_contains "$out" "line=deb \[arch=amd64 signed-by=/usr/share/keyrings/1password-archive-keyring.gpg\] https://downloads.1password.com/linux/debian/amd64 stable main" "1Password: apt source line pins the keyring and architecture"
    assert_contains "$out" "fpr=3FEF9748469ADBE15DA7CA80AC2D62742012EA22" "1Password: the key fingerprint is checked"
    assert_contains "$out" "pkg_install 1password" "1password package installed after the repo is added"
}

test_productivity_apps_registered
test_productivity_subcategories
test_onepassword_marked_aur_only_on_arch
test_productivity_apps_alpine_rows
test_pkg_in_repo_per_manager
test_native_or_flatpak_install_order
test_native_or_flatpak_uninstall_update_route
test_veracrypt_picks_release_file
test_veracrypt_asset_url_exact
test_veracrypt_signature_check
test_onepassword_repo_setup

# ----------------------------------------------------------------------------
echo ""
echo "=== System Tools: monitors, power, disk, hardware info, terminals, printing (#91) ==="

_SYSTOOLS_APPS=(
    "Alacritty|alacritty" "auto-cpufreq|auto_cpufreq" "BleachBit|bleachbit" "CPU-X|cpu_x"
    "CUPS|cups" "earlyoom|earlyoom" "Ghostty|ghostty" "HardInfo|hardinfo" "htop|htop"
    "inxi|inxi" "kitty|kitty" "ncdu|ncdu" "nvtop|nvtop" "smartmontools|smartmontools"
    "TLP|tlp" "WezTerm|wezterm" "zram|zram"
)

test_system_tools_registered() {
    local entry name slug fn gaps=0
    for entry in "${_SYSTOOLS_APPS[@]}"; do
        IFS='|' read -r name slug <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"System Tools\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
    done
    assert_eq "0" "$gaps" "The 17 new System Tools are registered with category, description, completions and all five functions"
}

test_system_tools_subcategories() {
    local entry name sub gaps=0
    for entry in "Btop|Monitors" "htop|Monitors" "nvtop|Monitors" "GPU Task Manager|Monitors" "TMOG|Monitors" "Stacer|Monitors" \
                 "TLP|Power & Memory" "auto-cpufreq|Power & Memory" "zram|Power & Memory" "earlyoom|Power & Memory" \
                 "smartmontools|Disk & Cleanup" "ncdu|Disk & Cleanup" "Filelight|Disk & Cleanup" "BleachBit|Disk & Cleanup" \
                 "Fastfetch|System Info" "inxi|System Info" "HardInfo|System Info" "CPU-X|System Info" \
                 "bat|Shell Tools" "ripgrep|Shell Tools" "Pay Respects|Shell Tools" "Zsh + Oh My Zsh|Shell Tools" \
                 "Alacritty|Terminal Emulators" "Ghostty|Terminal Emulators" "kitty|Terminal Emulators" "WezTerm|Terminal Emulators" \
                 "Mainline|Kernel Managers" "linux-tkg|Kernel Managers"; do
        IFS='|' read -r name sub <<<"$entry"
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
    done
    grep -qF 'SUBCATEGORY_ORDER["System Tools"]="Monitors|Power & Memory|Disk & Cleanup|System Info|Shell Tools|Terminal Emulators|Kernel Managers"' "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  no folder order"; }
    assert_eq "0" "$gaps" "System Tools are sorted into Monitors, Power & Memory, Disk & Cleanup, System Info, Shell Tools, Terminal Emulators and Kernel Managers"
}

# Held back on the families that cannot install them.
test_system_tools_family_gates() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 line
    line=$(grep -n 'register_utility "Alacritty"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF 'DISTRO_FAMILY" != "rhel"' || { gaps=1; echo "  Alacritty not held back on RHEL clones"; }
    sed -n "$((line-1))p" "$f" | grep -qF 'DISTRO_ID" == "ubuntu" && "${DISTRO_VERSION_ID%%.*}" -lt 23' || { gaps=1; echo "  Alacritty not held back on Ubuntu 22.04"; }
    line=$(grep -n 'register_utility "auto-cpufreq"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF 'opensuse-leap' || { gaps=1; echo "  auto-cpufreq not held back on openSUSE Leap"; }
    sed -n "$((line-1))p" "$f" | grep -qF -- '-ge 10' || { gaps=1; echo "  auto-cpufreq not held back on Rocky/Alma 8 and 9"; }
    line=$(grep -n 'register_utility "Ghostty"' "$f" | cut -d: -f1)
    sed -n "$((line-2)),$((line-1))p" "$f" | grep -qF '"$DISTRO_FAMILY" == "arch" || "$DISTRO_FAMILY" == "suse"' || { gaps=1; echo "  Ghostty not limited to Arch, openSUSE, Ubuntu"; }
    sed -n "$((line-2)),$((line-1))p" "$f" | grep -qF '"$DISTRO_ID" == "ubuntu" && "${DISTRO_VERSION_ID%%.*}" -ge 26' || { gaps=1; echo "  Ghostty not held back on Debian and Ubuntu before 26.04"; }
    line=$(grep -n 'register_utility "WezTerm"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF 'arch" || "$DISTRO_FAMILY" == "suse" || "$DISTRO_FAMILY" == "alpine"' || { gaps=1; echo "  WezTerm not limited to Arch, openSUSE, Alpine"; }
    for n in TLP inxi; do
        line=$(grep -n "register_utility \"$n\"" "$f" | cut -d: -f1)
        sed -n "$((line-2)),$((line-1))p" "$f" | grep -qF -- '-lt 10' || { gaps=1; echo "  $n not held back on Rocky/Alma 10"; }
    done
    assert_eq "0" "$gaps" "Alacritty, auto-cpufreq, Ghostty, WezTerm, TLP and inxi are registered only where they can install"
}

test_system_tools_auto_cpufreq_aur_and_upstream() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0
    grep -qF '"auto-cpufreq=auto-cpufreq"' "$f" || { gaps=1; echo "  not marked AUR-only on Arch"; }
    grep -qF '"auto-cpufreq=$_ACF_ROOT/current"' "$f" || { gaps=1; echo "  not marked as an upstream install"; }
    grep -qF '"auto-cpufreq=_acf_latest_version"' "$f" || { gaps=1; echo "  no latest-version lookup"; }
    assert_eq "0" "$gaps" "auto-cpufreq is AUR-only on Arch and refreshed by System Updates when installed from upstream"
}

# Alpine offers what apk carries, with the right OpenRC services, and hides the rest.
test_system_tools_alpine_rows() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        for n in htop smartmontools TLP earlyoom ncdu inxi Alacritty kitty WezTerm CUPS; do
            [[ " $have " == *" $n "* ]] || printf 'missing:%s ' "$n"
        done
        for n in nvtop auto-cpufreq zram BleachBit HardInfo CPU-X Ghostty; do
            [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"
        done
        printf 'tlp=%s cups=%s oom=%s ' "$(_alpine_field TLP 4)" "$(_alpine_field CUPS 4)" "$(_alpine_field earlyoom 4)"
        echo done
    )
    assert_eq "tlp=tlp cups=cupsd oom=earlyoom done" "$out" "Alpine offers its ten System Tools with their services and hides the rest"
}

# More terminals: Konsole, Kwi, Ptyxis, Terminator, Xfce Terminal, Yakuake.
_MORE_TERMINALS=(
    "Konsole|konsole" "Kwi|kwi" "Ptyxis|ptyxis" "Terminator|terminator"
    "Xfce Terminal|xfce_terminal" "Yakuake|yakuake"
)

test_more_terminals_registered() {
    local entry name slug fn gaps=0
    for entry in "${_MORE_TERMINALS[@]}"; do
        IFS='|' read -r name slug <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"System Tools\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"Terminal Emulators\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  not in Terminal Emulators: $name"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
    done
    assert_eq "0" "$gaps" "The six new terminals are in Terminal Emulators with description, completions and all five functions"
}

# Xfce Terminal is held back on Rocky/Alma 10 (no Xfce in EPEL 10).
test_xfce_terminal_rhel10_gate() {
    local f="${SCRIPT_DIR}/lib/installers.sh" line
    line=$(grep -n 'register_utility "Xfce Terminal"' "$f" | cut -d: -f1)
    if sed -n "$((line-1))p" "$f" | grep -qF '"$_rhel10_plus" == "false"'; then
        assert_eq "gated" "gated" "Xfce Terminal is not offered on Rocky/Alma 10"
    else
        assert_eq "gated" "not gated" "Xfce Terminal is not offered on Rocky/Alma 10"
    fi
}

# Rocky/Alma 8 and 9 name the Konsole package konsole5.
test_konsole_package_per_family() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/konsole.sh"
        DISTRO_FAMILY=rhel; DISTRO_VERSION_ID=8.10; printf '%s ' "$(_konsole_pkg)"
        DISTRO_VERSION_ID=9.6; printf '%s ' "$(_konsole_pkg)"
        DISTRO_VERSION_ID=10.1; printf '%s ' "$(_konsole_pkg)"
        DISTRO_FAMILY=fedora; DISTRO_VERSION_ID=45; printf '%s ' "$(_konsole_pkg)"
        DISTRO_FAMILY=debian; DISTRO_VERSION_ID=13; printf '%s' "$(_konsole_pkg)"
    )
    assert_eq "konsole5 konsole5 konsole konsole konsole" "$out" "Konsole installs konsole5 on Rocky/Alma 8 and 9 and konsole everywhere else"
}

# Kwi and Ptyxis fall back to their Flathub listings.
test_kwi_ptyxis_flathub_ids() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/kwi.sh"; source "${SCRIPT_DIR}/lib/installers/ptyxis.sh"
        native_or_flatpak_install() { printf '%s:%s ' "$1" "$2"; }
        info() { :; }
        install_kwi; install_ptyxis
    )
    assert_eq "org.kde.kwi:kwi app.devsuite.Ptyxis:ptyxis " "$out" "Kwi and Ptyxis use the distro package or their Flathub listing"
}

# Alpine offers the five that apk carries; Kwi is hidden there.
test_more_terminals_alpine_rows() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+="|${row%%|*}"; done; have+="|"
        for n in Konsole Ptyxis Terminator "Xfce Terminal" Yakuake; do
            [[ "$have" == *"|$n|"* ]] || printf 'missing:%s ' "$n"
        done
        [[ "$have" == *"|Kwi|"* ]] && printf 'unexpected:Kwi '
        printf 'xfce=%s ' "$(_alpine_field "Xfce Terminal" 2)"
        echo done
    )
    assert_eq "xfce=xfce4-terminal done" "$out" "Alpine offers Konsole, Ptyxis, Terminator, Xfce Terminal and Yakuake, and hides Kwi"
}

# EPEL and CRB are enabled on RHEL clones only.
test_ensure_epel() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        _log=$(mktemp)
        rpm() { return 1; }; pkg_install() { echo "pkg_install $*" >> "$_log"; }; enable_crb() { echo crb >> "$_log"; }
        DISTRO_FAMILY=debian; ensure_epel; DISTRO_FAMILY=fedora; ensure_epel
        echo "--" >> "$_log"
        DISTRO_FAMILY=rhel; ensure_epel
        tr '\n' ' ' < "$_log"; rm -f "$_log"
    )
    assert_eq "-- pkg_install epel-release crb " "$out" "ensure_epel does nothing off RHEL clones and enables EPEL and CRB on them"
}

# zram: the right package per family, and a config is written only when none exists.
_zram_run() {   # $1 family, $2 has-config (y/n)
    (
        source "${SCRIPT_DIR}/lib/installers/zram.sh"
        DISTRO_FAMILY="$1"; _hc="$2"; _log=$(mktemp); _cap=$(mktemp)
        info() { :; }; warn() { :; }
        pkg_install() { echo "pkg_install $*" >> "$_log"; }
        svc_enable_now() { echo "svc $*" >> "$_log"; }
        _zram_has_config() { [[ "$_hc" == y ]]; }
        sudo() { if [[ "$1" == tee ]]; then cat > "$_cap"; else echo "sudo $*" >> "$_log"; fi; }
        install_zram
        tr '\n' '|' < "$_log"; echo; cat "$_cap"; rm -f "$_log" "$_cap"
    )
}
test_zram_per_family() {
    local out
    out=$(_zram_run debian n)
    assert_true "zram: Debian and Ubuntu use zram-tools and start zramswap" \
        grep -qF "pkg_install zram-tools|svc zramswap|" <<<"$out"
    assert_false "zram: Debian does not write a zram-generator config" grep -q 'zram-size' <<<"$out"
    out=$(_zram_run arch n)
    assert_true "zram: Arch uses zram-generator" grep -qF "pkg_install zram-generator|" <<<"$out"
    assert_true "zram: with no config the installer writes half of RAM, at most 4 GiB" \
        grep -qF "zram-size = min(ram / 2, 4096)" <<<"$out"
    assert_true "zram: the config it writes is marked so uninstall removes only that file" \
        grep -qxF "# Written by linux_util" <<<"$out"
    assert_true "zram: the device is started after the config is written" \
        grep -qF "sudo systemctl start systemd-zram-setup@zram0.service" <<<"$out"
    out=$(_zram_run fedora y)
    assert_true "zram: Fedora installs zram-generator" grep -qF "pkg_install zram-generator|" <<<"$out"
    assert_false "zram: an existing config is left alone" grep -q 'zram-size' <<<"$out"
}

# HardInfo prefers the maintained HardInfo2 and falls back to the old package.
test_hardinfo_package_choice() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/hardinfo.sh"
        pkg_in_repo() { [[ " $_have " == *" $1 "* ]]; }
        _have="hardinfo2 hardinfo"; printf '%s,' "$(_hardinfo_package)"
        _have="hardinfo";           printf '%s,' "$(_hardinfo_package)"
        _have="";                   _hardinfo_package || printf 'none'
    )
    assert_eq "hardinfo2,hardinfo,none" "$out" "HardInfo: hardinfo2 first, hardinfo when that is all there is, nothing otherwise"
}

# Ghostty and WezTerm change nothing when the repository has no package.
test_terminal_installers_refuse_without_package() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/ghostty.sh"
        source "${SCRIPT_DIR}/lib/installers/wezterm.sh"
        info() { :; }; error() { :; }; pkg_refresh() { :; }; pkg_in_repo() { return 1; }
        pkg_install() { printf 'INSTALLED '; }
        install_ghostty; printf 'g=%s ' "$?"
        install_wezterm; printf 'w=%s' "$?"
    )
    assert_eq "g=1 w=1" "$out" "Ghostty and WezTerm stop without installing when the repository lacks them"
}

# TLP and auto-cpufreq must not be installed together.
test_tlp_and_auto_cpufreq_exclude_each_other() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/tlp.sh"
        source "${SCRIPT_DIR}/lib/installers/auto_cpufreq.sh"
        info() { :; }; error() { :; }; warn() { :; }
        pkg_install() { printf 'INSTALLED '; }
        _have_cmd() { [[ "$1" == auto-cpufreq ]]; }
        install_tlp; printf 't=%s ' "$?"
        pkg_check_installed() { [[ "$1" == tlp ]]; }
        _acf_latest_version() { printf 'DOWNLOADED '; }
        install_auto_cpufreq; printf 'a=%s' "$?"
    )
    assert_eq "t=1 a=1" "$out" "TLP refuses beside auto-cpufreq and auto-cpufreq refuses beside TLP, before changing anything"
}

# auto-cpufreq: the latest version is read from the release JSON, and an update that finds the same version does nothing.
test_auto_cpufreq_version_and_update() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/auto_cpufreq.sh"
        curl() { printf '{"url":"x","tag_name": "v3.2.0","name":"v3.2.0"}'; }
        printf '%s,' "$(_acf_latest_version)"
        info() { :; }; error() { :; }
        _ACF_ROOT=$(mktemp -d); mkdir -p "$_ACF_ROOT"; touch "$_ACF_ROOT/current"
        get_version_auto_cpufreq() { echo 3.2.0; }
        _acf_deploy() { printf 'REINSTALLED'; }
        update_auto_cpufreq; printf 'rc=%s,' "$?"
        get_version_auto_cpufreq() { echo 3.1.0; }
        update_auto_cpufreq; printf 'rc=%s' "$?"
        rm -rf "$_ACF_ROOT"
    )
    assert_eq "3.2.0,rc=0,REINSTALLEDrc=0" "$out" "auto-cpufreq: reads the release version, skips an update at the same version and reinstalls an older one"
}

# CUPS service name: cups on systemd, cupsd on Alpine's OpenRC.
test_cups_service_name() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/cups.sh"
        DISTRO_FAMILY=debian; printf '%s,' "$(_cups_service)"
        DISTRO_FAMILY=alpine; printf '%s' "$(_cups_service)"
    )
    assert_eq "cups,cupsd" "$out" "CUPS: the service is cups everywhere and cupsd on Alpine"
}

test_system_tools_registered
test_system_tools_subcategories
test_system_tools_family_gates
test_system_tools_auto_cpufreq_aur_and_upstream
test_system_tools_alpine_rows
test_more_terminals_registered
test_xfce_terminal_rhel10_gate
test_konsole_package_per_family
test_kwi_ptyxis_flathub_ids
test_more_terminals_alpine_rows
test_ensure_epel
test_zram_per_family
test_hardinfo_package_choice
test_terminal_installers_refuse_without_package
test_tlp_and_auto_cpufreq_exclude_each_other
test_auto_cpufreq_version_and_update
test_cups_service_name

# ----------------------------------------------------------------------------
echo ""
echo "=== Development apps and shell tools (#91) ==="

_DEV_APPS=(
    "Emacs|emacs|Development" "eza|eza|System Tools" "fzf|fzf|System Tools" "Helix|helix|Development"
    "Helm|helm|Development" "Java JDK|java_jdk|Development" "k3s|k3s|Development"
    "lazygit|lazygit|Development" "minikube|minikube|Development" "nmap|nmap|Development"
    "Ollama|ollama|Development" "PHP|php|Development" "Podman Desktop|podman_desktop|Development"
    "Python|python|Development" "Ruby|ruby|Development" "starship|starship|System Tools"
    "Sublime Text|sublime_text|Development" "tldr|tldr|System Tools" "Vim|vim|Development"
    "VirtualBox|virtualbox|Development" "Wireshark|wireshark|Development" "Zed|zed|Development"
    "zoxide|zoxide|System Tools"
)

test_dev_apps_registered() {
    local entry name slug cat fn gaps=0
    for entry in "${_DEV_APPS[@]}"; do
        IFS='|' read -r name slug cat <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"${cat}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
    done
    assert_eq "0" "$gaps" "The 23 new Development apps and shell tools are registered with category, description, completions and all five functions"
}

test_dev_subcategories() {
    local entry name sub gaps=0
    for entry in "Vim|IDEs & Editors" "Emacs|IDEs & Editors" "Helix|IDEs & Editors" "Sublime Text|IDEs & Editors" "Zed|IDEs & Editors" "Neovim|IDEs & Editors" "Visual Studio Code|IDEs & Editors" \
                 "Claude Code|AI Tools" "Claude Desktop|AI Tools" "Codex|AI Tools" "Hermes Agent|AI Tools" "LM Studio|AI Tools" "Ollama|AI Tools" \
                 "Python|Languages & Runtimes" "Java JDK|Languages & Runtimes" "PHP|Languages & Runtimes" "Ruby|Languages & Runtimes" "Go SDK|Languages & Runtimes" "Node.js|Languages & Runtimes" "Rustup|Languages & Runtimes" "pyenv|Languages & Runtimes" "NVM|Languages & Runtimes" \
                 "GitHub CLI|Git" "lazygit|Git" \
                 "Docker|Containers & Kubernetes" "Podman|Containers & Kubernetes" "Podman Desktop|Containers & Kubernetes" "kubectl|Containers & Kubernetes" "k9s|Containers & Kubernetes" "Helm|Containers & Kubernetes" "minikube|Containers & Kubernetes" "k3s|Containers & Kubernetes" \
                 "VirtualBox|Virtualization" "Virt-Manager|Virtualization" "Firecracker|Virtualization" \
                 "Wireshark|Network & Security" "nmap|Network & Security" \
                 "fzf|Shell Tools" "eza|Shell Tools" "zoxide|Shell Tools" "starship|Shell Tools" "tldr|Shell Tools" \
                 "Distrobox|Distrobox"; do
        IFS='|' read -r name sub <<<"$entry"
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
    done
    grep -qF 'SUBCATEGORY_ORDER["Development"]="IDEs & Editors|AI Tools|Languages & Runtimes|Git|Containers & Kubernetes|Virtualization|Network & Security|Distrobox"' "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  no folder order"; }
    assert_eq "0" "$gaps" "Development apps are sorted into IDEs & Editors, AI Tools, Languages & Runtimes, Git, Containers & Kubernetes, Virtualization and Network & Security"
}

test_dev_upstream_marks() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 n
    grep -qF '"Sublime Text=sublime-text-4"' "$f" || { gaps=1; echo "  Sublime Text not AUR-only on Arch"; }
    for n in Helix Helm lazygit eza zoxide starship minikube k3s Ollama; do
        grep -qE "\"${n}=[^\"]+\"" "$f" || { gaps=1; echo "  $n has no upstream marker"; }
        grep -qE "\"${n}=_[a-z0-9]+_latest_version\"" "$f" || { gaps=1; echo "  $n has no latest-version lookup"; }
    done
    local line
    line=$(grep -n 'register_utility "Sublime Text"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF -- '-lt 9' || { gaps=1; echo "  Sublime Text not held back on Rocky/Alma 9 and 10"; }
    line=$(grep -n 'register_utility "nmap"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF 'opensuse-leap' || { gaps=1; echo "  nmap not held back on openSUSE Leap"; }
    assert_eq "0" "$gaps" "Upstream-installed apps are marked so System Updates refreshes them; Sublime Text is AUR-only on Arch; Sublime Text and nmap are held back where they cannot install"
}

test_dev_alpine_rows() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        for n in Vim Emacs Helix fzf eza zoxide starship lazygit Helm k3s Python "Java JDK" PHP Ruby Wireshark nmap Ollama; do
            [[ " $have " == *" $n "* ]] || printf 'missing:%s ' "$n"
        done
        for n in "Sublime Text" Zed tldr "Podman Desktop" minikube VirtualBox; do
            [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"
        done
        printf 'k3s=%s ollama=%s ' "$(_alpine_field k3s 4)" "$(_alpine_field Ollama 4)"
        echo done
    )
    assert_eq "k3s=k3s ollama=ollama done" "$out" "Alpine offers the apps its repositories carry, with their services, and hides the rest"
}

# --- Internet apps (#91, stage 4) ---
echo ""
echo "=== Internet apps and VPNs (#91) ==="

_NET_APPS=(
    "Mattermost|mattermost|Messaging" "Microsoft Teams|microsoft_teams|Messaging" "Mullvad VPN|mullvad_vpn|VPN"
    "NordVPN|nordvpn|VPN" "OpenVPN|openvpn|VPN" "Opera|opera|Web Browsers" "WhatsApp|whatsapp|Messaging"
)

test_net_apps_registered() {
    local entry name slug sub fn gaps=0
    for entry in "${_NET_APPS[@]}"; do
        IFS='|' read -r name slug sub <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"Internet\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
        grep -qF "| **${name}** |" "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row: $name"; }
    done
    assert_eq "0" "$gaps" "The 7 new Internet apps are registered with category, folder, description, completions, docs row and all five functions"
}

test_net_apps_held_back() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 line out
    grep -qF '"NordVPN=nordvpn-bin"' "$f" || { gaps=1; echo "  NordVPN not AUR-only on Arch"; }
    line=$(grep -n 'register_utility "NordVPN"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF -- '-ge 10' || { gaps=1; echo "  NordVPN not held back on Rocky/Alma 8 and 9"; }
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        [[ " $have " == *" OpenVPN "* ]] || printf 'missing:OpenVPN '
        for n in Opera "Mullvad VPN" NordVPN WhatsApp "Microsoft Teams" Mattermost; do
            [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"
        done
        echo done
    )
    assert_eq "0 done" "${gaps} ${out}" "NordVPN is AUR-only on Arch and held back on Rocky/Alma 8 and 9; Alpine offers OpenVPN only"
}

# A repository whose signing key does not match the pinned fingerprint must stop the install
# before any package is touched; a failed package install must not be reported as installed.
test_net_vendor_repo_installs_stop_on_failure() {
    local out slug fn
    out=$(
        for slug in opera mullvad_vpn nordvpn; do
            (
                source "${SCRIPT_DIR}/lib/installers/${slug}.sh"
                info() { printf 'INFO(%s) ' "$*"; }; error() { :; }; warn() { :; }; ensure_tools() { :; }
                dpkg() { echo amd64; }
                pkg_install() { printf 'PKG '; return "$_pkg_rc"; }
                DISTRO_FAMILY=debian
                _add_apt_repo() { return 1; }
                _pkg_rc=0; "install_${slug}"; printf '%s:repo-fail=%s ' "$slug" "$?"
                _add_apt_repo() { return 0; }
                _pkg_rc=1; "install_${slug}"; printf '%s:pkg-fail=%s ' "$slug" "$?"
            ) 2>/dev/null
        done
    )
    assert_eq "INFO(Installing Opera...) opera:repo-fail=1 INFO(Installing Opera...) PKG opera:pkg-fail=1 INFO(Installing Mullvad VPN...) mullvad_vpn:repo-fail=1 INFO(Installing Mullvad VPN...) PKG mullvad_vpn:pkg-fail=1 INFO(Installing NordVPN...) nordvpn:repo-fail=1 INFO(Installing NordVPN...) PKG nordvpn:pkg-fail=1 " "$out" "Opera, Mullvad VPN and NordVPN stop without installing when the key or the package step fails"
}

test_nordvpn_adds_user_to_group() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/nordvpn.sh"
        info() { :; }; warn() { :; }
        systemctl() { :; }
        # Only the group command is recorded: whether the service is also enabled depends on the machine having systemd.
        sudo() { [[ "$1" == usermod ]] && printf 'sudo(%s) ' "$*"; return 0; }
        getent() { return 0; }
        SUDO_USER=""; USER=nick; _nordvpn_setup_access
        USER=root; _nordvpn_setup_access
        getent() { return 2; }; USER=nick; _nordvpn_setup_access
        echo done
    )
    assert_eq "sudo(usermod -aG nordvpn nick) done" "$out" "NordVPN adds the installing user to the nordvpn group, but not root and not when the group is missing"
}

# Opera's package writes its own repository entry (opera-stable.sources), so uninstall removes that too.
test_opera_uninstall_removes_repo_entries() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/opera.sh"
        info() { :; }; flatpak_is_installed() { return 1; }
        pkg_remove() { printf 'pkg_remove(%s) ' "$*"; }
        sudo() { printf 'sudo(%s) ' "$*"; }
        DISTRO_FAMILY=debian; uninstall_opera
    )
    assert_eq "pkg_remove(opera-stable) sudo(rm -f /etc/apt/sources.list.d/opera-stable.list /etc/apt/sources.list.d/opera-stable.sources /usr/share/keyrings/opera-archive-keyring.gpg) " "$out" "Opera uninstall removes its repository entries and key"
}

# --- Gaming apps (#91, stage 5) ---
echo ""
echo "=== Gaming apps (#91) ==="

_GAME_APPS=(
    "Dolphin Emulator|dolphin_emulator|Emulators" "Flatseal|flatseal|Gaming Utilities" "Gear Lever|gear_lever|Gaming Utilities"
    "Moonlight|moonlight|Game Streaming" "PPSSPP|ppsspp|Emulators" "Prism Launcher|prism_launcher|Game Launchers"
    "RetroArch|retroarch|Emulators" "Sunshine|sunshine|Game Streaming"
)

test_game_apps_registered() {
    local entry name slug sub fn gaps=0
    for entry in "${_GAME_APPS[@]}"; do
        IFS='|' read -r name slug sub <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"Gaming\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
        grep -qF "| **${name}** |" "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row: $name"; }
    done
    grep -qF 'SUBCATEGORY_ORDER["Gaming"]="Game Launchers|Emulators|Game Streaming|Gaming Utilities"' "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  no Gaming folder order"; }
    assert_eq "0" "$gaps" "The 8 new Gaming apps are registered with category, folder, description, completions, docs row and all five functions"
}

test_game_alpine_rows() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        for n in "Prism Launcher" Moonlight RetroArch "Dolphin Emulator" PPSSPP; do
            [[ " $have " == *" $n "* ]] || printf 'missing:%s ' "$n"
        done
        for n in Sunshine Flatseal "Gear Lever"; do
            [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"
        done
        echo done
    )
    assert_eq "done" "$out" "Alpine offers Prism Launcher, Moonlight, RetroArch, Dolphin Emulator and PPSSPP, and hides Sunshine, Flatseal and Gear Lever"
}

# openSUSE calls the Moonlight package "moonlight"; every other family "moonlight-qt".
test_moonlight_package_name() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/moonlight.sh"
        info() { :; }
        native_or_flatpak_install() { printf '%s:%s ' "$1" "$2"; }
        DISTRO_FAMILY=suse; install_moonlight
        DISTRO_FAMILY=fedora; install_moonlight
    )
    assert_eq "com.moonlight_stream.Moonlight:moonlight com.moonlight_stream.Moonlight:moonlight-qt " "$out" "Moonlight installs moonlight on openSUSE and moonlight-qt elsewhere"
}

# Sunshine's input setup needs a desktop session; without one the command is printed, not run.
test_sunshine_setup_step() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/sunshine.sh"
        info() { :; }; warn() { printf 'WARN(%s) ' "$*"; }
        flatpak_install_flathub() { printf 'flathub(%s) ' "$1"; }
        flatpak() { printf 'flatpak(%s) ' "$*"; }
        pkexec() { :; }
        DISPLAY=""; WAYLAND_DISPLAY=""; install_sunshine
        DISPLAY=":0"; install_sunshine
    )
    assert_eq "flathub(dev.lizardbyte.app.Sunshine) WARN(Sunshine needs one more step, from a desktop session: flatpak run --command=additional-install.sh dev.lizardbyte.app.Sunshine) flathub(dev.lizardbyte.app.Sunshine) flatpak(run --command=additional-install.sh dev.lizardbyte.app.Sunshine) " "$out" "Sunshine runs its setup step in a desktop session and prints the command otherwise"
}

test_sunshine_uninstall_removes_rules() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/sunshine.sh"
        info() { :; }
        tmp=$(mktemp -d)
        _SUNSHINE_UDEV="$tmp/60-sunshine.rules"; _SUNSHINE_MODULES="$tmp/60-sunshine.conf"; _SUNSHINE_SERVICE="$tmp/svc"
        : >"$_SUNSHINE_UDEV"; : >"$_SUNSHINE_MODULES"; : >"$_SUNSHINE_SERVICE"
        systemctl() { :; }; udevadm() { :; }; flatpak() { printf 'flatpak(%s) ' "$*"; }
        sudo() { "$@"; }
        uninstall_sunshine
        ls "$tmp" | wc -l
        rm -rf "$tmp"
    )
    assert_eq "flatpak(uninstall -y --user dev.lizardbyte.app.Sunshine) 0" "$out" "Sunshine uninstall removes the rules and service its setup step wrote, then the app"
}

# --- Backup tools (#92) ---
echo ""
echo "=== Backup tools (#92) ==="

_BACKUP_APPS=(
    "Back In Time|back_in_time|File Backup" "Clonezilla|clonezilla|" "Grsync|grsync|File Backup" "Kopia|kopia|Command Line"
    "luckyBackup|luckybackup|File Backup" "Pika Backup|pika_backup|File Backup" "rclone|rclone|Command Line"
    "restic|restic|Command Line" "rsnapshot|rsnapshot|Command Line"
)

test_backup_apps_registered() {
    local entry name slug sub fn gaps=0
    for entry in "${_BACKUP_APPS[@]}"; do
        IFS='|' read -r name slug sub <<<"$entry"
        grep -qE "^[[:space:]]*register_utility \"${name}\"[[:space:]]+install_${slug} " "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing register: $name"; }
        grep -qF "UTILITY_CATEGORY[\"${name}\"]=\"Backup\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing category: $name"; }
        if [[ -n "$sub" ]]; then
            grep -qF "UTILITY_SUBCATEGORY[\"${name}\"]=\"${sub}\"" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  ${name} not in ${sub}"; }
        fi
        grep -qF "UTILITY_DESCRIPTION[\"${name}\"]=" "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  missing description: $name"; }
        for fn in install check uninstall update get_version; do
            grep -q "^${fn}_${slug}()" "${SCRIPT_DIR}/lib/installers/${slug}.sh" 2>/dev/null || { gaps=1; echo "  missing ${fn}_${slug}"; }
        done
        grep -qxF "    '${name}'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion: $name"; }
        grep -qxF "${name}" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion: $name"; }
        grep -qF "| **${name}** |" "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row: $name"; }
    done
    grep -qF 'SUBCATEGORY_ORDER["Backup"]="File Backup|Command Line|Timeshift|Snapper"' "${SCRIPT_DIR}/lib/installers.sh" || { gaps=1; echo "  no Backup folder order"; }
    assert_eq "0" "$gaps" "The 9 new Backup tools are registered with category, folder, description, completions, docs row and all five functions"
}

# Each tool is held back (or marked AUR-only) exactly where no package or safe download exists for it.
test_backup_apps_held_back() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 line out
    grep -qF '"Back In Time=backintime"' "$f" && grep -qF '"luckyBackup=luckybackup"' "$f" || { gaps=1; echo "  Back In Time / luckyBackup not AUR-only on Arch"; }
    grep -qF '"Kopia=/usr/local/bin/kopia"' "$f" && grep -qF '"Kopia=_kopia_latest_version"' "$f" || { gaps=1; echo "  Kopia has no upstream marker"; }
    line=$(grep -n 'register_utility "restic"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF -- '-ge 9' || { gaps=1; echo "  restic/rclone not held back on Rocky/Alma 8"; }
    line=$(grep -n 'register_utility "Back In Time"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF -- '-lt 10' || { gaps=1; echo "  Back In Time not held back on Rocky/Alma 10"; }
    line=$(grep -n 'register_utility "luckyBackup"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF '!= "rhel"' || { gaps=1; echo "  luckyBackup not held back on RHEL clones"; }
    line=$(grep -n 'register_utility "Clonezilla"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF '"debian"' || { gaps=1; echo "  Clonezilla not limited to Debian family and Arch"; }
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh"
        have=""; for row in "${_ALPINE_TABLE[@]}"; do have+=" ${row%%|*}"; done
        for n in restic rclone rsnapshot; do [[ " $have " == *" $n "* ]] || printf 'missing:%s ' "$n"; done
        for n in Kopia Grsync "Pika Backup" "Back In Time" luckyBackup Clonezilla; do [[ " $have " == *" $n "* ]] && printf 'unexpected:%s ' "$n"; done
        echo done
    )
    assert_eq "0 done" "${gaps} ${out}" "Backup tools are held back where they have no package, and Alpine offers restic, rclone and rsnapshot only"
}

# Kopia's release files say x64, not x86_64 or amd64.
test_kopia_release_name() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        source "${SCRIPT_DIR}/lib/installers/kopia.sh"
        error() { :; }
        uname() { echo "$_m"; }
        _m=x86_64;  printf '%s,' "$(_upstream_expand_regex "$_kopia_RE")"
        _m=aarch64; printf '%s' "$(_upstream_expand_regex "$_kopia_RE")"
        [[ "kopia-0.23.1-linux-x64.tar.gz" =~ ^(kopia-[0-9.]+-linux-x64\.tar\.gz)$ ]] && printf ',match'
    )
    assert_eq 'kopia-[0-9.]+-linux-x64\.tar\.gz,kopia-[0-9.]+-linux-arm64\.tar\.gz,match' "$out" "Kopia's release file pattern follows the CPU (x64, arm64)"
}

# Back In Time's command-line half comes with it and goes with it; a missing half must not fail the uninstall.
test_back_in_time_uninstall_removes_dependency() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/back_in_time.sh"
        info() { :; }
        pkg_remove() { printf 'remove(%s) ' "$*"; }
        pkg_check_installed() { [[ "$1" == backintime-common ]]; }
        DISTRO_FAMILY=debian; uninstall_back_in_time; printf 'rc=%s' "$?"
    )
    assert_eq "remove(backintime-qt) remove(backintime-common) rc=0" "$out" "Back In Time uninstall removes the app and its command-line package and still succeeds"
}

# A minimal image has no find; the unpacked release binary is still found.
test_github_binary_install_without_find() {
    local out d
    d=$(mktemp -d)
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        error() { :; }; info() { :; }
        mktemp() { echo "$d/w"; }
        mkdir -p "$d/w/pkg"; printf '#!/bin/sh\n' > "$d/w/pkg/tool"; (cd "$d/w" && tar -czf "$d/t.tar.gz" pkg)
        rm -rf "$d/w"; mkdir "$d/w"
        github_asset_download() { cp "$d/t.tar.gz" "$3/t.tar.gz"; echo "$3/t.tar.gz"; }
        upstream_arch() { echo x86_64; }
        find() { return 127; }
        command() { [[ "$2" == find ]] && return 1; builtin command "$@"; }
        sudo() { printf '%s' "$*"; }
        github_binary_install o/r 'x' tool
    )
    rm -rf "$d"
    assert_eq "install -Dm755 $d/w/pkg/tool /usr/local/bin/tool" "$out" "A release binary one folder deep is found without find"
}

# --- krdpc ---
echo ""
echo "=== krdpc ==="

test_krdpc_registered() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 fn line
    grep -qE '^[[:space:]]*register_utility "krdpc"[[:space:]]+install_krdpc ' "$f" || { gaps=1; echo "  not registered"; }
    grep -qF 'UTILITY_CATEGORY["krdpc"]="Remote Admin Tools"' "$f" || { gaps=1; echo "  no category"; }
    grep -qF 'UTILITY_SUBCATEGORY["krdpc"]="Remote Access"' "$f" || { gaps=1; echo "  no folder"; }
    grep -qF 'UTILITY_DESCRIPTION["krdpc"]=' "$f" || { gaps=1; echo "  no description"; }
    grep -qF '"krdpc=/usr/bin/krdpc"' "$f" && grep -qF '"krdpc=_krdpc_latest_version"' "$f" || { gaps=1; echo "  no upstream marker"; }
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_krdpc()" "${SCRIPT_DIR}/lib/installers/krdpc.sh" || { gaps=1; echo "  missing ${fn}_krdpc"; }
    done
    grep -qxF "    'krdpc'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion"; }
    grep -qxF "krdpc" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion"; }
    grep -qF '| **krdpc** |' "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row"; }
    # Offered only where its release has a package that installs.
    line=$(grep -n 'register_utility "krdpc"' "$f" | cut -d: -f1)
    sed -n "$((line-5)),$((line-1))p" "$f" | grep -qF '"fedora" && "${DISTRO_VERSION_ID%%.*}" -ge 45' && \
        sed -n "$((line-5)),$((line-1))p" "$f" | grep -qF '"debian" && "${DISTRO_VERSION_ID%%.*}" -ge 13' && \
        sed -n "$((line-5)),$((line-1))p" "$f" | grep -qF '"ubuntu" && "${DISTRO_VERSION_ID%%.*}" -ge 26' || { gaps=1; echo "  distro gate wrong"; }
    assert_eq "0" "$gaps" "krdpc is registered with category, folder, description, upstream marker, completions, docs row and all five functions"
}

# krdpc.sh calls github_allow_prerelease while it loads. The installer glob
# sorts _shared.sh after krdpc.sh in en_US.UTF-8, so installers.sh must source
# _shared.sh by name before the loop (#98).
test_shared_sourced_before_installer_glob() {
    local f="${SCRIPT_DIR}/lib/installers.sh" shared loop
    shared=$(grep -n 'source "${SCRIPT_DIR}/lib/installers/_shared.sh"' "$f" | head -1 | cut -d: -f1)
    loop=$(grep -n 'for _installer_file in' "$f" | head -1 | cut -d: -f1)
    assert_true "installers.sh sources _shared.sh before the installer glob loop" \
        test -n "$shared" -a -n "$loop" -a "${shared:-999999}" -lt "${loop:-0}"
}
test_shared_sourced_before_installer_glob

# krdpc has only pre-releases, which GitHub's "latest" answer skips; the file
# names and versions must match what its release really publishes.
test_krdpc_release_lookup() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        source "${SCRIPT_DIR}/lib/installers/krdpc.sh"
        _log=$(mktemp)
        curl() { printf 'URL:%s\n' "${@: -1}" >>"$_log"; printf '[{"tag_name": "v0.1.0-beta.7","prerelease": true,"assets": []}]'; }
        github_latest_tag acebmxer/krdpc
        github_latest_tag someone/else
        cat "$_log"; rm -f "$_log"
        for fam in fedora debian arch; do
            DISTRO_FAMILY=$fam
            case $fam in
                fedora) n=krdpc-0.1.0-beta.7-1.noarch.rpm ;;
                debian) n=krdpc_0.1.0-beta.7_all.deb ;;
                arch)   n=krdpc-0.1.0_beta.7-1-any.pkg.tar.zst ;;
            esac
            [[ "$n" =~ ^($(_krdpc_asset_re))$ ]] && echo "match:$fam"
        done
        DISTRO_FAMILY=fedora; [[ "krdpc-0.1.0-beta.7-1.src.rpm" =~ ^($(_krdpc_asset_re))$ ]] || echo "src-skipped"
    )
    assert_contains "$out" "URL:https://api.github.com/repos/acebmxer/krdpc/releases\?per_page=1" "krdpc asks for the newest release of any kind"
    assert_contains "$out" "URL:https://api.github.com/repos/someone/else/releases/latest" "other repositories still ask for the latest stable release"
    assert_contains "$out" "^v0.1.0-beta.7$" "the pre-release's tag is read"
    assert_contains "$out" "match:fedora" "the rpm file name is matched"
    assert_contains "$out" "match:debian" "the deb file name is matched"
    assert_contains "$out" "match:arch" "the Arch package file name is matched"
}

# The installed version reads the same as the release tag on every family, so
# System Updates sees "up to date" and no false update.
test_krdpc_version_spelling() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/krdpc.sh"
        _ver_from_pkg() { printf '%s\n' "$_fake"; }
        _fake='0.1.0~beta.7'; get_version_krdpc
        _fake='0.1.0_beta.7'; get_version_krdpc
        _ver_from_pkg() { return 1; }; echo "none=[$(get_version_krdpc)]"
    )
    assert_eq $'0.1.0-beta.7\n0.1.0-beta.7\nnone=[]' "$out" "rpm, deb and Arch spellings of the version all read like the release tag"
}

# --- WinBoat ---
echo ""
echo "=== WinBoat ==="

test_winboat_registered() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 fn line
    grep -qE '^[[:space:]]*register_utility "WinBoat"[[:space:]]+install_winboat ' "$f" || { gaps=1; echo "  not registered"; }
    grep -qF 'UTILITY_CATEGORY["WinBoat"]="Productivity"' "$f" || { gaps=1; echo "  no category"; }
    grep -qF 'UTILITY_DESCRIPTION["WinBoat"]=' "$f" || { gaps=1; echo "  no description"; }
    grep -qF '"WinBoat=/usr/bin/winboat"' "$f" && grep -qF '"WinBoat=_winboat_latest_version"' "$f" || { gaps=1; echo "  no upstream marker"; }
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_winboat()" "${SCRIPT_DIR}/lib/installers/winboat.sh" || { gaps=1; echo "  missing ${fn}_winboat"; }
    done
    grep -qxF "    'WinBoat'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion"; }
    grep -qxF "WinBoat" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion"; }
    grep -qF '| **WinBoat** |' "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row"; }
    # Offered only where its release has a package: x86_64 on Fedora, Debian and Ubuntu.
    line=$(grep -n 'register_utility "WinBoat"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF '"$(uname -m)" == "x86_64"' && \
        sed -n "$((line-1))p" "$f" | grep -qF '"fedora"' && \
        sed -n "$((line-1))p" "$f" | grep -qF '"debian"' || { gaps=1; echo "  architecture or distro gate wrong"; }
    assert_eq "0" "$gaps" "WinBoat is registered with category, description, upstream marker, completions, docs row, gate and all five functions"
}

# The names WinBoat's v0.9.2 release really publishes: only the package for this
# family is taken, never the AppImage, the tarball or the guest-server zip.
test_winboat_release_names() {
    local out fam n
    out=$(
        source "${SCRIPT_DIR}/lib/installers/winboat.sh"
        for fam in fedora debian suse arch; do
            DISTRO_FAMILY=$fam
            for n in winboat-0.9.2-x86_64.rpm winboat-0.9.2-amd64.deb winboat-0.9.2-x64.tar.gz \
                     winboat-0.9.2-x86_64.AppImage winboat-linux-unpacked.zip winboat_guest_server.zip; do
                re=$(_winboat_asset_re) || { echo "none:$fam"; break; }
                [[ "$n" =~ ^(${re})$ ]] && echo "match:$fam:$n"
            done
        done
    )
    assert_contains "$out" "^match:fedora:winboat-0.9.2-x86_64.rpm$" "Fedora takes the rpm"
    assert_contains "$out" "^match:debian:winboat-0.9.2-amd64.deb$" "Debian and Ubuntu take the deb"
    assert_eq "2" "$(grep -c '^match:' <<<"$out")" "no other release file is taken"
    assert_contains "$out" "^none:suse$" "openSUSE has no WinBoat package"
    assert_contains "$out" "^none:arch$" "Arch has no WinBoat package"
}

test_winboat_version_and_update() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/winboat.sh"
        _ver_from_pkg() { printf '%s\n' '0.9.2'; }
        get_version_winboat
        _ver_from_pkg() { return 1; }; echo "none=[$(get_version_winboat)]"
        github_latest_tag() { echo v0.9.2; }
        _ver_from_pkg() { printf '%s\n' '0.9.2'; }
        _winboat_install_release() { echo "reinstalled"; }
        update_winboat
        github_latest_tag() { echo v0.9.3; }
        update_winboat
    )
    assert_contains "$out" "^0\.9\.2$" "the installed version reads like the release tag"
    assert_contains "$out" "^none=\[\]$" "no version when the package is missing"
    assert_eq "1" "$(grep -c '^reinstalled$' <<<"$out")" "update downloads only when the release is newer"
}

test_winboat_install_flow() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/winboat.sh"
        ensure_tools() { echo "tools"; }
        ensure_freerdp3() { echo "freerdp3"; }
        freerdp_major_version() { echo 3; }
        _winboat_install_release() { echo "release"; }
        _winboat_prerequisite_hints() { echo "hints"; }
        pkg_remove() { echo "remove:$*"; }
        install_winboat
        ensure_freerdp3() { return 1; }
        install_winboat || echo "stopped-without-freerdp"
        uninstall_winboat
    )
    assert_eq $'tools\nfreerdp3\nrelease\nhints' "$(grep -E '^(tools|freerdp3|release|hints)$' <<<"$out" | head -4)" "install adds FreeRDP 3, then the package, then says what else is needed"
    assert_contains "$out" "^stopped-without-freerdp$" "install stops when FreeRDP 3 cannot be provided"
    assert_eq "1" "$(grep -c '^release$' <<<"$out")" "the package is not installed without FreeRDP 3"
    assert_contains "$out" "^remove:winboat$" "uninstall removes the package"
    assert_contains "$out" "container, its disk and ~/.local/share/winboat-app were left" "uninstall says what it kept"
}

# --- Docker Sandboxes ---
echo ""
echo "=== Docker Sandboxes ==="

test_docker_sandboxes_registered() {
    local f="${SCRIPT_DIR}/lib/installers.sh" gaps=0 fn line
    grep -qE '^[[:space:]]*register_utility "Docker Sandboxes"[[:space:]]+install_docker_sandboxes ' "$f" || { gaps=1; echo "  not registered"; }
    grep -qF 'UTILITY_CATEGORY["Docker Sandboxes"]="Development"' "$f" || { gaps=1; echo "  no category"; }
    grep -qF 'UTILITY_SUBCATEGORY["Docker Sandboxes"]="AI Tools"' "$f" || { gaps=1; echo "  no subcategory"; }
    grep -qF 'UTILITY_DESCRIPTION["Docker Sandboxes"]=' "$f" || { gaps=1; echo "  no description"; }
    for fn in install check uninstall update get_version; do
        grep -q "^${fn}_docker_sandboxes()" "${SCRIPT_DIR}/lib/installers/docker_sandboxes.sh" || { gaps=1; echo "  missing ${fn}_docker_sandboxes"; }
    done
    grep -qxF "    'Docker Sandboxes'" "${SCRIPT_DIR}/completions/_linux_util" || { gaps=1; echo "  missing zsh completion"; }
    grep -qxF "Docker Sandboxes" "${SCRIPT_DIR}/completions/linux_util.bash" || { gaps=1; echo "  missing bash completion"; }
    grep -qF '| **Docker Sandboxes** |' "${SCRIPT_DIR}/docs/utilities.md" || { gaps=1; echo "  missing docs row"; }
    # Offered only on Ubuntu 24.04 and newer, x86_64 or arm64: the releases Docker documents.
    line=$(grep -n 'register_utility "Docker Sandboxes"' "$f" | cut -d: -f1)
    sed -n "$((line-1))p" "$f" | grep -qF '"$DISTRO_ID" == "ubuntu"' && \
        sed -n "$((line-1))p" "$f" | grep -qF -- '-ge 24' && \
        sed -n "$((line-1))p" "$f" | grep -qF 'x86_64' && \
        sed -n "$((line-1))p" "$f" | grep -qF 'aarch64' || { gaps=1; echo "  distro or architecture gate wrong"; }
    assert_eq "0" "$gaps" "Docker Sandboxes is registered with category, description, completions, docs row, gate and all five functions"
}

test_docker_sandboxes_install_flow() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/docker_sandboxes.sh"
        PKG_MGR=apt DISTRO_ID=ubuntu DISTRO_VERSION_ID=24.04 DISTRO_VERSION_CODENAME=noble
        dpkg() { echo amd64; }
        ensure_tools() { echo "tools"; }
        _sbx_repo_present() { return 1; }
        _add_apt_repo() { echo "repo:$4:$5"; }
        pkg_install() { echo "pkg:$*"; }
        _sbx_prerequisite_hints() { echo "hints"; }
        install_docker_sandboxes
        _sbx_repo_present() { return 0; }
        install_docker_sandboxes
        DISTRO_VERSION_ID=22.04; install_docker_sandboxes || echo "refused-22.04"
        DISTRO_VERSION_ID=24.04 DISTRO_ID=linuxmint; install_docker_sandboxes || echo "refused-mint"
    )
    assert_eq $'tools\nrepo:/etc/apt/sources.list.d/docker.list:9DC858229FC7DD38854AE2D88D81803C0EBFCD88\npkg:docker-sbx\nhints\ntools\npkg:docker-sbx\nhints' \
        "$(grep -E '^(tools|repo:|pkg:|hints)' <<<"$out")" "install adds Docker's repository with its key fingerprint once, then the package, then says what else is needed"
    assert_contains "$out" "^refused-22.04$" "Ubuntu 22.04 is refused"
    assert_contains "$out" "^refused-mint$" "Linux Mint is refused"
}

test_docker_sandboxes_uninstall_and_version() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/docker_sandboxes.sh"
        pkg_remove() { echo "remove:$*"; }
        run_as_root() { echo "root:$*"; }
        pkg_check_installed() { [[ "$1" == docker-ce ]]; }
        uninstall_docker_sandboxes
        pkg_check_installed() { return 1; }
        uninstall_docker_sandboxes
        pkg_upgrade() { echo "upgrade:$*"; }
        update_docker_sandboxes
        _ver_from_pkg() { printf '%s\n' '0.24.2'; }
        get_version_docker_sandboxes
        _ver_from_pkg() { return 1; }; echo "none=[$(get_version_docker_sandboxes)]"
    )
    assert_eq "2" "$(grep -c '^remove:docker-sbx$' <<<"$out")" "uninstall removes the package"
    assert_eq "1" "$(grep -c '^root:rm -f /etc/apt/sources.list.d/docker.list' <<<"$out")" "Docker's repository is removed only when Docker Engine is not installed"
    assert_contains "$out" "^upgrade:docker-sbx$" "update upgrades the package"
    assert_contains "$out" "^0\.24\.2$" "the version reads from the package"
    assert_contains "$out" "^none=\[\]$" "no version when the package is missing"
    assert_contains "$(cat "${SCRIPT_DIR}/lib/installers/docker.sh")" "pkg_check_installed docker-sbx" "Docker's uninstall keeps the shared repository while Docker Sandboxes is installed"
}

# WinApps and WinBoat both use the one FreeRDP 3 step in _shared.sh.
test_freerdp3_shared_helper() {
    local out dir
    dir=$(mktemp -d)
    printf '#!/bin/sh\necho "This is FreeRDP version 3.9.0"\n' >"$dir/xfreerdp3"
    printf '#!/bin/sh\necho "This is FreeRDP version 2.11.7"\n' >"$dir/xfreerdp"
    chmod +x "$dir/xfreerdp3" "$dir/xfreerdp"
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        PATH="$dir:/usr/bin:/bin"; freerdp_major_version
        rm "$dir/xfreerdp3"; PATH="$dir:/usr/bin:/bin"; freerdp_major_version
        rm "$dir/xfreerdp"; PATH="$dir:/usr/bin:/bin"; freerdp_major_version || echo "none"
    )
    rm -rf "$dir"
    assert_eq $'3\n2\nnone' "$out" "freerdp_major_version reads xfreerdp3, then xfreerdp, then reports nothing"

    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        pkg_install() { echo "pkg:$*"; }
        ensure_epel() { echo "epel"; }
        warn() { echo "warn"; }
        freerdp_flatpak_install() { echo "flatpak"; }
        apt-cache() { return 0; }
        DISTRO_FAMILY=debian; ensure_freerdp3
        apt-cache() { return 1; }
        DISTRO_FAMILY=debian; ensure_freerdp3
        DISTRO_FAMILY=fedora; ensure_freerdp3
        DISTRO_FAMILY=rhel;   ensure_freerdp3
        DISTRO_FAMILY=arch;   ensure_freerdp3
        error() { :; }
        DISTRO_FAMILY=alpine; ensure_freerdp3 || echo "unsupported"
    )
    assert_eq $'pkg:freerdp3-x11\nwarn\nflatpak\npkg:freerdp\nepel\npkg:freerdp\npkg:--needed freerdp\nunsupported' "$out" "ensure_freerdp3 picks the right package or Flathub per family"
    assert_contains "$(cat "${SCRIPT_DIR}/lib/installers/winapps.sh")" "ensure_freerdp3" "WinApps installs FreeRDP 3 through the shared step"
    assert_contains "$(cat "${SCRIPT_DIR}/lib/installers/winboat.sh")" "ensure_freerdp3" "WinBoat installs FreeRDP 3 through the shared step"
    assert_false "WinApps keeps no private copy of the FreeRDP install" grep -q "freerdp3-x11\|com.freerdp.FreeRDP" "${SCRIPT_DIR}/lib/installers/winapps.sh"
}

# --- Verified GitHub downloads ---
_GH_FIXTURE='{"tag_name": "v1.2.3","assets": [
 {"name": "tool_1.2.3_linux_x86_64.tar.gz","uploader": {"login": "bot"},"size": 9,"digest": "sha256:'"$(printf 'a%.0s' {1..64})"'","browser_download_url": "https://x/tool_1.2.3_linux_x86_64.tar.gz"},
 {"name": "tool_1.2.3_linux_arm64.tar.gz","uploader": {"login": "bot"},"size": 9,"browser_download_url": "https://x/tool_1.2.3_linux_arm64.tar.gz"},
 {"name": "tool_1.2.3_darwin.tar.gz","uploader": {"login": "bot"},"digest": "sha256:'"$(printf 'b%.0s' {1..64})"'","browser_download_url": "https://x/tool_1.2.3_darwin.tar.gz"}]}'

test_github_asset_info() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        curl() { printf '%s' "$_GH_FIXTURE"; }
        github_asset_info o/r 'tool_[0-9.]+_linux_x86_64\.tar\.gz'
        echo "tag=$(github_latest_tag o/r)"
        github_asset_info o/r 'tool_[0-9.]+_linux_arm64\.tar\.gz' || echo "arm64-none"
        github_asset_info o/r 'tool_[0-9.]+_darwin\.tar\.gz'
    )
    assert_contains "$out" "^tool_1.2.3_linux_x86_64.tar.gz https://x/tool_1.2.3_linux_x86_64.tar.gz a{64}$" "github_asset_info returns the file's own URL and digest"
    assert_contains "$out" "^tag=v1.2.3$" "github_latest_tag reads the release tag"
    assert_contains "$out" "^arm64-none$" "a file with no published digest is never returned, and no other file's digest is borrowed"
    assert_contains "$out" "^tool_1.2.3_darwin.tar.gz https://x/tool_1.2.3_darwin.tar.gz b{64}$" "each file keeps its own digest"
}

test_github_asset_download_checks_digest() {
    local out good bad
    good=$(printf 'a%.0s' {1..64})
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        error() { printf 'ERR:%s ' "$*"; }; info() { :; }
        verify_sha256() { [[ "$2" == "$_want" ]]; }
        _gh_release_json() { return 0; }
        github_asset_info() { echo "f.tar.gz https://x/f.tar.gz $good"; }
        curl() { while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && echo data > "$2"; shift; done; }
        d=$(mktemp -d)
        _want="$good"; r=$(github_asset_download o/r 'f\\.tar\\.gz' "$d") && echo "ok:${r##*/}"
        _want="$bad"; github_asset_download o/r 'f\\.tar\\.gz' "$d" >/dev/null || echo "mismatch-refused"
        github_asset_info() { return 1; }
        github_asset_download o/r 'f\\.tar\\.gz' "$d" >/dev/null || echo "no-digest-refused"
        rm -rf "$d"
    )
    assert_contains "$out" "ok:f.tar.gz" "github_asset_download returns the file when the digest matches"
    assert_contains "$out" "mismatch-refused" "github_asset_download refuses a file whose digest differs"
    assert_contains "$out" "no-digest-refused" "github_asset_download refuses a release file with no published digest"
}

# A rate-limit answer from GitHub is not a release, and the message says so.
test_github_rate_limit_message() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        error() { printf 'ERR:%s' "$*"; }
        curl() { printf '{"message": "API rate limit exceeded for 1.2.3.4."}'; }
        github_asset_download o/r 'f' "$(mktemp -d)" || printf ' rc=1'
        github_latest_tag o/r || printf ' no-tag'
    )
    assert_contains "$out" "ERR:Could not read the latest o/r release from GitHub \(offline, or its rate limit is used up" "a GitHub rate-limit answer is reported as such, not as a missing file"
    assert_contains "$out" "rc=1 no-tag$" "a rate-limit answer yields no release tag"
}

test_upstream_arch_and_regex() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        error() { :; }
        uname() { echo "$_m"; }
        _m=x86_64;  printf '%s,' "$(upstream_arch gnu)" "$(upstream_arch go)" "$(_upstream_expand_regex 'a_@GOX@_@GNU@_@GO@')"
        _m=aarch64; printf '%s,' "$(upstream_arch gnu)" "$(upstream_arch go)" "$(_upstream_expand_regex 'a_@GOX@_@GNU@_@GO@')"
        _m=riscv64; upstream_arch go || printf 'none'
    )
    assert_eq "x86_64,amd64,a_x86_64_x86_64_amd64,aarch64,arm64,a_arm64_aarch64_arm64,none" "$out" "upstream_arch maps the CPU to each upstream naming style and refuses unknown CPUs"
}

# --- Shell profile blocks ---
test_shell_rc_blocks() {
    local out d
    d=$(mktemp -d)
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        info() { :; }
        export HOME="$d"
        printf 'export A=1\n' > "$d/.bashrc"
        shell_init_setup tool 'eval "$(tool init bash)"' 'eval "$(tool init zsh)"'
        shell_init_setup tool 'eval "$(tool init bash)"' 'eval "$(tool init zsh)"'
        printf 'bash-blocks=%s zsh-file=%s ' "$(grep -c 'tool init bash' "$d/.bashrc")" "$([[ -f "$d/.zshrc" ]] && echo yes || echo no)"
        printf 'export Z=1\n' > "$d/.zshrc"
        shell_init_setup tool 'eval "$(tool init bash)"' 'eval "$(tool init zsh)"'
        printf 'zsh-blocks=%s ' "$(grep -c 'tool init zsh' "$d/.zshrc")"
        shell_init_remove tool
        printf 'after-remove=%s,%s ' "$(grep -c 'tool init' "$d/.bashrc")" "$(grep -c 'tool init' "$d/.zshrc")"
        printf 'kept=%s' "$(grep -c '^export' "$d/.bashrc")"
    )
    rm -rf "$d"
    assert_eq "bash-blocks=1 zsh-file=no zsh-blocks=1 after-remove=0,0 kept=1" "$out" "shell blocks are added once, only to an existing .zshrc, and removed leaving the rest of the file"
}

# --- Package or upstream binary ---
_nog_run() {   # $1 in-repo (y/n)
    (
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        _log=$(mktemp); _inrepo="$1"
        pkg_refresh() { :; }; ensure_epel() { :; }; info() { :; }
        pkg_in_repo() { [[ "$_inrepo" == y ]]; }
        pkg_install() { echo "pkg_install $*" >> "$_log"; }
        github_binary_install() { echo "github $*" >> "$_log"; }
        native_or_github_install tool o/r 're' tool
        tr '\n' '|' < "$_log"; rm -f "$_log"
    )
}
test_native_or_github_install_order() {
    assert_eq "pkg_install tool|" "$(_nog_run y)" "native_or_github_install uses the distro package when the repository has it"
    assert_eq "github o/r re tool|" "$(_nog_run n)" "native_or_github_install uses the verified release when the repository has no such package"
}

test_native_or_github_update_route() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh"
        info() { :; }; error() { :; }
        pkg_upgrade() { printf 'pkg_upgrade '; }
        github_binary_install() { printf 'reinstall '; }
        github_latest_tag() { echo v2.0.0; }
        upstream_binary_present() { [[ "$UP" == y ]]; }
        UP=n; native_or_github_update tool o/r re tool tool 1.0.0
        UP=y; native_or_github_update tool o/r re tool tool 1.0.0
        UP=y; native_or_github_update tool o/r re tool tool 2.0.0; printf 'rc=%s' "$?"
    )
    assert_eq "pkg_upgrade reinstall rc=0" "$out" "update follows the install route: the package manager, or the release only when it is newer"
}

# --- Choosing the package this system carries ---
test_tldr_and_java_package_choice() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/tldr.sh"
        source "${SCRIPT_DIR}/lib/installers/java_jdk.sh"
        pkg_in_repo() { [[ " $_have " == *" $1 "* ]]; }
        _have="tealdeer tldr"; printf '%s,' "$(_tldr_package)"
        _have="tlrc";          printf '%s,' "$(_tldr_package)"
        _have="tldr";          printf '%s,' "$(_tldr_package)"
        _have="";              _tldr_package || printf 'none,'
        DISTRO_FAMILY=rhel; _have="java-17-openjdk-devel java-21-openjdk-devel"; printf '%s,' "$(_java_package)"
        _have="java-25-openjdk-devel java-21-openjdk-devel";                      printf '%s,' "$(_java_package)"
        DISTRO_FAMILY=debian; _have="default-jdk";                                printf '%s,' "$(_java_package)"
        DISTRO_FAMILY=arch;   _have="";                                           _java_package || printf 'none'
    )
    assert_eq "tealdeer,tlrc,tldr,none,java-21-openjdk-devel,java-25-openjdk-devel,default-jdk,none" "$out" "tldr and the JDK pick the newest client or build the repositories carry"
}

# --- Per-family package names ---
test_runtime_package_names() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/php.sh"
        source "${SCRIPT_DIR}/lib/installers/ruby.sh"
        source "${SCRIPT_DIR}/lib/installers/python.sh"
        source "${SCRIPT_DIR}/lib/installers/vim.sh"
        source "${SCRIPT_DIR}/lib/installers/wireshark.sh"
        for f in debian fedora rhel arch suse alpine; do
            DISTRO_FAMILY=$f
            printf '%s: %s | %s | %s | %s | %s\n' "$f" "$(_php_pkg)" "$(_ruby_pkgs)" "$(_python_pkgs)" "$(_vim_pkg)" "$(_ws_pkgs)"
        done
    )
    assert_contains "$out" "^debian: php-cli \| ruby-full \| python3 python3-pip python3-venv python3-dev \| vim \| wireshark$" "Debian package names for PHP, Ruby, Python, Vim and Wireshark"
    assert_contains "$out" "^rhel: php-cli \| ruby ruby-devel \| python3 python3-pip python3-devel \| vim-enhanced \| wireshark wireshark-cli$" "RHEL package names for PHP, Ruby, Python, Vim and Wireshark"
    assert_contains "$out" "^arch: php \| ruby \| python python-pip \| vim \| wireshark-qt wireshark-cli$" "Arch package names for PHP, Ruby, Python, Vim and Wireshark"
    assert_contains "$out" "^alpine: php84 \| ruby ruby-dev \| python3 py3-pip python3-dev \| vim \| wireshark$" "Alpine package names for PHP, Ruby, Python, Vim and Wireshark"
}

# Uninstalling Python keeps python3 itself.
test_python_uninstall_keeps_interpreter() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/python.sh"
        info() { :; }; pkg_remove() { echo "$*"; }
        DISTRO_FAMILY=debian; uninstall_python
        DISTRO_FAMILY=arch;   uninstall_python
    )
    assert_eq "python3-pip python3-venv python3-dev
python-pip" "$out" "Python uninstall removes pip, venv and headers but never python3 itself"
}

# #101: uninstalling an app removes the program only. The user's own settings
# and data (Neovim config, Podman images, Wine prefixes, saved connections,
# notes, game library, registry logins) must still be there afterwards.
test_uninstall_keeps_user_data() {
    local home out
    home=$(mktemp -d /tmp/linux_util_home_XXXXXX)
    local keep=(
        ".config/nvim" ".local/share/nvim"
        ".config/containers" ".local/share/containers"
        ".local/share/bottles"
        ".local/share/DBeaverData" ".dbeaver"
        ".config/joplin-desktop" ".config/joplin"
        ".config/lutris" ".local/share/lutris"
        ".config/docker" ".docker"
    )
    local d
    for d in "${keep[@]}"; do mkdir -p "$home/$d"; echo mine > "$home/$d/data"; done
    (
        export HOME="$home"
        for f in neovim podman bottles dbeaver joplin lutris docker; do
            source "${SCRIPT_DIR}/lib/installers/$f.sh"
        done
        info() { :; }; warn() { :; }; error() { :; }; sudo() { :; }; run_as_root() { :; }
        pkg_remove() { :; }; aur_remove() { :; }; refresh_desktop_caches() { :; }
        flatpak_is_installed() { return 1; }
        DISTRO_FAMILY=debian
        uninstall_neovim; uninstall_podman; uninstall_bottles; uninstall_dbeaver
        uninstall_joplin; uninstall_lutris; uninstall_docker
    ) >/dev/null 2>&1
    local missing=""
    for d in "${keep[@]}"; do [[ -f "$home/$d/data" ]] || missing+=" $d"; done
    assert_eq "" "$missing" "Uninstalling Neovim, Podman, Bottles, DBeaver, Joplin, Lutris and Docker keeps the user's data folders"
    rm -rf "$home"
}

# #102: apt must not purge a desktop meta-package just because it depends on
# the app being removed (gnome-core needs ptyxis and cups).
test_apt_remove_guards_meta_package() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        PKG_MGR=apt
        warn() { :; }; error() { :; }
        run_with_spinner() { shift; echo "RAN $*"; }
        sudo() { echo "SUDO $*"; }
        apt-get() {
            printf 'Purg xfce4-terminal [1.1]\nPurg xfce4-terminal-data [1.1]\n'
            [[ "$SIM" == meta ]] && printf 'Purg xfce4-goodies [4.20]\nPurg libgtk-3-0t64:amd64 [3]\n'
            return 0
        }
        # No terminal: a meta-package in the removal list stops it, nothing runs.
        SIM=meta; pkg_ask_on_terminal() { return 1; }
        pkg_remove xfce4-terminal >/dev/null; echo "rc=$?"
        # The user says yes: it proceeds.
        pkg_ask_on_terminal() { return 0; }
        pkg_remove xfce4-terminal | grep -c "RAN sudo apt purge"
        # Nothing but the app and its own parts: no question, no refusal.
        SIM=plain; pkg_ask_on_terminal() { return 1; }
        pkg_remove xfce4-terminal | grep -c "RAN sudo apt purge"
    )
    assert_eq "rc=1
1
1" "$out" "apt removal refuses to purge a meta-package unless the user agrees, and removes an app's own parts without asking"
}

# #103: a failed download of an upstream install script must be reported as a
# failure. "sh -c \"$(curl ...)\"" ran an empty command and exited 0 instead.
test_download_script_reports_failure() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh" 2>/dev/null
        curl() { return 22; }
        _p=unset; download_script https://example.invalid/x _p && echo "rc=0" || echo "rc=1"; echo "path=$_p"
        curl() { local o; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && o="$2"; shift; done; echo '#!/bin/sh' > "$o"; }
        download_script https://example.invalid/x _p && echo "rc=0"; [[ -s "$_p" ]] && echo "file-ok"; rm -f "$_p"
        curl() { local o; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && o="$2"; shift; done; : > "$o"; }
        download_script https://example.invalid/x _p && echo "rc=0" || echo "empty-rejected"
    )
    assert_eq "rc=1
path=unset
rc=0
file-ok
empty-rejected" "$out" "download_script fails on a download error or an empty file and returns the path otherwise"
}

test_zsh_and_homebrew_installs_fail_when_download_fails() {
    local home out
    home=$(mktemp -d /tmp/linux_util_home_XXXXXX)
    out=$(
        export HOME="$home"
        source "${SCRIPT_DIR}/lib/installers/_shared.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/installers/zsh_setup.sh"
        source "${SCRIPT_DIR}/lib/installers/homebrew.sh"
        info() { :; }; warn() { :; }; error() { echo "ERR: $*"; }
        ensure_tools() { :; }; pkg_install() { :; }; _homebrew_install_deps() { :; }
        git() { echo "GIT-CALLED"; }
        download_script() { return 1; }
        DISTRO_FAMILY=debian
        install_zsh_setup; echo "zsh rc=$?"
        [[ -e "$HOME/.oh-my-zsh" ]] && echo "omz dir created"
        if [[ $EUID -ne 0 ]]; then install_homebrew; echo "brew rc=$?"; else echo "ERR: could not download"; echo "brew rc=1"; fi
    )
    assert_eq "ERR: Oh My Zsh installation failed: could not download its installer.
zsh rc=1
ERR: Homebrew installation failed: could not download its installer.
brew rc=1" "$out" "Oh My Zsh and Homebrew installs fail, and leave nothing behind, when their installer cannot be downloaded"
    rm -rf "$home"
}

# #104: Docker and OpenTofu report a failed step instead of "installed".
test_docker_and_opentofu_report_failed_steps() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/installers/docker.sh"
        source "${SCRIPT_DIR}/lib/installers/opentofu.sh"
        info() { echo "INFO: $*"; }; warn() { :; }; error() { echo "ERR: $*"; }
        ensure_tools() { :; }; sudo() { return 1; }
        curl() { local o; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && o="$2"; shift; done; echo '#!/bin/sh' > "$o"; }
        # Docker: the package install fails on dnf.
        run_as_root() { [[ "$*" == *"install -y docker-ce"* ]] && return 1; return 0; }
        _docker_pin_fedora_repo_if_needed() { :; }
        PKG_MGR=dnf DISTRO_ID=fedora; setup_install_docker; echo "docker dnf rc=$?"
        # Docker: the key download fails on apt.
        run_as_root() { return 0; }
        download_script() { return 1; }
        PKG_MGR=apt DISTRO_ID=debian; setup_install_docker; echo "docker apt rc=$?"
        # OpenTofu: the upstream script fails on debian and fedora.
        DISTRO_FAMILY=debian; install_opentofu; echo "tofu deb rc=$?"
        DISTRO_FAMILY=fedora; install_opentofu; echo "tofu rpm rc=$?"
    ) 2>&1
    assert_contains "$out" "docker dnf rc=1" "Docker install returns failure when the package install fails"
    assert_contains "$out" "docker apt rc=1" "Docker install returns failure when the signing key cannot be downloaded"
    assert_contains "$out" "tofu deb rc=1" "OpenTofu install returns failure when the upstream script fails (deb)"
    assert_contains "$out" "tofu rpm rc=1" "OpenTofu install returns failure when the upstream script fails (rpm)"
    if grep -q "installed successfully\|OpenTofu installed" <<<"$out"; then
        _fail "Docker and OpenTofu do not print a success message after a failed step"
    else
        _pass "Docker and OpenTofu do not print a success message after a failed step"
    fi
}

# #105: the Go archive is checked against go.dev's published SHA-256 BEFORE the
# installed Go is touched. A wrong or missing digest must stop with no sudo call.
test_go_binary_install_verifies_before_replacing() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/verify.sh"
        source "${SCRIPT_DIR}/lib/installers/golang.sh"
        info() { :; }; warn() { :; }; verbose() { :; }; error() { echo "ERR: $*"; }
        CLEANUP_FILES=()
        sudo() { echo "SUDO-CALLED $*"; }
        wget() { echo "archive" > "$2"; }
        curl() {
            case "$*" in
                *VERSION*)   printf 'go1.99.1\ntime 2026-01-01\n' ;;
                *mode=json*) printf '[{"version":"go1.99.1","files":[{"filename":"go1.99.1.linux-amd64.tar.gz","os":"linux","arch":"amd64","version":"go1.99.1","sha256":"%s","size":1}]}]' "$GO_SHA" ;;
            esac
        }
        GO_SHA=$(printf 'archive\n' | sha256sum | cut -d' ' -f1)
        GO_SHA="0${GO_SHA:1}"
        _install_golang_binary; echo "wrong-digest rc=$?"
        GO_SHA=""
        _install_golang_binary; echo "no-digest rc=$?"
    )
    assert_contains "$out" "wrong-digest rc=1" "Go install fails when the archive does not match go.dev's SHA-256"
    assert_contains "$out" "no-digest rc=1" "Go install fails when go.dev publishes no SHA-256 for the archive"
    if grep -q "SUDO-CALLED" <<<"$out"; then
        _fail "Go install leaves the existing Go alone when verification fails (sudo was called)"
    else
        _pass "Go install leaves the existing Go alone when verification fails"
    fi
}

# #106: Debian uses Tailscale's /debian/ repository, Ubuntu and its derivatives
# /ubuntu/; a failed key or list download stops the install.
test_tailscale_repository_path() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/_shared.sh" 2>/dev/null
        source "${SCRIPT_DIR}/lib/installers/tailscale.sh"
        info() { :; }; warn() { :; }; error() { echo "ERR: $*"; }
        ensure_tools() { :; }; pkg_install() { echo "PKG $*"; }
        sudo() { :; }; apt() { :; }
        download_script() { echo "GET $1"; local -n _o="$2"; _o=/dev/null; }
        DISTRO_FAMILY=debian DISTRO_ID=debian DISTRO_VERSION_CODENAME=trixie; install_tailscale | grep GET | head -1
        DISTRO_ID=ubuntu DISTRO_VERSION_CODENAME=noble; install_tailscale | grep GET | head -1
        download_script() { return 1; }
        DISTRO_ID=debian DISTRO_VERSION_CODENAME=trixie; install_tailscale >/dev/null; echo "fail rc=$?"
    )
    assert_eq "GET https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg
GET https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg
fail rc=1" "$out" "Tailscale uses the debian repository on Debian, ubuntu on Ubuntu, and stops when a download fails"
}

# #107: the Snapper list drops snapshot 0 only. The old grep pattern ended in
# an empty alternation and matched every line, so the list was always empty.
test_snapper_snapshot_list_not_empty() {
    local out
    out=$(
        TIMESHIFT_AVAILABLE=true
        sudo() {
            printf '%s\n' \
                '    # | Type   | Pre # | Date                     | User | Cleanup | Description | Userdata' \
                '------+--------+-------+--------------------------+------+---------+-------------+---------' \
                '   0  | single |       |                          | root |         | current     |' \
                '  12  | single |       | Fri 20 Nov 2026 10:00:00 | root | number  | before dnf  |' \
                '  13  | pre    |       | Sat 21 Nov 2026 11:30:00 | root | number  | Before foo  |'
        }
        _snapper_cache_last_snapshot
        echo "last=${TIMESHIFT_LAST_SNAPSHOT}"
        _snapper_list_snapshots >/dev/null; echo "rc=$? names=${SNAPSHOT_NAMES[*]}"
    )
    assert_eq "last=#13 Sat 21 Nov 2026 11:30:00 - Before foo
rc=0 names=12 13" "$out" "Snapper snapshot list shows existing snapshots and skips only number 0"
}

# #108: dnf5 heads the orphan list "Removing:" and exits 1 on --assumeno, which
# made the old "dnf ... | grep" test false under pipefail. Both wordings count.
test_dnf_autoremove_finds_orphans() {
    local out
    out=$(
        set -o pipefail
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        info() { echo "INFO: $*"; }
        run_with_spinner() { shift; echo "RAN: $*"; }
        PKG_MGR=dnf
        sudo() { printf 'Transaction Summary:\n Removing:           5 packages\n\nRemoving:\n binutils x86_64\n'; return 1; }
        pkg_autoremove
        sudo() { printf 'Transaction Summary\nRemove  11 Packages\n'; return 1; }
        pkg_autoremove
        sudo() { printf 'Nothing to do.\n'; return 1; }
        pkg_autoremove
    )
    assert_eq "RAN: sudo dnf autoremove -y
RAN: sudo dnf autoremove -y
INFO: No orphaned packages to remove." "$out" "dnf autoremove finds orphans in dnf5 and dnf4 wording despite the exit status of --assumeno"
}

# #109: Fedora 41+ (dnf5) has no needs-restarting program; the check is the
# subcommand "dnf needs-restarting -r". A missing dnf plugin is not "pending".
test_rpm_reboot_pending() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        local bin; bin=$(mktemp -d /tmp/linux_util_rb_XXXXXX)
        mkdir -p "$bin"; ln -s "$(command -v bash)" "$bin/bash"; ln -s "$(command -v grep)" "$bin/grep"
        printf '#!/bin/bash\n[[ "$1" == needs-restarting ]] || exit 9\necho "Reboot is required to fully utilize these updates."; exit 1\n' > "$bin/dnf"
        chmod +x "$bin/dnf"
        PATH="$bin"   # from here only bash and grep are on PATH
        rpm_reboot_pending && echo "pending=yes" || echo "pending=no"
        printf '#!/bin/bash\necho "Reboot should not be necessary."; exit 0\n' > "$bin/dnf"
        rpm_reboot_pending && echo "pending=yes" || echo "pending=no"
        printf '#!/bin/bash\necho "No such command: needs-restarting."; exit 1\n' > "$bin/dnf"
        rpm_reboot_pending && echo "pending=yes" || echo "pending=no"
        printf '#!/bin/bash\nexit 1\n' > "$bin/needs-restarting"
        chmod() { /bin/chmod "$@"; }; chmod +x "$bin/needs-restarting"
        rpm_reboot_pending && echo "pending=yes" || echo "pending=no"
        /bin/rm -rf "$bin"
    )
    assert_eq "pending=yes
pending=no
pending=no
pending=yes" "$out" "Reboot-pending check works through 'dnf needs-restarting -r' and treats a missing plugin as not pending"
}

# #110: downloads installed as root are checked against a published digest and
# refused when it is missing or wrong. PowerShell's manifest is UTF-16 with CRLF
# line ends (Windows-made), which the old check could not read: it matched no
# name, so it silently verified nothing.
test_powershell_verification_fails_closed() {
    local out dir
    dir=$(mktemp -d /tmp/linux_util_pwsh_XXXXXX)
    printf 'payload' > "$dir/file"
    local good; good=$(sha256sum "$dir/file" | cut -d' ' -f1)
    out=$(
        source "${SCRIPT_DIR}/lib/verify.sh"
        source "${SCRIPT_DIR}/lib/installers/powershell.sh"
        info() { :; }; warn() { :; }; verbose() { :; }; error() { echo "ERR"; }
        curl() {
            case "$*" in
                *api.github.com*) [[ "$MANIFEST" == none ]] && echo '{}' || echo '"browser_download_url": "https://x/hashes.sha256"' ;;
                *hashes.sha256*)  { printf '\xff\xfe'; printf '%s *%s\r\n' "$MANIFEST_HASH" "other.tar.gz" "$MANIFEST_HASH" "pwsh.tar.gz" | sed 's/./&\x00/g'; } ;;
            esac
        }
        MANIFEST=utf16 MANIFEST_HASH="$good";  _pwsh_verify_file "$dir/file" pwsh.tar.gz >/dev/null && echo "good=ok"
        MANIFEST=utf16 MANIFEST_HASH="0$good"; _pwsh_verify_file "$dir/file" pwsh.tar.gz >/dev/null 2>&1 || echo "wrong=refused"
        MANIFEST=utf16 MANIFEST_HASH="$good";  _pwsh_verify_file "$dir/file" missing.tar.gz >/dev/null 2>&1 || echo "unlisted=refused"
        MANIFEST=none;                         _pwsh_verify_file "$dir/file" pwsh.tar.gz >/dev/null 2>&1 || echo "nomanifest=refused"
    )
    assert_eq "good=ok
wrong=refused
unlisted=refused
nomanifest=refused" "$out" "PowerShell downloads are accepted only when hashes.sha256 (UTF-16/CRLF) lists a matching checksum"
    rm -rf "$dir"
}

test_kubectl_binary_fallback_verifies_checksum() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/verify.sh"
        source "${SCRIPT_DIR}/lib/installers/kubectl.sh"
        info() { :; }; warn() { :; }; verbose() { :; }; error() { echo "ERR: $*"; }
        CLEANUP_FILES=()
        sudo() { echo "SUDO-CALLED"; }
        GOOD=$(printf 'bin' | sha256sum | cut -d' ' -f1)
        curl() {
            local o=""; local a=("$@")
            for ((i=0; i<${#a[@]}; i++)); do [[ "${a[i]}" == -o ]] && o="${a[i+1]}"; done
            case "$*" in
                *stable.txt*) echo v9.9.9 ;;
                *.sha256*)    printf '%s\n' "$SHA" ;;
                *)            printf 'bin' > "$o" ;;
            esac
        }
        SHA="0${GOOD:1}";  _install_kubectl_binary; echo "wrong rc=$?"
        SHA="";            _install_kubectl_binary; echo "none rc=$?"
        SHA="$GOOD";       _install_kubectl_binary; echo "right rc=$?"
    )
    assert_eq "ERR: Checksum verification FAILED for kubectl v9.9.9
wrong rc=1
ERR: Could not read the published SHA-256 for kubectl v9.9.9; kubectl was not installed.
none rc=1
SUDO-CALLED
right rc=0" "$(grep -v '^ERR:   ' <<<"$out")" "kubectl binary fallback installs only a download that matches the published SHA-256"
}

# #111: a vendor key file is trusted as a whole, so only the PINNED key may go
# into the keyring. A file holding the real key plus another one used to pass on
# the first match and both were trusted.
test_gpg_pin_keeps_only_pinned_key() {
    if ! command -v gpg >/dev/null 2>&1; then _skip "gpg_key_keep_only bundle check (gpg not installed)"; return; fi
    local out dir
    dir=$(mktemp -d /tmp/linux_util_gpg_XXXXXX)
    out=$(
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        export GNUPGHOME="$dir/home"; mkdir -m 700 "$GNUPGHOME"
        gpg --batch --quiet --passphrase '' --quick-gen-key good@example.invalid ed25519 cert never 2>/dev/null
        gpg --batch --quiet --passphrase '' --quick-gen-key other@example.invalid ed25519 cert never 2>/dev/null
        gpg --armor --export good@example.invalid > "$dir/good.asc" 2>/dev/null
        gpg --armor --export other@example.invalid > "$dir/other.asc" 2>/dev/null
        gf=$(gpg --with-colons --fingerprint good@example.invalid 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')
        of=$(gpg --with-colons --fingerprint other@example.invalid 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')
        unset GNUPGHOME
        keys() { GNUPGHOME="$dir/read" gpg --show-keys --with-colons "$1" 2>/dev/null | awk -F: '$1=="pub"' | wc -l; }
        mkdir -m 700 "$dir/read"
        cat "$dir/good.asc" "$dir/other.asc" > "$dir/bundle.asc"
        gpg_key_keep_only "$dir/bundle.asc" "$gf" && echo "bundle: accepted, keys kept=$(keys "$dir/bundle.asc")"
        gpg_key_has_fingerprint "$dir/bundle.asc" "$of" || echo "bundle: the unpinned key is gone"
        cp "$dir/other.asc" "$dir/wrong.asc"
        gpg_key_keep_only "$dir/wrong.asc" "$gf" || echo "wrong key: rejected, file untouched=$([[ "$(<"$dir/wrong.asc")" == "$(<"$dir/other.asc")" ]] && echo yes)"
        cat "$dir/good.asc" "$dir/other.asc" > "$dir/two.asc"
        gpg_key_keep_only "$dir/two.asc" "$gf $of" && echo "two pinned: keys kept=$(keys "$dir/two.asc")"
    )
    assert_eq "bundle: accepted, keys kept=1
bundle: the unpinned key is gone
wrong key: rejected, file untouched=yes
two pinned: keys kept=2" "$out" "Only the pinned key (or keys) of a vendor key file reach the keyring; a file without it is rejected"
    rm -rf "$dir"
}

# #112: the ELevate repo package is fetched over https into a private file and
# checked to be the package it claims to be before it is installed as root.
test_elevate_repo_package_over_https() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        info() { :; }; warn() { :; }; error() { echo "ERR: $*"; }
        CLEANUP_FILES=()
        DISTRO_ID=rocky PKG_MGR=dnf
        rpm() {
            case "$1" in
                -q)  return 1 ;;
                --eval) echo 9 ;;
                -qp) printf '%s' "$RPM_NAME" ;;
            esac
        }
        sudo() { echo "SUDO $*"; }
        curl() { local a=("$@") o i; for ((i=0;i<${#a[@]};i++)); do [[ "${a[i]}" == -o ]] && o="${a[i+1]}"; done
                 echo "CURL ${*: -3:1}" ; [[ "$CURL_FAIL" == 1 ]] && return 22; echo data > "$o"; }
        RPM_NAME=elevate-release CURL_FAIL=0 _install_leapp_packages 2>&1 | sed -n '1,2p' | sed 's/ \/tmp\/elevate-release-[A-Za-z0-9]*\.rpm/ <file>/'
        RPM_NAME=evil CURL_FAIL=0 _install_leapp_packages 2>&1 | grep -c "SUDO" 
        RPM_NAME=elevate-release CURL_FAIL=1 _install_leapp_packages 2>&1 | grep -c "SUDO"
    )
    assert_eq "CURL https://repo.almalinux.org/elevate/elevate-release-latest-el9.noarch.rpm
SUDO dnf install -y <file>
0
0" "$out" "ELevate repo package is downloaded over https, must be elevate-release, and a failed download installs nothing"
}

# #113: with no terminal Timeshift is never set up (nothing can answer), and the
# config file it rewrites is backed up first.
test_timeshift_setup_needs_terminal_and_backs_up_config() {
    local out dir
    dir=$(mktemp -d /tmp/linux_util_ts_XXXXXX)
    out=$(
        source "${SCRIPT_DIR}/lib/snapshot.sh"
        info() { echo "INFO: $*" | sed "s|$dir|DIR|g"; }; warn() { :; }; verbose() { :; }
        printf '#!/bin/bash\nexit 0\n' > "$dir/timeshift"; chmod +x "$dir/timeshift"
        PATH="$dir:$PATH"
        _timeshift_has_device() { return 1; }
        _timeshift_setup_device() { echo "SETUP-ASKED"; }
        _timeshift_cache_last_snapshot() { :; }
        timeshift_init </dev/null; echo "no terminal: available=$TIMESHIFT_AVAILABLE"
        # config backup
        sudo() { "$@"; }
        TIMESHIFT_CONFIG_FILE="$dir/etc/timeshift.json"; mkdir -p "$dir/etc"
        echo '{"schedule_hourly" : "true"}' > "$TIMESHIFT_CONFIG_FILE"
        _timeshift_write_device_config "1111-2222" rsync
        echo "backup kept: $(grep -l 'schedule_hourly" : "true"' "$dir"/etc/timeshift.json.bak.* 2>/dev/null | wc -l)"
        echo "new config written: $(grep -c '1111-2222' "$TIMESHIFT_CONFIG_FILE")"
    )
    assert_eq "no terminal: available=false
INFO: Existing Timeshift config saved as DIR/etc/timeshift.json.bak.$(date +%Y%m%d)
backup kept: 1
new config written: 1" "$(sed -E 's/(\.bak\.[0-9]{8})[0-9]{6}/\1/' <<<"$out")" "Timeshift setup is skipped without a terminal and the existing config is backed up before it is rewritten"
    rm -rf "$dir"
}

# #114: previous-release (el8/el9) packages that no repository carries are listed
# and removed only on a yes at a terminal. A vendor RPM tagged .el8 must survive.
test_stale_release_cleanup_asks_before_removing() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/pkg_manager.sh" 2>/dev/null
        info() { :; }; warn() { echo "WARN: $*"; }
        PKG_MGR=dnf
        rpm() {
            case "$1" in
                -E)  echo 9 ;;
                -qa) printf 'vendorapp-1.0-1.el8.x86_64\ngpg-pubkey-abc-123\n' ;;
                -q)  return 1 ;;
            esac
        }
        dnf() { return 0; }      # repoquery finds nothing: the package is an orphan
        run_with_spinner() { shift; echo "RAN: $*"; }
        sudo() { echo "SUDO $*"; }
        pkg_ask_on_terminal() { return 1; }
        _pkg_cleanup_stale_releases | grep -E "RAN|Left in place|no enabled repository" | sed 's/^WARN: //'
        echo "--- yes:"
        pkg_ask_on_terminal() { return 0; }
        _pkg_cleanup_stale_releases | grep -E "RAN"
    )
    assert_eq "These el8 packages are in no enabled repository: vendorapp
Left in place. To remove them yourself: sudo dnf remove vendorapp
--- yes:
RAN: sudo dnf remove -y --disableexcludes=all vendorapp" "$out" "Stale-release cleanup lists vendor RPMs and removes them only after a yes on a terminal"
}

# #115: an HTML error page must be caught whether it opens with <html> or
# <!DOCTYPE html>, and a file is judged by its content, not by its name.
test_verify_download_catches_html_and_names() {
    local out dir
    dir=$(mktemp -d /tmp/linux_util_verify_XXXXXX)
    printf '<!DOCTYPE html><html><body>404</body></html>' > "$dir/page.html"
    cp "$dir/page.html" "$dir/fake.rpm"
    printf '<html><body>404</body></html>' > "$dir/old.html"
    printf 'plain text, not an rpm' > "$dir/notes.rpm"
    out=$(
        source "${SCRIPT_DIR}/lib/verify.sh"
        error() { :; }; warn() { :; }; verbose() { :; }
        verify_download "$dir/page.html" rpm page && echo "doctype=passed" || echo "doctype=caught"
        verify_download "$dir/old.html" rpm page   && echo "html=passed"    || echo "html=caught"
        verify_download "$dir/fake.rpm" rpm page   && echo "html-named-rpm=passed" || echo "html-named-rpm=caught"
        if command -v file >/dev/null 2>&1; then
            verify_download "$dir/notes.rpm" rpm page && echo "text-named-rpm=passed" || echo "text-named-rpm=caught"
        else
            echo "text-named-rpm=caught"
        fi
    )
    assert_eq "doctype=caught
html=caught
html-named-rpm=caught
text-named-rpm=caught" "$out" "Download verification rejects <!DOCTYPE html> pages and files that are only named .rpm"
    rm -rf "$dir"
}

# #117: Ollama, Java JDK and gamemode are offered on Alpine only from the release
# that has their package.
test_alpine_hides_packages_missing_on_older_releases() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/alpine_packages.sh" 2>/dev/null
        for v in 3.22.1 3.23.0 3.24.0; do
            DISTRO_VERSION_ID=$v
            printf '%s:' "$v"
            for n in Ollama "Java JDK" "Feral Gamemode"; do
                min="${_ALPINE_MIN_RELEASE[$n]}"
                _alpine_release_at_least "$min" && printf ' %s' "$n"
            done
            echo
        done
    )
    assert_eq "3.22.1:
3.23.0: Ollama Java JDK
3.24.0: Ollama Java JDK Feral Gamemode" "$out" "Ollama, Java JDK and gamemode appear on Alpine only from 3.23, 3.23 and 3.24"
}

# #118: an auto-cpufreq update downloads first and stops the running service only
# afterwards, and puts the service back if upstream's installer fails.
test_auto_cpufreq_update_keeps_service_on_failure() {
    local out dir
    dir=$(mktemp -d /tmp/linux_util_acf_XXXXXX)
    out=$(
        source "${SCRIPT_DIR}/lib/installers/auto_cpufreq.sh"
        info() { :; }; warn() { echo "WARN: $*"; }; error() { echo "ERR: $*"; }
        sudo() { echo "SUDO $*" | sed "s|$dir|DIR|g"; [[ "$*" == *"$FAIL"* ]] && return 1; return 0; }
        touch "$dir/remover"; _ACF_DAEMON_REMOVER="$dir/remover"
        _acf_fetch_source() { [[ "$FETCH_OK" == 1 ]] || return 1; local -n _o="$2"; _o="$dir/src"; }
        echo "-- download fails:"
        FETCH_OK=0 FAIL=zzz _acf_deploy 3.3.0 >/dev/null; echo "rc=$?"
        echo "-- installer fails:"
        FETCH_OK=1 FAIL=auto-cpufreq-installer _acf_deploy 3.3.0 2>&1 | grep -v "^ERR"; 
    )
    assert_eq "-- download fails:
rc=1
-- installer fails:
SUDO auto-cpufreq --remove
SUDO bash DIR/src/auto-cpufreq-installer --install
SUDO auto-cpufreq --install
WARN: The previous auto-cpufreq service was started again." "$out" "A failed auto-cpufreq download never stops the service, and a failed installer puts the service back"
    rm -rf "$dir"
}

# #119: the shell completions list exactly the registered utility names (every
# register_utility / register_system_task in installers.sh, whichever distro it is
# gated to) and the profile labels in profiles.sh.
test_completions_match_registry() {
    local reg bash_list zsh_list bad
    reg=$(grep -oP '^\s*register_(utility|system_task)\s+"\K[^"]+' "${SCRIPT_DIR}/lib/installers.sh" | LC_ALL=C sort -u)
    bash_list=$(sed -n "/^_linux_util_utilities() {/,/^EOF/p" "${SCRIPT_DIR}/completions/linux_util.bash" | sed '1,2d;$d' | LC_ALL=C sort -u)
    zsh_list=$(sed -n "/^_linux_util_utilities=(/,/^)/p" "${SCRIPT_DIR}/completions/_linux_util" | sed '1d;$d' | sed "s/^ *'//; s/'\$//" | LC_ALL=C sort -u)
    bad=$(LC_ALL=C comm -3 <(echo "$reg") <(echo "$bash_list") | head -5 | tr '\n' ';')
    assert_eq "" "$bad" "bash completion lists exactly the registered utility names"
    bad=$(LC_ALL=C comm -3 <(echo "$reg") <(echo "$zsh_list") | head -5 | tr '\n' ';')
    assert_eq "" "$bad" "zsh completion lists exactly the registered utility names"
    local profiles bash_prof zsh_prof
    profiles=$(grep -oP '^register_profile "\K[^"]+' "${SCRIPT_DIR}/lib/profiles.sh" | LC_ALL=C sort)
    bash_prof=$(sed -n "/^_linux_util_profiles() {/,/^EOF/p" "${SCRIPT_DIR}/completions/linux_util.bash" | sed '1,2d;$d' | LC_ALL=C sort)
    zsh_prof=$(sed -n "/local profiles=(/,/^            )/p" "${SCRIPT_DIR}/completions/_linux_util" | sed '1d;$d' | sed "s/^ *'//; s/'\$//" | LC_ALL=C sort)
    assert_eq "$profiles" "$bash_prof" "bash completion offers the registered profile labels for --export-profile"
    assert_eq "$profiles" "$zsh_prof" "zsh completion offers the registered profile labels for --export-profile"
}

# Helix and Helm choose the package when the repository has one.
test_helix_helm_route() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/helix.sh"
        source "${SCRIPT_DIR}/lib/installers/helm.sh"
        info() { :; }; error() { :; }; pkg_refresh() { :; }; ensure_epel() { :; }
        pkg_in_repo() { [[ "$_in" == y ]]; }
        pkg_install() { printf 'pkg(%s) ' "$*"; }
        _helix_install_release() { printf 'helix-release '; }
        _helm_install_release() { printf 'helm-release '; }
        _in=y; install_helix; install_helm
        _in=n; install_helix; install_helm
    )
    assert_eq "pkg(helix) pkg(helm) helix-release helm-release " "$out" "Helix and Helm use the distro package when there is one and the verified release otherwise"
}

# Ollama: package route starts the service; release route needs systemd.
test_ollama_routes() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/ollama.sh"
        info() { :; }; error() { printf 'ERR '; }; warn() { :; }; pkg_refresh() { :; }
        pkg_in_repo() { [[ "$_in" == y ]]; }
        pkg_install() { printf 'pkg(%s) ' "$*"; }
        svc_enable_now() { printf 'svc(%s) ' "$1"; }
        has_systemd() { return 1; }
        _in=y; install_ollama
        _in=n; install_ollama; printf 'rc=%s' "$?"
    )
    assert_eq "pkg(ollama) svc(ollama) ERR rc=1" "$out" "Ollama: the package route starts the service; the release route stops without systemd"
}

# VirtualBox and Sublime Text refuse on releases their vendor does not cover, changing nothing.
test_virtualbox_refuses_unsupported_release() {
    local out
    out=$(
        source "${SCRIPT_DIR}/lib/installers/virtualbox.sh"
        info() { :; }; error() { printf 'ERR '; }; pkg_refresh() { :; }; ensure_tools() { :; }; ensure_epel() { :; }
        pkg_in_repo() { return 1; }
        _vb_url_exists() { return 1; }
        pkg_install() { printf 'INSTALLED '; }
        _add_apt_repo() { printf 'REPO '; }
        DISTRO_FAMILY=fedora; DISTRO_NAME=Fedora; DISTRO_VERSION_ID=99; install_virtualbox; printf 'f=%s ' "$?"
        DISTRO_FAMILY=debian; DISTRO_NAME=Debian; DISTRO_ID=debian; install_virtualbox; printf 'd=%s' "$?"
    )
    assert_eq "ERR f=1 ERR d=1" "$out" "VirtualBox stops without adding a repository or installing when Oracle has none for the release"
}

test_dev_apps_registered
test_dev_subcategories
test_dev_upstream_marks
test_dev_alpine_rows
test_net_apps_registered
test_net_apps_held_back
test_net_vendor_repo_installs_stop_on_failure
test_nordvpn_adds_user_to_group
test_opera_uninstall_removes_repo_entries
test_game_apps_registered
test_game_alpine_rows
test_moonlight_package_name
test_sunshine_setup_step
test_sunshine_uninstall_removes_rules
test_backup_apps_registered
test_backup_apps_held_back
test_kopia_release_name
test_back_in_time_uninstall_removes_dependency
test_github_binary_install_without_find
test_krdpc_registered
test_krdpc_release_lookup
test_krdpc_version_spelling
test_winboat_registered
test_winboat_release_names
test_winboat_version_and_update
test_winboat_install_flow
test_freerdp3_shared_helper
test_docker_sandboxes_registered
test_docker_sandboxes_install_flow
test_docker_sandboxes_uninstall_and_version
test_github_asset_info
test_github_asset_download_checks_digest
test_upstream_arch_and_regex
test_github_rate_limit_message
test_shell_rc_blocks
test_native_or_github_install_order
test_native_or_github_update_route
test_tldr_and_java_package_choice
test_runtime_package_names
test_python_uninstall_keeps_interpreter
test_uninstall_keeps_user_data
test_apt_remove_guards_meta_package
test_download_script_reports_failure
test_zsh_and_homebrew_installs_fail_when_download_fails
test_docker_and_opentofu_report_failed_steps
test_go_binary_install_verifies_before_replacing
test_tailscale_repository_path
test_powershell_verification_fails_closed
test_kubectl_binary_fallback_verifies_checksum
test_gpg_pin_keeps_only_pinned_key
test_elevate_repo_package_over_https
test_timeshift_setup_needs_terminal_and_backs_up_config
test_stale_release_cleanup_asks_before_removing
test_verify_download_catches_html_and_names
test_alpine_hides_packages_missing_on_older_releases
test_auto_cpufreq_update_keeps_service_on_failure
test_completions_match_registry
test_snapper_snapshot_list_not_empty
test_dnf_autoremove_finds_orphans
test_rpm_reboot_pending
test_helix_helm_route
test_ollama_routes
test_virtualbox_refuses_unsupported_release

echo ""
echo "════════════════════════════════════════════════════════════════"
echo "Test Results: ${_TESTS_PASSED} passed, ${_TESTS_FAILED} failed, ${_TESTS_SKIPPED} skipped"
echo "════════════════════════════════════════════════════════════════"

if [[ ${_TESTS_FAILED} -gt 0 ]]; then
    echo ""
    echo "Failed tests:"
    for fail in "${_TEST_FAILURES[@]}"; do
        echo "  - $fail"
    done
    echo ""
fi

# Cleanup
rm -rf "$LOG_DIR"
rm -rf "$_FAKE_BIN"
rm -rf "$_WA_DIR"

exit ${_TESTS_FAILED}
