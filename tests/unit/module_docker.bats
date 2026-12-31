#!/usr/bin/env bats
# Unit tests: M_S_docker installation module.

load ../test_helper
load ../module_test_helpers

MODULE="$PROJECT_ROOT/modules/M_S_docker/module.sh"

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

@test "M_S_docker has valid metadata and install-only description" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_docker" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "Docker Engine" ]
    [[ $MODULE_INFO_NAME != *M_S_* ]]
    [[ $MODULE_INFO_DESC == *"Installs only"* ]]
    [[ $MODULE_INFO_DESC == *"does not configure Docker, manage the daemon"* ]]
}

@test "M_S_docker refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: all components already installed are reported without reinstalling" {
    setup_fakes_for_pm APT
    mark_installed docker.io docker-compose-v2
    make_fake_docker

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
    mark_installed docker.io docker-compose-v2
    rm -f "$FAKE_BIN/docker"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'installed successfully and verified' "$RESULT_FILE" "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: all missing components install only missing packages and report installed" {
    setup_fakes_for_pm APT
    mark_available docker.io docker-compose-v2
    make_fake_docker

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    local pkg
    for pkg in docker.io docker-compose-v2; do
        grep -qx "apt-cache show $pkg" "$FAKE_LOG"
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
        [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 2 ]
    ! grep -qE '^(systemctl|service|docker (run|info|start|stop|pull|ps|images)) ' "$FAKE_LOG"
}

@test "APT: partial installation installs only missing components" {
    setup_fakes_for_pm APT
    mark_installed docker.io
    mark_available docker-compose-v2
    make_fake_docker

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in docker-compose-v2; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    for pkg in docker.io; do
        ! grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 1 ]
}

@test "APT: package state query failure fails safely without installing" {
    setup_fakes_for_pm APT
    make_fake_docker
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
    make_fake_docker
    export FAKE_AVAIL_RC=2

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Unable to verify package availability"* ]]
    [[ $output == *"attempting installation and verifying the result"* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in docker.io docker-compose-v2; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
}

@test "APT: package installation failure preserves output and reports partial state" {
    setup_fakes_for_pm APT
    mark_available docker.io docker-compose-v2
    make_fake_docker
    export FAKE_INSTALL_RC=100
    export FAKE_INSTALL_STDERR="simulated package manager lock error"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"simulated package manager lock error"* ]]
    [[ $output == *"Package installation failed for docker.io (APT exit code 100)"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Package installation failed\. Package: docker.io;' "$RESULT_FILE"
    ! grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    mark_available docker.io docker-compose-v2
    make_fake_docker
    export FAKE_INSTALL_NO_STATE=1

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    mark_available docker.io docker-compose-v2

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"*"not found"* || $output == *"verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'status=installed' "$RESULT_FILE"
}

@test "APT: missing required package query command fails clearly" {
    setup_fakes_for_pm APT
    make_fake_docker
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
    mark_available docker.io docker-compose-v2
    make_fake_docker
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
    make_fake_docker

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to detect a supported package manager"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Unsupported or undetected package manager.' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "unsupported package manager value is rejected" {
    write_stub_core apk
    make_fake_docker

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "all supported package managers query M_S_docker package mapping and accept installed state" {
    local pm
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            APT) mark_installed docker.io docker-compose-v2 ;;
            DNF|YUM) mark_installed docker-ce docker-compose-plugin ;;
            Pacman) mark_installed docker docker-compose ;;
            Zypper) mark_installed docker docker-compose-plugin ;;
        esac
        make_fake_docker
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
            APT) pkgs=(docker.io docker-compose-v2) ;;
            DNF|YUM) pkgs=(docker-ce docker-compose-plugin) ;;
            Pacman) pkgs=(docker docker-compose) ;;
            Zypper) pkgs=(docker docker-compose-plugin) ;;
        esac
        for pkg in "${pkgs[@]}"; do
            mark_available "$pkg"
        done
        make_fake_docker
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
    ! grep -qE '^(systemctl|service|docker (run|info|start|stop|pull|ps|images)) ' "$FAKE_LOG"
    done
}

