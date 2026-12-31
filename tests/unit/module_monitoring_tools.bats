#!/usr/bin/env bats
# Unit tests: M_S_monitoring_tools installation module.

load ../test_helper
load ../module_test_helpers

MODULE="$PROJECT_ROOT/modules/M_S_monitoring_tools/module.sh"

setup() {
    setup_module_test_env
}

teardown() {
    teardown_module_test_env
}

create_executables() {
    local name
    for name in "$@"; do
        make_fake_executable "$name"
    done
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

@test "M_S_monitoring_tools has valid metadata and install-only description" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_monitoring_tools" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "Monitoring Tools" ]
    [[ $MODULE_INFO_NAME != *M_S_* ]]
    [[ $MODULE_INFO_DESC == *"Installs only"* ]]
    [[ $MODULE_INFO_DESC == *"does not configure monitoring"* ]]
}

@test "M_S_monitoring_tools refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: all components already installed are reported without reinstalling" {
    setup_fakes_for_pm APT
    mark_installed htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"All required components are already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    grep -qx 'action=No installation required.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
    ! grep -q '^apt-cache ' "$FAKE_LOG"
}

@test "APT: already installed components with missing executable fail verification" {
    setup_fakes_for_pm APT
    mark_installed htop iotop ncdu lsof
    create_executables htop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'installed successfully and verified' "$RESULT_FILE" "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: all missing components install only missing packages and report installed" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    local pkg
    for pkg in htop iotop ncdu lsof; do
        grep -qx "apt-cache show $pkg" "$FAKE_LOG"
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
        [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 4 ]
    ! grep -qE '^(systemctl|service|htop|iotop|ncdu|lsof) ' "$FAKE_LOG"
}

@test "APT: partial installation installs only missing components" {
    setup_fakes_for_pm APT
    mark_installed htop ncdu lsof
    mark_available iotop
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in iotop; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    for pkg in htop ncdu lsof; do
        ! grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 1 ]
}

@test "APT: package state query failure fails safely without installing" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof
    export FAKE_QUERY_RC=2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package state could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: availability query failure warns, attempts installation, and verifies result" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof
    export FAKE_AVAIL_RC=2

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Unable to verify package availability"* ]]
    [[ $output == *"attempting installation and verifying the result"* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in htop iotop ncdu lsof; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
}

@test "APT: package installation failure preserves output and reports partial state" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    export FAKE_INSTALL_RC=100
    export FAKE_INSTALL_STDERR="simulated package manager lock error"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"simulated package manager lock error"* ]]
    [[ $output == *"Package installation failed for htop (APT exit code 100)"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Package installation failed\. Package: htop;' "$RESULT_FILE"
    ! grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    export FAKE_INSTALL_NO_STATE=1

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"*"not found"* || $output == *"verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'status=installed' "$RESULT_FILE"
}

@test "APT: missing required package query command fails clearly" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof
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
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    rm -f "$FAKE_BIN/apt-get"

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: apt-get"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package manager command is unavailable.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "undetected package manager stops safely" {
    set_os_release alpine "" "Alpine Linux"
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to detect a supported package manager"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Unsupported or undetected package manager.' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "unsupported package manager value is rejected" {
    write_stub_core apk
    create_executables htop iotop ncdu lsof

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "all supported package managers query M_S_monitoring_tools package mapping and accept installed state" {
    local pm
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        if [[ $pm == DNF || $pm == YUM ]]; then
            mark_installed htop iotop-c ncdu lsof
        else
            mark_installed htop iotop ncdu lsof
        fi
        create_executables htop iotop ncdu lsof
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=already_installed' "$RESULT_FILE"
        ! grep -qE '^((apt-get|dnf|yum) install |pacman --noconfirm -S |zypper --non-interactive install )' "$FAKE_LOG"
    done
}

@test "all supported package managers perform real installation for missing packages" {
    local pm pkg install_line
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            DNF|YUM) pkgs=(htop iotop-c ncdu lsof) ;;
            *) pkgs=(htop iotop ncdu lsof) ;;
        esac
        for pkg in "${pkgs[@]}"; do
            mark_available "$pkg"
        done
        create_executables htop iotop ncdu lsof
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=installed' "$RESULT_FILE"
        grep -qx 'action=Package installation completed.' "$RESULT_FILE"
        ! grep -q '^reason=' "$RESULT_FILE"
        for pkg in "${pkgs[@]}"; do
            install_line=$(install_command_for_pm "$pm" "$pkg")
            grep -qx "$install_line" "$FAKE_LOG"
            [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
        done
        [ "$(grep -cE '^((apt-get|dnf|yum) install |pacman --noconfirm -S |zypper --non-interactive install )' "$FAKE_LOG")" -eq ${#pkgs[@]} ]
    ! grep -qE '^(systemctl|service|htop|iotop|ncdu|lsof) ' "$FAKE_LOG"
    done
}

@test "APT: result file write failure returns non-zero and reports the error" {
    setup_fakes_for_pm APT
    mark_installed htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof

    run_module_with_result "$MODULE" "$TEST_ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to write module result file."* ]]
}

@test "module source contains no prohibited service or system changes" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|\|\| true' "$MODULE"
    ! grep -q '| true' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}

@test "APT: unavailable metadata still attempts install and reports exact lsof failure" {
    setup_fakes_for_pm APT
    mark_installed htop iotop ncdu
    create_executables htop iotop ncdu lsof
    export FAKE_INSTALL_FAIL_PACKAGE=lsof
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"* || $output == *"metadata reports lsof unavailable"* ]]
    [[ $output == *"lsof"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Required package unavailable or package installation failed\. Package: lsof; installed components: htop, iotop, ncdu; failed components: lsof; not installed components: none\.$' "$RESULT_FILE"
    grep -qx 'apt-get install -y lsof' "$FAKE_LOG"
    ! grep -q 'status=installed' "$RESULT_FILE"
}

@test "APT: iotop-c is used when legacy iotop package is unavailable" {
    setup_fakes_for_pm APT
    mark_installed htop ncdu lsof
    mark_available iotop-c
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y iotop-c' "$FAKE_LOG"
    ! grep -q 'apt-get install -y iotop$' "$FAKE_LOG"
    grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: monitoring component unavailable names exact component and candidates on failure" {
    setup_fakes_for_pm APT
    mark_installed htop iotop ncdu
    create_executables htop iotop ncdu lsof
    export FAKE_INSTALL_FAIL_PACKAGE=lsof
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"metadata reports lsof unavailable (APT: lsof)"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q 'Package: lsof' "$RESULT_FILE"
    grep -qx 'apt-get install -y lsof' "$FAKE_LOG"
}

@test "APT: partial install reports the missing component and avoids reinstalling others" {
    setup_fakes_for_pm APT
    mark_installed htop ncdu lsof
    mark_available iotop
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y iotop' "$FAKE_LOG"
    for pkg in htop ncdu lsof; do
        ! grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
}

