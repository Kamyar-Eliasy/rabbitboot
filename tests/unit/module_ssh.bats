#!/usr/bin/env bats
# Unit tests: M_S_ssh OpenSSH Server installation module.
# All package managers are faked; the host OS is never modified.

load ../test_helper

SSH_MODULE="$PROJECT_ROOT/modules/M_S_ssh/module.sh"

setup() {
    setup_rabbitboot_env
    FAKE_BIN="$TEST_ROOT/fakebin"
    FAKE_STATE_DIR="$TEST_ROOT/state"
    FAKE_LOG="$TEST_ROOT/commands.log"
    OS_FILE="$TEST_ROOT/os-release"
    RESULT_FILE="$TEST_ROOT/module.result"
    mkdir -p "$FAKE_BIN" "$FAKE_STATE_DIR"
    : > "$FAKE_LOG"

    export FAKE_BIN FAKE_STATE_DIR FAKE_LOG RESULT_FILE RABBITBOOT_OS_RELEASE="$OS_FILE"
    export FAKE_INSTALL_RC=0
    export FAKE_APT_NO_STATE=0
    unset SSH_ROOT || true
}

teardown() {
    teardown_rabbitboot_env
}

set_os_release() {
    local id=$1 like=${2:-} name=${3:-$1}
    {
        printf 'NAME="%s"\n' "$name"
        printf 'ID=%s\n' "$id"
        if [[ -n $like ]]; then
            printf 'ID_LIKE="%s"\n' "$like"
        fi
        printf 'VERSION_ID="1"\n'
    } > "$OS_FILE"
}