@test "APT: result file write failure returns non-zero and reports the error" {
    setup_fakes_for_pm APT
    mark_installed docker.io docker-compose-v2
    make_fake_docker

    run_module_with_result "$MODULE" "$TEST_ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to write module result file."* ]]
}

@test "module source contains no prohibited service or system changes" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|\|\| true' "$MODULE"
    ! grep -q '| true' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}

@test "APT: unavailable Compose metadata still attempts install and reports partial state precisely" {
    setup_fakes_for_pm APT
    mark_available docker.io
    make_fake_docker
    export FAKE_INSTALL_FAIL_PACKAGE=docker-compose-v2
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Docker Compose plugin"* ]]
    [[ $output == *"docker-compose-v2"* ]]
    [[ $output == *"metadata reports Docker Compose plugin unavailable"* ]]
    [[ $output == *"simulated installation failure for docker-compose-v2"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Required package unavailable or package installation failed\. Package: docker-compose-v2; installed components: Docker Engine; failed components: Docker Compose plugin; not installed components: none\.$' "$RESULT_FILE"
    grep -qx 'apt-get install -y docker.io' "$FAKE_LOG"
    grep -qx 'apt-get install -y docker-compose-v2' "$FAKE_LOG"
    [[ $output != *"were installed successfully and verified"* ]]
}

@test "APT: engine and Compose plugin install independently with engine already present" {
    setup_fakes_for_pm APT
    mark_installed docker.io
    mark_available docker-compose-v2
    make_fake_docker

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y docker-compose-v2' "$FAKE_LOG"
    ! grep -q 'apt-get install -y docker.io' "$FAKE_LOG"
    grep -qx 'docker --version' "$FAKE_LOG"
    grep -qx 'docker compose version' "$FAKE_LOG"
    ! grep -q '^docker info' "$FAKE_LOG"
    ! grep -qE '^docker (run|start|stop|ps|images|pull|volume|network)' "$FAKE_LOG"
}

@test "APT: engine and Compose plugin install independently with plugin already present" {
    setup_fakes_for_pm APT
    mark_installed docker-compose-v2
    mark_available docker.io
    make_fake_docker

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y docker.io' "$FAKE_LOG"
    ! grep -q 'apt-get install -y docker-compose-v2' "$FAKE_LOG"
    grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: legacy docker-compose package is not accepted as the Compose plugin" {
    setup_fakes_for_pm APT
    mark_installed docker.io docker-compose
    make_fake_docker
    export FAKE_INSTALL_FAIL_PACKAGE=docker-compose-v2
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Docker Compose plugin"* ]]
    [[ $output == *"docker-compose-v2"* ]]
    ! grep -qx 'apt-get install -y docker-compose' "$FAKE_LOG"
    grep -qx 'apt-get install -y docker-compose-v2' "$FAKE_LOG"
    grep -qx 'status=failed' "$RESULT_FILE"
}

@test "APT: docker compose version failure fails verification without false success" {
    setup_fakes_for_pm APT
    mark_installed docker.io docker-compose-v2
    make_fake_docker compose_fail

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Docker Compose plugin verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "all supported package managers partially install Docker Compose only when engine is present" {
    local pm pkg missing
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            APT) pkg=docker.io; missing=docker-compose-v2 ;;
            DNF|YUM) pkg=docker-ce; missing=docker-compose-plugin ;;
            Pacman) pkg=docker; missing=docker-compose ;;
            Zypper) pkg=docker; missing=docker-compose-plugin ;;
        esac
        mark_installed "$pkg"
        mark_available "$missing"
        make_fake_docker
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=installed' "$RESULT_FILE"
        grep -qx "$(install_command_for_pm "$pm" "$missing")" "$FAKE_LOG"
        ! grep -qxF "$(install_command_for_pm "$pm" "$pkg")" "$FAKE_LOG"
    done
}

