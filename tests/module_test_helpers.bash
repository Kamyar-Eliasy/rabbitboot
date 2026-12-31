#!/usr/bin/env bash
# Shared isolated test helpers for installation module tests.
# All package managers and executables are mocked; the host OS is never modified.

setup_module_test_env() {
    setup_rabbitboot_env
    FAKE_BIN="$TEST_ROOT/fakebin"
    SAFE_BIN="$TEST_ROOT/safebin"
    FAKE_STATE_DIR="$TEST_ROOT/state"
    FAKE_LOG="$TEST_ROOT/commands.log"
    OS_FILE="$TEST_ROOT/os-release"
    RESULT_FILE="$TEST_ROOT/module.result"
    mkdir -p "$FAKE_BIN" "$SAFE_BIN" "$FAKE_STATE_DIR/installed" \
        "$FAKE_STATE_DIR/available"
    : > "$FAKE_LOG"
    _link_safe_utilities

    export FAKE_BIN FAKE_STATE_DIR FAKE_LOG OS_FILE RESULT_FILE
    export TMPDIR="$TEST_ROOT/tmp"
    export RABBITBOOT_OS_RELEASE="$OS_FILE"
    unset FAKE_INSTALL_RC FAKE_INSTALL_NO_STATE FAKE_AVAIL_RC
    unset FAKE_INSTALL_FAIL_PACKAGE FAKE_INSTALL_STDERR
    unset FAKE_QUERY_RC FAKE_QUERY_FAIL_PACKAGE FAKE_QUERY_FAIL_CODE
}

teardown_module_test_env() {
    teardown_rabbitboot_env
}

_link_safe_utilities() {
    local cmd path
    for cmd in bash sh env mktemp chmod ln rm stat cat mkdir rmdir dirname \
        basename id uname awk grep df nproc tr cut head tail wc sort sed \
        sleep touch cp mv readlink realpath find xargs date tee ls; do
        path=$(command -v "$cmd" 2>/dev/null) || continue
        if [[ -n $path && -x $path ]]; then
            ln -sf -- "$path" "$SAFE_BIN/$cmd"
        fi
    done
}

set_os_release() {
    local id=$1 like=${2:-} name=${3:-$1} version=${4:-1}
    {
        printf 'NAME="%s"\n' "$name"
        printf 'ID=%s\n' "$id"
        if [[ -n $like ]]; then
            printf 'ID_LIKE="%s"\n' "$like"
        fi
        printf 'VERSION_ID="%s"\n' "$version"
    } > "$OS_FILE"
}

mark_installed() {
    local pkg
    for pkg in "$@"; do
        : > "$FAKE_STATE_DIR/installed/$pkg"
    done
}

mark_available() {
    local pkg
    for pkg in "$@"; do
        : > "$FAKE_STATE_DIR/available/$pkg"
    done
}

write_fake_rpm() {
    cat > "$FAKE_BIN/rpm" <<'EOF'
#!/usr/bin/env bash
printf 'rpm %s\n' "$*" >> "$FAKE_LOG"
pkg="${!#}"
if [[ -n ${FAKE_QUERY_RC:-} && -z ${FAKE_QUERY_FAIL_PACKAGE:-} ]]; then
    exit "$FAKE_QUERY_RC"
fi
if [[ -n ${FAKE_QUERY_FAIL_PACKAGE:-} && $pkg == "$FAKE_QUERY_FAIL_PACKAGE" ]]; then
    exit "${FAKE_QUERY_FAIL_CODE:-2}"
fi
if [[ -f "$FAKE_STATE_DIR/installed/$pkg" ]]; then
    exit 0
fi
exit 1
EOF
    chmod +x "$FAKE_BIN/rpm"
}

