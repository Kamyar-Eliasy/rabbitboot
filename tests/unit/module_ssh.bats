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

@test "M_S_ssh has valid metadata and describes install-only behavior" {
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

@test "APT: already installed package is reported, sshd verified, and nothing reinstalled" {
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

@test "APT: already installed package with missing sshd fails verification" {
    setup_fakes_for_pm APT
    mark_installed openssh-server

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required SSH server executable not found: sshd"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed package verification failed.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: installs openssh-server, verifies sshd, and removes temporary suppression policy" {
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
    grep -q '^present$' "$FAKE_STATE_DIR/policy-seen"
    grep -q 'exit 101' "$FAKE_STATE_DIR/policy-seen"
    grep -q '^mode=755$' "$FAKE_STATE_DIR/policy-seen"
    [ ! -e "$POLICY_FILE" ]
    ! grep -q '^systemctl \|^service \|^sshd ' "$FAKE_LOG"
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

@test "non-APT package mappings are queried and already-installed paths succeed" {
    local pm
    for pm in DNF YUM Pacman Zypper; do
        rm -f "$FAKE_BIN"/* "$FAKE_STATE_DIR/installed"/* "$FAKE_STATE_DIR/available"/*
        : > "$FAKE_LOG"
        rm -f "$RESULT_FILE"
        setup_fakes_for_pm "$pm"
        case $pm in
            DNF|YUM) mark_installed openssh-server ;;
            Pacman|Zypper) mark_installed openssh ;;
        esac
        make_fake_executable sshd
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        [[ $output == *"already installed. No installation performed."* ]]
        grep -qx 'status=already_installed' "$RESULT_FILE"
        ! grep -q '^apt-get ' "$FAKE_LOG"
    done
}

@test "APT: missing package with existing policy-rc.d is blocked and policy is preserved" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    make_fake_executable sshd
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

@test "non-APT: missing package fails safely because service suppression is unavailable" {
    setup_fakes_for_pm DNF
    mark_available openssh-server
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Service auto-start suppression is not supported safely for DNF"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Service auto-start suppression unavailable.' "$RESULT_FILE"
    grep -q '^rpm -q openssh-server$' "$FAKE_LOG"
    ! grep -q '^dnf install ' "$FAKE_LOG"
}

@test "APT: missing package is reported unavailable without attempting installation" {
    setup_fakes_for_pm APT
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required package unavailable for openssh-server (APT): openssh-server."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Required package unavailable.' "$RESULT_FILE"
    grep -qx 'apt-cache show openssh-server' "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: availability check failure stops safely without installing" {
    setup_fakes_for_pm APT
    export FAKE_AVAIL_RC=2
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package availability for openssh-server."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package availability could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "undetected package manager stops safely" {
    set_os_release alpine "" "Alpine Linux"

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

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "APT: missing required package query command fails clearly" {
    setup_fakes_for_pm APT
    rm -f "$FAKE_BIN/dpkg-query"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required command not found: dpkg-query"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: package state query failure fails safely without installing" {
    setup_fakes_for_pm APT
    export FAKE_QUERY_RC=2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to verify package state for openssh-server."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package state could not be verified.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: package installation failure is reported and suppression policy is removed" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    export FAKE_INSTALL_RC=100
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Package installation failed (APT exit code 100)."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation failed.' "$RESULT_FILE"
    [ ! -e "$POLICY_FILE" ]
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 1 ]
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    mark_available openssh-server
    export FAKE_INSTALL_NO_STATE=1
    make_fake_executable sshd

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed: openssh-server is not installed."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
    [ "$(grep -c '^dpkg-query ' "$FAKE_LOG")" -eq 2 ]
    [ ! -e "$POLICY_FILE" ]
}

@test "APT: missing sshd after install fails verification" {
    setup_fakes_for_pm APT
    mark_available openssh-server

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required SSH server executable not found: sshd"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed executable could not be verified.' "$RESULT_FILE"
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

@test "module source does not manage services or edit SSH configuration" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|/etc/ssh|ufw|firewall-cmd' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}
