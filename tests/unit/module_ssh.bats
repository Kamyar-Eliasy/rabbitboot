#!/usr/bin/env bats
# Unit tests: M_S_ssh OpenSSH Server installation module.

load ../test_helper
load ../module_test_helpers

MODULE="$PROJECT_ROOT/modules/M_S_ssh/module.sh"

setup() {
    setup_module_test_env
}

teardown() {
    teardown_module_test_env
}

reset_fake_environment() {
    rm -f "$FAKE_BIN"/* "$FAKE_STATE_DIR/installed"/* "$FAKE_STATE_DIR/available"/*
    rm -f "$RESULT_FILE"
    : > "$FAKE_LOG"
}

install_command_for_pm() {
    local pm=$1 pkg=$2
    case $pm in
        APT) printf 'apt-get install -y %s' "$pkg" ;;
        DNF) printf 'dnf install -y %s' "$pkg" ;;
        YUM) printf 'yum install -y %s' "$pkg" ;;
        Pacman) printf 'pacman --noconfirm -S %s' "$pkg" ;;
        Zypper) printf 'zypper --non-interactive install %s' "$pkg" ;;
    esac
}

query_command_for_pm() {
    local pm=$1 pkg=$2
    case $pm in
        APT) printf 'dpkg-query -W -f=${Status} %s' "$pkg" ;;
        DNF|YUM|Zypper) printf 'rpm -q %s' "$pkg" ;;
        Pacman) printf 'pacman -Q %s' "$pkg" ;;
    esac
}

@test "M_S_ssh has valid metadata and install-only description" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_ssh" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "OpenSSH Server" ]
    [[ $MODULE_INFO_NAME != *M_S_* ]]
    [[ $MODULE_INFO_DESC == *"Installs only"* ]]
    [[ $MODULE_INFO_DESC == *"does not configure or manage the SSH service"* ]]
}

@test "M_S_ssh refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: already installed package is reported, executable verified, and nothing reinstalled" {
    setup_fakes_for_pm APT
    mark_installed openssh-server
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"openssh-server is already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    grep -qx 'action=No installation required.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
    ! grep -q '^apt-cache ' "$FAKE_LOG"
}

@test "APT: already installed package with missing executable fails verification" {
    setup_fakes_for_pm APT
    mark_installed openssh-server

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required SSH server executable not found: sshd"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed package verification failed.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: installs missing openssh-server, verifies sshd, and reports installed" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: APT (package: openssh-server)."* ]]
    [[ $output == *"openssh-server is not installed. Installing with APT..."* ]]
    [[ $output == *"openssh-server was installed successfully and verified."* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    grep -qx 'apt-cache show openssh-server' "$FAKE_LOG"
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
    ! grep -qE '^(systemctl|service|sshd) ' "$FAKE_LOG"
}

@test "all supported package managers query the M_S_ssh package mapping and accept installed state" {
    local pm pkg exe query_line
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            DNF|YUM) pkg=openssh-server; exe=sshd ;;
            Pacman|Zypper) pkg=openssh; exe=sshd ;;
            *) pkg=openssh-server; exe=sshd ;;
        esac
        mark_installed "$pkg"
        query_line=$(query_command_for_pm "$pm" "$pkg")
        make_fake_executable "$exe"
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=already_installed' "$RESULT_FILE"
        grep -qx "$query_line" "$FAKE_LOG"
        ! grep -qE '^(apt-get install |dnf install |yum install |pacman --noconfirm -S |zypper --non-interactive install )' "$FAKE_LOG"
    done
}

@test "all supported package managers perform real installation for missing M_S_ssh package" {
    local pm pkg exe install_line query_line
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            DNF|YUM) pkg=openssh-server; exe=sshd ;;
            Pacman|Zypper) pkg=openssh; exe=sshd ;;
            *) pkg=openssh-server; exe=sshd ;;
        esac
        mark_available "$pkg"
        make_fake_executable "$exe"
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=installed' "$RESULT_FILE"
        grep -qx 'action=Package installation completed.' "$RESULT_FILE"
        ! grep -q '^reason=' "$RESULT_FILE"
        install_line=$(install_command_for_pm "$pm" "$pkg")
        query_line=$(query_command_for_pm "$pm" "$pkg")
        grep -qx "$query_line" "$FAKE_LOG"
        grep -qx "$install_line" "$FAKE_LOG"
        [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
        [ "$(grep -cE '^(apt-get install |dnf install |yum install |pacman --noconfirm -S |zypper --non-interactive install )' "$FAKE_LOG")" -eq 1 ]
    ! grep -qE '^(systemctl|service|sshd) ' "$FAKE_LOG"
    done
}

@test "APT: unavailable metadata still attempts installation and reports precise failure" {
    setup_fakes_for_pm APT
    make_fake_executable sshd
    export FAKE_INSTALL_RC=100
    export FAKE_INSTALL_STDERR="simulated unavailable package error"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"metadata reports openssh-server unavailable"* ]]
    [[ $output == *"simulated unavailable package error"* ]]
    [[ $output == *"Package installation failed for openssh-server (APT exit code 100)"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package unavailable or package installation failed.' "$RESULT_FILE"
    grep -qx 'apt-cache show openssh-server' "$FAKE_LOG"
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
}

@test "APT: availability query failure warns, still attempts install, and succeeds when resolved" {
    setup_fakes_for_pm APT
    make_fake_executable sshd
    export FAKE_AVAIL_RC=2

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Unable to verify package availability for openssh-server (APT)"* ]]
    [[ $output == *"openssh-server was installed successfully and verified."* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
}

@test "APT: package installation failure is reported with package manager output and exit code" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd
    export FAKE_INSTALL_RC=100
    export FAKE_INSTALL_STDERR="simulated repository lock error"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"simulated repository lock error"* ]]
    [[ $output == *"Package installation failed for openssh-server (APT exit code 100)."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation failed.' "$RESULT_FILE"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd
    export FAKE_INSTALL_NO_STATE=1

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: openssh-server is not installed."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    mark_available openssh-server

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required SSH server executable not found: sshd"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed executable could not be verified.' "$RESULT_FILE"
    ! grep -q 'installed successfully' "$RESULT_FILE" "$FAKE_LOG"
}

@test "running the module twice installs only once" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 1 ]
}

@test "APT: post-install query error fails verification" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/usr/bin/env bash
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

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: unable to verify package state for openssh-server."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
}


@test "undetected package manager stops safely" {
    set_os_release alpine "" "Alpine Linux"
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to detect a supported package manager (detected: 'Unknown')."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Unsupported or undetected package manager.' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "unsupported package manager value is rejected without installing" {
    write_stub_core apk
    mark_installed openssh-server
    make_fake_executable sshd

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "APT: missing required package query command fails clearly" {
    setup_fakes_for_pm APT
    make_fake_executable sshd
    rm -f "$FAKE_BIN/dpkg-query"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: dpkg-query"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: missing package manager installation command fails clearly" {
    setup_fakes_for_pm APT
    write_stub_core APT
    mark_available openssh-server
    make_fake_executable sshd
    rm -f "$FAKE_BIN/apt-get"

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: apt-get"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package manager command is unavailable.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: package state query failure fails safely without installing" {
    setup_fakes_for_pm APT
    make_fake_executable sshd
    export FAKE_QUERY_RC=2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state for openssh-server."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package state could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: result file write failure returns non-zero and reports the error" {
    setup_fakes_for_pm APT
    mark_installed openssh-server
    make_fake_executable sshd

    run_module_with_result "$MODULE" "$TEST_ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to write module result file."* ]]
}

@test "module source does not manage services or prohibited system state" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|/etc/ssh|ufw|firewall-cmd' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}