setup_apt_fakes() {
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
pkg="${!#}"
if [[ -n ${FAKE_QUERY_RC:-} && -z ${FAKE_QUERY_FAIL_PACKAGE:-} ]]; then
    exit "$FAKE_QUERY_RC"
fi
if [[ -n ${FAKE_QUERY_FAIL_PACKAGE:-} && $pkg == "$FAKE_QUERY_FAIL_PACKAGE" ]]; then
    exit "${FAKE_QUERY_FAIL_CODE:-2}"
fi
if [[ -f "$FAKE_STATE_DIR/installed/$pkg" ]]; then
    printf 'install ok installed'
    exit 0
fi
exit 1
EOF
    cat > "$FAKE_BIN/apt-cache" <<'EOF'
#!/usr/bin/env bash
printf 'apt-cache %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
pkg="${!#}"
if [[ -f "$FAKE_STATE_DIR/available/$pkg" ]]; then
    exit 0
fi
printf 'E: No packages found\n' >&2
exit 100
EOF
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
pkg="${!#}"
if [[ -n ${FAKE_INSTALL_FAIL_PACKAGE:-} && $pkg == "$FAKE_INSTALL_FAIL_PACKAGE" ]]; then
    printf 'simulated installation failure for %s\n' "$pkg" >&2
    exit "${FAKE_INSTALL_RC:-100}"
fi
if [[ -z ${FAKE_INSTALL_FAIL_PACKAGE:-} && ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    [[ -n ${FAKE_INSTALL_STDERR:-} ]] && printf '%s\n' "$FAKE_INSTALL_STDERR" >&2
    exit "$FAKE_INSTALL_RC"
fi
if [[ ${FAKE_INSTALL_NO_STATE:-0} != 1 ]]; then
    : > "$FAKE_STATE_DIR/installed/$pkg"
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/dpkg-query" "$FAKE_BIN/apt-cache" "$FAKE_BIN/apt-get"
}

setup_dnf_fakes() {
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'dnf %s\n' "$*" >> "$FAKE_LOG"
if [[ ${1:-} == info ]]; then
    if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
        exit "$FAKE_AVAIL_RC"
    fi
    pkg="${!#}"
    [[ -f "$FAKE_STATE_DIR/available/$pkg" ]] && exit 0
    printf 'Error: No matching Packages to list\n' >&2
    exit 1
fi
if [[ ${1:-} == install ]]; then
    pkg="${!#}"
    if [[ -n ${FAKE_INSTALL_FAIL_PACKAGE:-} && $pkg == "$FAKE_INSTALL_FAIL_PACKAGE" ]]; then
        printf 'simulated installation failure for %s\n' "$pkg" >&2
        exit "${FAKE_INSTALL_RC:-100}"
    fi
    if [[ -z ${FAKE_INSTALL_FAIL_PACKAGE:-} && ${FAKE_INSTALL_RC:-0} != 0 ]]; then
        [[ -n ${FAKE_INSTALL_STDERR:-} ]] && printf '%s\n' "$FAKE_INSTALL_STDERR" >&2
        exit "$FAKE_INSTALL_RC"
    fi
    if [[ ${FAKE_INSTALL_NO_STATE:-0} != 1 ]]; then
        : > "$FAKE_STATE_DIR/installed/$pkg"
    fi
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/dnf"
    write_fake_rpm
}

setup_yum_fakes() {
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/usr/bin/env bash
printf 'yum %s\n' "$*" >> "$FAKE_LOG"
if [[ ${1:-} == info ]]; then
    if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
        exit "$FAKE_AVAIL_RC"
    fi
    pkg="${!#}"
    [[ -f "$FAKE_STATE_DIR/available/$pkg" ]] && exit 0
    printf 'Error: No matching Packages to list\n' >&2
    exit 1
fi
if [[ ${1:-} == install ]]; then
    pkg="${!#}"
    if [[ -n ${FAKE_INSTALL_FAIL_PACKAGE:-} && $pkg == "$FAKE_INSTALL_FAIL_PACKAGE" ]]; then
        printf 'simulated installation failure for %s\n' "$pkg" >&2
        exit "${FAKE_INSTALL_RC:-100}"
    fi
    if [[ -z ${FAKE_INSTALL_FAIL_PACKAGE:-} && ${FAKE_INSTALL_RC:-0} != 0 ]]; then
        [[ -n ${FAKE_INSTALL_STDERR:-} ]] && printf '%s\n' "$FAKE_INSTALL_STDERR" >&2
        exit "$FAKE_INSTALL_RC"
    fi
    if [[ ${FAKE_INSTALL_NO_STATE:-0} != 1 ]]; then
        : > "$FAKE_STATE_DIR/installed/$pkg"
    fi
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/yum"
    write_fake_rpm
}

setup_pacman_fakes() {
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
if [[ ${1:-} == -Q ]]; then
    pkg="${!#}"
    if [[ -n ${FAKE_QUERY_RC:-} && -z ${FAKE_QUERY_FAIL_PACKAGE:-} ]]; then
        exit "$FAKE_QUERY_RC"
    fi
    if [[ -n ${FAKE_QUERY_FAIL_PACKAGE:-} && $pkg == "$FAKE_QUERY_FAIL_PACKAGE" ]]; then
        exit "${FAKE_QUERY_FAIL_CODE:-2}"
    fi
    [[ -f "$FAKE_STATE_DIR/installed/$pkg" ]] && exit 0
    exit 1
fi
if [[ ${1:-} == -Si ]]; then
    if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
        exit "$FAKE_AVAIL_RC"
    fi
    pkg="${!#}"
    [[ -f "$FAKE_STATE_DIR/available/$pkg" ]] && exit 0
    printf "error: package '%s' was not found\n" "$pkg" >&2
    exit 1
fi
if [[ ${1:-} == --noconfirm ]]; then
    pkg="${!#}"
    if [[ -n ${FAKE_INSTALL_FAIL_PACKAGE:-} && $pkg == "$FAKE_INSTALL_FAIL_PACKAGE" ]]; then
        printf 'simulated installation failure for %s\n' "$pkg" >&2
        exit "${FAKE_INSTALL_RC:-100}"
    fi
    if [[ -z ${FAKE_INSTALL_FAIL_PACKAGE:-} && ${FAKE_INSTALL_RC:-0} != 0 ]]; then
        [[ -n ${FAKE_INSTALL_STDERR:-} ]] && printf '%s\n' "$FAKE_INSTALL_STDERR" >&2
        exit "$FAKE_INSTALL_RC"
    fi
    if [[ ${FAKE_INSTALL_NO_STATE:-0} != 1 ]]; then
        : > "$FAKE_STATE_DIR/installed/$pkg"
    fi
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/pacman"
}

setup_zypper_fakes() {
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/usr/bin/env bash
printf 'zypper %s\n' "$*" >> "$FAKE_LOG"
if [[ " $* " == *" info "* ]]; then
    if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
        exit "$FAKE_AVAIL_RC"
    fi
    pkg="${!#}"
    [[ -f "$FAKE_STATE_DIR/available/$pkg" ]] && exit 0
    printf "package '%s' not found\n" "$pkg" >&2
    exit 104
fi
if [[ " $* " == *" install "* ]]; then
    pkg="${!#}"
    if [[ -n ${FAKE_INSTALL_FAIL_PACKAGE:-} && $pkg == "$FAKE_INSTALL_FAIL_PACKAGE" ]]; then
        printf 'simulated installation failure for %s\n' "$pkg" >&2
        exit "${FAKE_INSTALL_RC:-100}"
    fi
    if [[ -z ${FAKE_INSTALL_FAIL_PACKAGE:-} && ${FAKE_INSTALL_RC:-0} != 0 ]]; then
        [[ -n ${FAKE_INSTALL_STDERR:-} ]] && printf '%s\n' "$FAKE_INSTALL_STDERR" >&2
        exit "$FAKE_INSTALL_RC"
    fi
    if [[ ${FAKE_INSTALL_NO_STATE:-0} != 1 ]]; then
        : > "$FAKE_STATE_DIR/installed/$pkg"
    fi
fi
exit 0
EOF
    chmod +x "$FAKE_BIN/zypper"
    write_fake_rpm
}

setup_fakes_for_pm() {
    case $1 in
        APT)
            set_os_release ubuntu "debian" "Ubuntu"
            setup_apt_fakes
            ;;
        DNF)
            set_os_release fedora "" "Fedora Linux"
            setup_dnf_fakes
            ;;
        YUM)
            set_os_release rocky "rhel centos fedora" "Rocky Linux"
            setup_yum_fakes
            ;;
        Pacman)
            set_os_release arch "" "Arch Linux"
            setup_pacman_fakes
            ;;
        Zypper)
            set_os_release opensuse-leap "suse opensuse" "openSUSE Leap 15.6"
            setup_zypper_fakes
            ;;
        *)
            return 1
            ;;
    esac
}

