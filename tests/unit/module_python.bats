#!/usr/bin/env bats
# Unit tests: M_S_python installation module.

load ../test_helper
load ../module_test_helpers

MODULE="$PROJECT_ROOT/modules/M_S_python/module.sh"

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

@test "M_S_python has valid metadata and install-only description" {
    local rc=0
    module_validate_dir "$PROJECT_ROOT/modules/M_S_python" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$MODULE_INFO_NAME" = "Python 3" ]
    [[ $MODULE_INFO_NAME != *M_S_* ]]
    [[ $MODULE_INFO_DESC == *"Installs only"* ]]
    [[ $MODULE_INFO_DESC == *"does not change default Python"* ]]
    [[ $MODULE_INFO_DESC == *"does not change default Python interpreters"* ]]
}

@test "M_S_python refuses to run without root privileges" {
    if [ "$(id -u)" -eq 0 ]; then
        skip "This test verifies non-root behavior"
    fi
    run /bin/bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Root privileges are required"* ]]
}

@test "APT: all components already installed are reported without reinstalling" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3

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
    mark_installed python3 python3-pip python3-venv
    rm -f "$FAKE_BIN/python3"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'installed successfully and verified' "$RESULT_FILE" "$FAKE_LOG"
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: all missing components install only missing packages and report installed" {
    setup_fakes_for_pm APT
    mark_available python3 python3-pip python3-venv
    make_fake_python python3

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    grep -qx 'action=Package installation completed.' "$RESULT_FILE"
    ! grep -q '^reason=' "$RESULT_FILE"
    local pkg
    for pkg in python3 python3-pip python3-venv; do
        grep -qx "apt-cache show $pkg" "$FAKE_LOG"
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
        [ -f "$FAKE_STATE_DIR/installed/$pkg" ]
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 3 ]
    ! grep -qE '^(systemctl|service|pip|pip3|python3 -m pip install) ' "$FAKE_LOG"
    ! grep -qE 'pip3? install|update-alternatives|ln -s' "$FAKE_LOG"
}

@test "APT: partial installation installs only missing components" {
    setup_fakes_for_pm APT
    mark_installed python3
    mark_available python3-pip python3-venv
    make_fake_python python3

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in python3-pip python3-venv; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    for pkg in python3; do
        ! grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
    [ "$(grep -c '^apt-get install ' "$FAKE_LOG")" -eq 2 ]
}

@test "APT: package state query failure fails safely without installing" {
    setup_fakes_for_pm APT
    make_fake_python python3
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
    make_fake_python python3
    export FAKE_AVAIL_RC=2

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    [[ $output == *"Unable to verify package availability"* ]]
    [[ $output == *"attempting installation and verifying the result"* ]]
    grep -qx 'status=installed' "$RESULT_FILE"
    local pkg
    for pkg in python3 python3-pip python3-venv; do
        grep -qx "apt-get install -y $pkg" "$FAKE_LOG"
    done
}

@test "APT: package installation failure preserves output and reports partial state" {
    setup_fakes_for_pm APT
    mark_available python3 python3-pip python3-venv
    make_fake_python python3
    export FAKE_INSTALL_RC=100
    export FAKE_INSTALL_STDERR="simulated package manager lock error"

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"simulated package manager lock error"* ]]
    [[ $output == *"Package installation failed for python3 (APT exit code 100)"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Package installation failed\. Package: python3;' "$RESULT_FILE"
    ! grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: installer success without installed package fails verification" {
    setup_fakes_for_pm APT
    mark_available python3 python3-pip python3-venv
    make_fake_python python3
    export FAKE_INSTALL_NO_STATE=1

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Installation verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Package installation could not be verified.' "$RESULT_FILE"
}

@test "APT: missing executable after install fails verification" {
    setup_fakes_for_pm APT
    mark_available python3 python3-pip python3-venv

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Required"*"not found"* || $output == *"verification failed"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    ! grep -q 'status=installed' "$RESULT_FILE"
}

@test "APT: missing required package query command fails clearly" {
    setup_fakes_for_pm APT
    make_fake_python python3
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
    mark_available python3 python3-pip python3-venv
    make_fake_python python3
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
    make_fake_python python3

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to detect a supported package manager"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -qx 'reason=Unsupported or undetected package manager.' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "unsupported package manager value is rejected" {
    write_stub_core apk
    make_fake_python python3

    run_module_with_root "$TEST_ROOT/stubroot" "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Unsupported package manager: 'apk'."* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    [ ! -s "$FAKE_LOG" ]
}

@test "all supported package managers query M_S_python package mapping and accept installed state" {
    local pm
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            APT) mark_installed python3 python3-pip python3-venv ;;
            DNF|YUM|Zypper) mark_installed python3 python3-pip ;;
            Pacman) mark_installed python python-pip ;;
        esac
        if [[ $pm == Pacman ]]; then
            make_fake_python python
        else
            make_fake_python python3
        fi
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
            APT) pkgs=(python3 python3-pip python3-venv) ;;
            DNF|YUM|Zypper) pkgs=(python3 python3-pip) ;;
            Pacman) pkgs=(python python-pip) ;;
        esac
        for pkg in "${pkgs[@]}"; do
            mark_available "$pkg"
        done
        if [[ $pm == Pacman ]]; then
            make_fake_python python
        else
            make_fake_python python3
        fi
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
    ! grep -qE '^(systemctl|service|pip|pip3|python3 -m pip install) ' "$FAKE_LOG"
    ! grep -qE 'pip3? install|update-alternatives|ln -s' "$FAKE_LOG"
    done
}

