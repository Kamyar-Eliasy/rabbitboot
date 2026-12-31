#!/usr/bin/env bats
# Unit tests: M_S_firewall installation module.

load ../test_helper
load ../module_test_helpers

MODULE="$PROJECT_ROOT/modules/M_S_firewall/module.sh"

setup() {
    setup_module_test_env
}

teardown() {
    teardown_module_test_env
}

@test "M_S_firewall has valid metadata and install-only description" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_firewall" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "Firewall" ]
    [[ $MODULE_INFO_NAME != *M_S_* ]]
    [[ $MODULE_INFO_DESC == *"Installs only"* ]]
    [[ $MODULE_INFO_DESC == *"does not enable, activate, or configure firewall rules"* ]]
}

@test "M_S_firewall refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: already installed package is reported and not reinstalled" {
    setup_fakes_for_pm APT
    local pkg
    pkg=$(printf "%s" ufw)
    mark_installed "$pkg"
    local exe
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"$pkg is already installed. No installation performed."* ]]
    grep -qx 'status=already_installed' "$RESULT_FILE"
    grep -qx 'action=No installation required.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
    ! grep -q '^apt-cache ' "$FAKE_LOG"
}

@test "APT: already installed package with missing executable fails verification" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    mark_installed "$pkg"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"*"not found"*"$exe"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed package verification failed.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: installs missing package, verifies executable, and removes temporary suppression policy" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    mark_available "$pkg"
    make_fake_executable "$exe"

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: APT (package: $pkg)."* ]]
    [[ $output == *"$pkg was installed successfully and verified."* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    grep -qx "apt-cache show $pkg" "$FAKE_LOG"
    grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
    grep -q 'exit 101' "$FAKE_STATE_DIR/policy-seen"
    grep -q '^mode=755$' "$FAKE_STATE_DIR/policy-seen"
    [ ! -e "$POLICY_FILE" ]
    ! grep -qE '^(systemctl|service|ufw|firewall-cmd|nginx|fail2ban-client) ' "$FAKE_LOG"
}

@test "APT: installation failure is reported and suppression policy is removed" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    mark_available "$pkg"
    make_fake_executable "$exe"
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Package installation failed for $pkg (APT exit code 100)."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation failed.' "$RESULT_FILE"
    [ ! -e "$POLICY_FILE" ]
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    mark_available "$pkg"
    make_fake_executable "$exe"
    export FAKE_INSTALL_NO_STATE=1

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: $pkg is not installed."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
    [ ! -e "$POLICY_FILE" ]
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    local pkg
    pkg=$(printf "%s" ufw)
    mark_available "$pkg"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed executable could not be verified.' "$RESULT_FILE"
    ! grep -q 'installed successfully' "$RESULT_FILE" "$FAKE_LOG"
}

@test "APT: unavailable package reports exact package and does not install" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required package unavailable"*"$pkg"*"APT"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package unavailable.' "$RESULT_FILE"
    grep -qx "apt-cache show $pkg" "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: availability check failure fails safely" {
    setup_fakes_for_pm APT
    local exe
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"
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
    local exe
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"
    export FAKE_QUERY_RC=2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package state could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: existing policy-rc.d is preserved and blocks installation" {
    setup_fakes_for_pm APT
    local pkg exe
    pkg=$(printf "%s" ufw)
    exe=$(printf "%s" ufw)
    mark_available "$pkg"
    make_fake_executable "$exe"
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
    local exe
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"
    rm -f "$FAKE_BIN/dpkg-query"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: dpkg-query"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "undetected package manager stops safely" {
    set_os_release alpine "" "Alpine Linux"
    local exe
    exe=$(printf "%s" ufw)
    make_fake_executable "$exe"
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

@test "module source contains no service management or prohibited actions" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|ufw[[:space:]]+(enable|allow|deny|disable)|firewall-cmd|/etc/|useradd|usermod|groupadd|sysctl|iptables|nft[[:space:]]' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}

@test "firewall APT installs only UFW and never installs firewalld" {
    setup_fakes_for_pm APT
    mark_available ufw firewalld
    make_fake_executable ufw
    make_fake_executable firewall-cmd

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y ufw' "$FAKE_LOG"
    ! grep -q 'firewalld' "$FAKE_LOG"
    ! grep -qE '^(systemctl|service|ufw|firewall-cmd) ' "$FAKE_LOG"
    [ ! -e "$POLICY_FILE" ]
}

@test "firewall DNF queries firewalld and verifies firewall-cmd when already installed" {
    setup_fakes_for_pm DNF
    mark_installed firewalld
    make_fake_executable firewall-cmd

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Detected package manager: DNF (package: firewalld)."* ]]
    grep -qx 'rpm -q firewalld' "$FAKE_LOG"
    grep -qx 'status=already_installed' "$RESULT_FILE"
    ! grep -q '^dnf install ' "$FAKE_LOG"
    ! grep -q 'ufw' "$FAKE_LOG"
}

@test "firewall YUM, Pacman and Zypper select the expected single package" {
    local pm pkg exe
    for pm in YUM Pacman Zypper; do
        rm -f "$FAKE_BIN"/* "$FAKE_STATE_DIR/installed"/* "$FAKE_STATE_DIR/available"/*
        : > "$FAKE_LOG"
        rm -f "$RESULT_FILE"
        setup_fakes_for_pm "$pm"
        case $pm in
            YUM|Zypper) pkg=firewalld; exe=firewall-cmd ;;
            Pacman) pkg=ufw; exe=ufw ;;
        esac
        mark_installed "$pkg"
        make_fake_executable "$exe"
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=already_installed' "$RESULT_FILE"
        [[ $output == *"package: $pkg"* ]]
        if [[ $pkg == ufw ]]; then
            ! grep -q 'firewalld' "$FAKE_LOG"
        else
            ! grep -q 'ufw' "$FAKE_LOG"
        fi
    done
}

@test "firewall DNF missing firewalld fails safely for suppression and never uses UFW" {
    setup_fakes_for_pm DNF
    mark_available firewalld
    make_fake_executable firewall-cmd
    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Service auto-start suppression is not supported safely for DNF"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    ! grep -q '^dnf install ' "$FAKE_LOG"
    ! grep -q 'ufw' "$FAKE_LOG"
}

@test "firewall DNF fails executable verification when firewall-cmd is absent even if ufw exists" {
    setup_fakes_for_pm DNF
    mark_installed firewalld
    make_fake_executable ufw
    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"firewall-cmd"* ]]
    grep -qx 'reason=Installed package verification failed.' "$RESULT_FILE"
}