write_stub_core() {
    local pm=$1
    mkdir -p "$TEST_ROOT/stubroot/core"
    cp "$PROJECT_ROOT/core/package_manager.sh" "$TEST_ROOT/stubroot/core/package_manager.sh"
    cat > "$TEST_ROOT/stubroot/core/system_info.sh" <<EOF
system_info_collect() {
    SYS_PACKAGE_MANAGER="$pm"
}
EOF
}

run_module_with_root_result() {
    local root=$1 module=$2 result_file=$3
    run unshare -r env \
        PATH="$FAKE_BIN:$SAFE_BIN" \
        RABBITBOOT_ROOT="$root" \
        RABBITBOOT_OS_RELEASE="$OS_FILE" \
        RABBITBOOT_RESULT_FILE="$result_file" \
        TMPDIR="$TMPDIR" \
        /bin/bash "$module"
}

run_module_with_root() {
    run_module_with_root_result "$1" "$2" "$RESULT_FILE"
}

run_module_with_result() {
    run_module_with_root_result "$TEST_ROOT" "$1" "$2"
}

run_module() {
    run_module_with_root "$TEST_ROOT" "$1"
}

make_fake_executable() {
    local name=$1
    cat > "$FAKE_BIN/$name" <<EOF
#!/usr/bin/env bash
printf '$name %s\n' "\$*" >> "\$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/$name"
}