add_fake_apt() {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/bin/bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
if [[ ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    exit "$FAKE_INSTALL_RC"
fi
if [[ ${FAKE_APT_NO_STATE:-0} != 1 ]]; then
    printf 'installed\n' > "$FAKE_STATE_DIR/apt_installed"
fi
exit 0
EOF
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
if [[ -f "$FAKE_STATE_DIR/apt_installed" ]]; then
    printf 'install ok installed'
    exit 0
fi
exit 1
EOF
    chmod +x "$FAKE_BIN/apt-get" "$FAKE_BIN/dpkg-query"
}

write_fake_rpm() {
    local package=$1 state_file=$2
    cat > "$FAKE_BIN/rpm" <<EOF
#!/bin/bash
printf 'rpm %s\n' "\$*" >> "\$FAKE_LOG"
if [[ \${1:-} == -q && \${2:-} == "$package" && -f "\$FAKE_STATE_DIR/$state_file" ]]; then
    exit 0
fi
exit 1
EOF
    chmod +x "$FAKE_BIN/rpm"
}

add_fake_dnf() {
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/bin/bash
printf 'dnf %s\n' "$*" >> "$FAKE_LOG"
if [[ ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    exit "$FAKE_INSTALL_RC"
fi
printf 'installed\n' > "$FAKE_STATE_DIR/dnf_installed"
exit 0
EOF
    chmod +x "$FAKE_BIN/dnf"
    write_fake_rpm "openssh-server" "dnf_installed"
}

add_fake_yum() {
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/bin/bash
printf 'yum %s\n' "$*" >> "$FAKE_LOG"
if [[ ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    exit "$FAKE_INSTALL_RC"
fi
printf 'installed\n' > "$FAKE_STATE_DIR/yum_installed"
exit 0
EOF
    chmod +x "$FAKE_BIN/yum"
    write_fake_rpm "openssh-server" "yum_installed"
}

add_fake_zypper() {
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/bin/bash
printf 'zypper %s\n' "$*" >> "$FAKE_LOG"
if [[ ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    exit "$FAKE_INSTALL_RC"
fi
printf 'installed\n' > "$FAKE_STATE_DIR/zypper_installed"
exit 0
EOF
    chmod +x "$FAKE_BIN/zypper"
    write_fake_rpm "openssh" "zypper_installed"
}

add_fake_pacman() {
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/bin/bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
if [[ ${1:-} == -Q ]]; then
    if [[ -f "$FAKE_STATE_DIR/pacman_installed" ]]; then
        exit 0
    fi
    exit 1
fi
if [[ ${FAKE_INSTALL_RC:-0} != 0 ]]; then
    exit "$FAKE_INSTALL_RC"
fi
printf 'installed\n' > "$FAKE_STATE_DIR/pacman_installed"
exit 0
EOF
    chmod +x "$FAKE_BIN/pacman"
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

# Run the module as simulated root with an isolated PATH containing only fakes.
run_module() {
    local root=${SSH_ROOT:-$TEST_ROOT}
    run unshare -r env \
        PATH="$FAKE_BIN" \
        RABBITBOOT_ROOT="$root" \
        RABBITBOOT_OS_RELEASE="$OS_FILE" \
        RABBITBOOT_RESULT_FILE="$RESULT_FILE" \
        /bin/bash "$SSH_MODULE"
}

@test "M_S_ssh is a valid module displaying OpenSSH Server" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_ssh" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "OpenSSH Server" ]
    [[ $MODULE_INFO_DESC == *"OpenSSH Server"* ]]
    [[ $MODULE_INFO_DESC == *"does not configure or manage the SSH service"* ]]
}

@test "module refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$SSH_MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: already installed package is reported and not reinstalled" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    printf 'installed\n' > "$FAKE_STATE_DIR/apt_installed"

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"openssh-server is already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    grep -qx 'action=No installation required.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "DNF: already installed package is reported and not reinstalled" {
    set_os_release fedora "" "Fedora Linux"
    add_fake_dnf
    printf 'installed\n' > "$FAKE_STATE_DIR/dnf_installed"

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"openssh-server is already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    grep -qx 'action=No installation required.' "$RESULT_FILE"
    grep -q '^rpm -q openssh-server$' "$FAKE_LOG"
    ! grep -q '^dnf ' "$FAKE_LOG"
}

@test "APT: installs openssh-server when missing and verifies afterwards" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    # A present SSH client binary must not be mistaken for the server package.
    cat > "$FAKE_BIN/ssh" <<'EOF'
#!/bin/bash
printf 'ssh %s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/ssh"

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: APT (package: openssh-server)."* ]]
    [[ $output == *"openssh-server is not installed. Installing with APT..."* ]]
    [[ $output == *"openssh-server was installed successfully and verified."* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
    ! grep -q '^ssh ' "$FAKE_LOG"
}

@test "running the module twice installs only once (idempotent)" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"was installed successfully and verified."* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 1 ]
}

@test "DNF: installs openssh-server and verifies afterwards" {
    set_os_release fedora "" "Fedora Linux"
    add_fake_dnf

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: DNF (package: openssh-server)."* ]]
    [[ $output == *"openssh-server was installed successfully and verified."* ]]
    grep -q '^dnf install -y openssh-server$' "$FAKE_LOG"
    [ "$(grep -c '^rpm -q openssh-server$' "$FAKE_LOG")" -eq 2 ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "YUM: installs openssh-server when Core detects YUM" {
    set_os_release rocky "rhel centos fedora" "Rocky Linux"
    add_fake_yum

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: YUM (package: openssh-server)."* ]]
    grep -q '^yum install -y openssh-server$' "$FAKE_LOG"
    [ "$(grep -c '^rpm -q openssh-server$' "$FAKE_LOG")" -eq 2 ]
    ! grep -q '^dnf ' "$FAKE_LOG"
}

@test "Zypper: installs openssh and verifies afterwards" {
    set_os_release opensuse-leap "suse opensuse" "openSUSE Leap"
    add_fake_zypper

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: Zypper (package: openssh)."* ]]
    [[ $output == *"openssh was installed successfully and verified."* ]]
    grep -q '^zypper --non-interactive install openssh$' "$FAKE_LOG"
    [ "$(grep -c '^rpm -q openssh$' "$FAKE_LOG")" -eq 2 ]
}

@test "Pacman: detects Arch Linux and installs openssh" {
    set_os_release arch "" "Arch Linux"
    add_fake_pacman

    run_module
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: Pacman (package: openssh)."* ]]
    [[ $output == *"openssh was installed successfully and verified."* ]]
    grep -q '^pacman --noconfirm -S openssh$' "$FAKE_LOG"
    [ "$(grep -c '^pacman -Q openssh$' "$FAKE_LOG")" -eq 2 ]
}

@test "undetected package manager stops safely with a clear error" {
    set_os_release alpine "" "Alpine Linux"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to detect a supported package manager (detected: 'Unknown')."* ]]
    ! grep -q '^apt-get \|^dnf \|^yum \|^zypper \|^pacman ' "$FAKE_LOG"
}

@test "unsupported package manager value is rejected without installing" {
    write_stub_core "apk"
    SSH_ROOT="$TEST_ROOT/stubroot"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    ! grep -q '^apt-get \|^dnf \|^yum \|^zypper \|^pacman ' "$FAKE_LOG"
}

@test "fails clearly when a required command is missing" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    rm -f "$FAKE_BIN/dpkg-query"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: dpkg-query"* ]]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "package state query failure fails safely without installing" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
printf 'dpkg-query: error: unable to read package database\n' >&2
exit 2
EOF
    chmod +x "$FAKE_BIN/dpkg-query"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state for openssh-server."* ]]
    [[ $output != *"already installed"* ]]
    [[ $output != *"installed successfully"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package state could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "unexpected package status output is treated as unverifiable" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
printf 'unknown future-state'
exit 0
EOF
    chmod +x "$FAKE_BIN/dpkg-query"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state for openssh-server."* ]]
    [[ $output != *"already installed"* ]]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "package installation failure is reported and not ignored" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    export FAKE_INSTALL_RC=100

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Package installation failed (APT exit code 100)."* ]]
    [[ $output != *"installed successfully"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation failed.' "$RESULT_FILE"
    ! grep -q '^action=' "$RESULT_FILE"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
}

@test "installer exit zero without installed package fails verification" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    export FAKE_APT_NO_STATE=1

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: openssh-server is not installed."* ]]
    [[ $output != *"installed successfully"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
}

@test "post-install verification query error fails verification" {
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
count=0
if [[ -f "$FAKE_STATE_DIR/query_count" ]]; then
    read -r count < "$FAKE_STATE_DIR/query_count"
fi
count=$((count + 1))
printf '%s\n' "$count" > "$FAKE_STATE_DIR/query_count"
if (( count == 1 )); then
    exit 1
fi
exit 2
EOF
    chmod +x "$FAKE_BIN/dpkg-query"

    run_module
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: unable to verify package state for openssh-server."* ]]
    [[ $output != *"installed successfully"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
}

@test "existing SSH configuration remains untouched and services are not managed" {
    if ! unshare -r -m true 2>/dev/null; then
        skip "mount namespaces are not available in this environment"
    fi
    set_os_release ubuntu "" "Ubuntu"
    add_fake_apt

    cat > "$FAKE_BIN/systemctl" <<'EOF'
#!/bin/bash
printf 'systemctl %s\n' "$*" >> "$FAKE_LOG"
exit 1
EOF
    cat > "$FAKE_BIN/service" <<'EOF'
#!/bin/bash
printf 'service %s\n' "$*" >> "$FAKE_LOG"
exit 1
EOF
    chmod +x "$FAKE_BIN/systemctl" "$FAKE_BIN/service"

    local mount_bin
    mount_bin=$(command -v mount)
    local wrapper="$TEST_ROOT/config_check.sh"
    cat > "$wrapper" <<EOF
#!/bin/bash
set -u
PATH=/usr/bin:/bin
$mount_bin -t tmpfs tmpfs /etc || exit 99
$mount_bin -t tmpfs tmpfs /root || exit 99
mkdir -p /etc/ssh /root/.ssh || exit 99
printf 'Port 2222\nPermitRootLogin no\nPasswordAuthentication no\n' > /etc/ssh/sshd_config
printf 'ssh-rsa TESTKEY\n' > /root/.ssh/authorized_keys
before_cfg=\$(cat /etc/ssh/sshd_config)
before_auth=\$(cat /root/.ssh/authorized_keys)
PATH="$FAKE_BIN" RABBITBOOT_ROOT="$TEST_ROOT" RABBITBOOT_OS_RELEASE="$OS_FILE" \
    FAKE_LOG="$FAKE_LOG" FAKE_STATE_DIR="$FAKE_STATE_DIR" FAKE_INSTALL_RC=0 \
    FAKE_APT_NO_STATE=0 \
    /bin/bash "$SSH_MODULE"
rc=\$?
after_cfg=\$(cat /etc/ssh/sshd_config)
after_auth=\$(cat /root/.ssh/authorized_keys)
[ "\$before_cfg" = "\$after_cfg" ] || exit 98
[ "\$before_auth" = "\$after_auth" ] || exit 97
exit \$rc
EOF
    chmod +x "$wrapper"

    run unshare -r -m "$wrapper"
    [ "$status" -eq 0 ]
    [[ $output == *"openssh-server was installed successfully and verified."* ]]
    ! grep -q '^systemctl ' "$FAKE_LOG"
    ! grep -q '^service ' "$FAKE_LOG"
}
