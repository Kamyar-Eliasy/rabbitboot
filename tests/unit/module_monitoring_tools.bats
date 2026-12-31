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
    rm -f "$FAKE_STATE_DIR/policy-seen" "$RESULT_FILE"
    : > "$FAKE_LOG"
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
    create_executables htop iotop ncdu lsof
    rm -f "$FAKE_BIN"/iotop

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'installed successfully and verified' "$RESULT_FILE" "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: all missing components install only missing packages and cleanup suppression" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    local pkg
    for pkg in htop iotop ncdu lsof; do
        grep -qx "apt-cache show $pkg" "$FAKE_LOG"
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
        [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
    done
    grep -q 'exit 101' "$FAKE_STATE_DIR/policy-seen"
    grep -q '^mode=755$' "$FAKE_STATE_DIR/policy-seen"
    [ ! -e "$POLICY_FILE" ]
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
    for pkg in iotop; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    for pkg in htop ncdu lsof; do
        ! grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    [ ! -e "$POLICY_FILE" ]
}

@test "APT: unavailable package reports exact missing component and blocks all installs" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"lsof"* ]]
    [[ $output == *"lsof"* ]]
    [[ $output == *"Required package unavailable"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package unavailable.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: availability check failure fails safely" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof
    export FAKE_AVAIL_RC=2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package availability"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package availability could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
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

@test "APT: installation failure is reported and suppression policy is removed" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Package installation failed for"*"APT exit code 100"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation failed.' "$RESULT_FILE"
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 1 ]
    [ ! -e "$POLICY_FILE" ]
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
    [ ! -e "$POLICY_FILE" ]
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"*"not found"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    [ ! -e "$POLICY_FILE" ]
}

@test "APT: existing policy-rc.d is preserved and blocks all installation" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    printf '#!/bin/sh\nexit 0\n' > "$POLICY_FILE"
    chmod 700 "$POLICY_FILE"
    local before
    before=$(cat "$POLICY_FILE")

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"existing policy-rc.d was not modified"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Service auto-start suppression unavailable.' "$RESULT_FILE"
    [ -f "$POLICY_FILE" ]
    [ "$(cat "$POLICY_FILE")" = "$before" ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: missing query command fails clearly" {
    setup_fakes_for_pm APT
    create_executables htop iotop ncdu lsof
    rm -f "$FAKE_BIN/dpkg-query"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: dpkg-query"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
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
    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
}

@test "all supported package managers query monitoring package mapping and accept installed state" {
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
        ! grep -qE '^(apt-get|dnf|yum|pacman|zypper) (install|--noconfirm|--non-interactive)' "$FAKE_LOG"
    done
}

@test "non-APT: missing components fail safely when suppression is unsupported" {
    setup_fakes_for_pm DNF
    mark_available htop iotop ncdu lsof
    create_executables htop iotop ncdu lsof
    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Service auto-start suppression is not supported safely for DNF"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Service auto-start suppression unavailable.' "$RESULT_FILE"
    ! grep -q '^dnf install ' "$FAKE_LOG"
}

@test "module source contains no prohibited service or system changes" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|\|\| true' "$MODULE"
    ! grep -q '| true' "$MODULE"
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

@test "APT: monitoring component unavailable names exact component and candidates" {
    setup_fakes_for_pm APT
    mark_available htop iotop ncdu
    create_executables htop iotop ncdu lsof

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required package unavailable for lsof"* ]]
    [[ $output == *"lsof"* ]]
    grep -qx 'reason=Required package unavailable.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