make_fake_failing_executable() {
    local name=$1
    cat > "$FAKE_BIN/$name" <<EOF
#!/usr/bin/env bash
printf '$name %s\n' "\$*" >> "\$FAKE_LOG"
exit 1
EOF
    chmod +x "$FAKE_BIN/$name"
}

make_fake_docker() {
    local mode=${1:-ok}
    cat > "$FAKE_BIN/docker" <<EOF
#!/usr/bin/env bash
printf 'docker %s\n' "\$*" >> "\$FAKE_LOG"
if [[ \${1:-} == --version ]]; then
    printf 'Docker version 27.0.0, build fake\n'
    exit 0
fi
if [[ \${1:-} == compose && \${2:-} == version ]]; then
    if [[ "$mode" == compose_fail ]]; then
        exit 1
    fi
    printf 'Docker Compose version v2.27.0\n'
    exit 0
fi
exit 1
EOF
    chmod +x "$FAKE_BIN/docker"
}

make_fake_python() {
    local bin=${1:-python3} mode=${2:-ok}
    cat > "$FAKE_BIN/$bin" <<EOF
#!/usr/bin/env bash
printf '$bin %s\n' "\$*" >> "\$FAKE_LOG"
if [[ \${1:-} == --version ]]; then
    if [[ "$mode" == version_fail ]]; then
        exit 1
    fi
    printf 'Python 3.12.0\n'
    exit 0
fi
if [[ \${1:-} == -m && \${2:-} == pip && \${3:-} == --version ]]; then
    if [[ "$mode" == pip_fail ]]; then
        exit 1
    fi
    printf 'pip 24.0 from fake\n'
    exit 0
fi
if [[ \${1:-} == -m && \${2:-} == venv ]]; then
    if [[ "$mode" == venv_fail ]]; then
        exit 1
    fi
    if [[ "$mode" == venv_no_create ]]; then
        exit 0
    fi
    mkdir -p "\${3:-}/bin"
    : > "\${3:-}/bin/python"
    chmod +x "\${3:-}/bin/python"
    exit 0
fi
exit 1
EOF
    chmod +x "$FAKE_BIN/$bin"
}