@test "APT: result file write failure returns non-zero and reports the error" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3

    run_module_with_result "$MODULE" "$TEST_ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"Unable to write module result file."* ]]
}

@test "module source contains no prohibited service or system changes" {
    ! grep -qE 'systemctl|(^|[^[:alnum:]_])service[[:space:]]|\|\| true' "$MODULE"
    ! grep -q '| true' "$MODULE"
    ! grep -q '|| true' "$MODULE"
}

@test "APT: unavailable venv support still attempts install and reports partial state precisely" {
    setup_fakes_for_pm APT
    mark_installed python3
    mark_available python3-pip
    make_fake_python python3
    export FAKE_INSTALL_FAIL_PACKAGE=python3-venv
    export FAKE_INSTALL_RC=100

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"venv support"* ]]
    [[ $output == *"python3-venv"* ]]
    [[ $output == *"metadata reports venv support unavailable"* ]]
    grep -qx 'status=failed' "$RESULT_FILE"
    grep -q '^reason=Required package unavailable or package installation failed\. Package: python3-venv; installed components: Python 3, pip; failed components: venv support; not installed components: none\.$' "$RESULT_FILE"
    grep -qx 'apt-get install -y python3-pip' "$FAKE_LOG"
    grep -qx 'apt-get install -y python3-venv' "$FAKE_LOG"
    ! grep -qx 'apt-get install -y python3' "$FAKE_LOG"
}

@test "APT: pip and venv support are checked and installed independently" {
    setup_fakes_for_pm APT
    mark_installed python3
    mark_available python3-pip python3-venv
    make_fake_python python3

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'apt-get install -y python3-pip' "$FAKE_LOG"
    grep -qx 'apt-get install -y python3-venv' "$FAKE_LOG"
    ! grep -q 'apt-get install -y python3$' "$FAKE_LOG"
    grep -qx 'status=installed' "$RESULT_FILE"
}

@test "APT: Python venv verification uses a temporary directory and cleans it up" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3

    run_module "$MODULE"
    [ "$status" -eq 0 ]
    grep -q "python3 -m venv $TMPDIR/rabbitboot-python-venv\." "$FAKE_LOG"
    [ -z "$(find "$TMPDIR" -maxdepth 1 -name 'rabbitboot-python-venv.*' 2>/dev/null)" ]
    ! grep -qE 'pip3? install|update-alternatives|ln -s' "$FAKE_LOG"
}

@test "APT: venv failure fails verification and still cleans temporary files" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3 venv_fail

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Python venv verification failed"* ]]
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
    [ -z "$(find "$TMPDIR" -maxdepth 1 -name 'rabbitboot-python-venv.*' 2>/dev/null)" ]
    ! grep -q '^apt-get ' "$FAKE_LOG"
}

@test "APT: venv command must actually create the environment directory" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3 venv_no_create

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Python venv verification failed"* ]]
    [ -z "$(find "$TMPDIR" -maxdepth 1 -name 'rabbitboot-python-venv.*' 2>/dev/null)" ]
}

@test "APT: pip verification failure is detected" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3 pip_fail

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"pip verification failed"* ]]
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
}

@test "APT: interpreter verification failure is detected" {
    setup_fakes_for_pm APT
    mark_installed python3 python3-pip python3-venv
    make_fake_python python3 version_fail

    run_module "$MODULE"
    [ "$status" -eq 1 ]
    [[ $output == *"Python interpreter verification failed"* ]]
    grep -qx 'reason=Installed verification failed.' "$RESULT_FILE"
}

@test "Python module never performs global pip installations or interpreter symlink changes" {
    ! grep -qE 'pip3?[[:space:]]+install|update-alternatives|ln[[:space:]]+-s' "$MODULE"
}

@test "all supported package managers partially install only missing Python pip component" {
    local pm pkg
    for pm in APT DNF YUM Pacman Zypper; do
        reset_fake_environment
        setup_fakes_for_pm "$pm"
        case $pm in
            APT)
                mark_installed python3 python3-venv
                mark_available python3-pip
                pkg=python3-pip
                make_fake_python python3
                ;;
            DNF|YUM|Zypper)
                mark_installed python3
                mark_available python3-pip
                pkg=python3-pip
                make_fake_python python3
                ;;
            Pacman)
                mark_installed python
                mark_available python-pip
                pkg=python-pip
                make_fake_python python
                ;;
        esac
        run_module "$MODULE"
        [ "$status" -eq 0 ]
        grep -qx 'status=installed' "$RESULT_FILE"
        grep -qx "$(install_command_for_pm "$pm" "$pkg")" "$FAKE_LOG"
        [ "$(grep -cE '^((apt-get|dnf|yum) install |pacman --noconfirm -S |zypper --non-interactive install )' "$FAKE_LOG")" -eq 1 ]
        [ -z "$(find "$TMPDIR" -maxdepth 1 -name 'rabbitboot-python-venv.*' 2>/dev/null)" ]
    done
}

