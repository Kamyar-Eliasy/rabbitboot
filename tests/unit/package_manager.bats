#!/usr/bin/env bats
# Unit tests: shared Core package manager helpers.

load ../test_helper

setup() {
    setup_rabbitboot_env
    FAKE_BIN="$TEST_ROOT/fakebin"
    FAKE_LOG="$TEST_ROOT/commands.log"
    mkdir -p "$FAKE_BIN"
    : > "$FAKE_LOG"
    export FAKE_BIN FAKE_LOG
}

teardown() {
    teardown_rabbitboot_env
}

@test "reports supported package managers and rejects unsupported values" {
    local pm
    for pm in APT DNF YUM Pacman Zypper; do
        package_manager_supported "$pm"
    done
    ! package_manager_supported Unknown
    ! package_manager_supported apk
    [ "$(package_manager_supported_names)" = "APT, DNF, YUM, Pacman, Zypper" ]
}

@test "maps query and install commands for every supported package manager" {
    [ "$(package_manager_query_command APT)" = "dpkg-query" ]
    [ "$(package_manager_query_command DNF)" = "rpm" ]
    [ "$(package_manager_query_command YUM)" = "rpm" ]
    [ "$(package_manager_query_command Pacman)" = "pacman" ]
    [ "$(package_manager_query_command Zypper)" = "rpm" ]

    [ "$(package_manager_install_command APT)" = "apt-get" ]
    [ "$(package_manager_install_command DNF)" = "dnf" ]
    [ "$(package_manager_install_command YUM)" = "yum" ]
    [ "$(package_manager_install_command Pacman)" = "pacman" ]
    [ "$(package_manager_install_command Zypper)" = "zypper" ]

    local rc=0
    package_manager_query_command apk >/dev/null || rc=$?
    [ "$rc" -eq 1 ]
    rc=0
    package_manager_install_command apk >/dev/null || rc=$?
    [ "$rc" -eq 1 ]
}

@test "APT query uses dpkg status metadata and distinguishes unknown states" {
    cat > "$FAKE_BIN/dpkg-query" <<'EOF'
#!/bin/bash
printf 'dpkg-query %s\n' "$*" >> "$FAKE_LOG"
case ${FAKE_DPKG_MODE:-} in
    installed) printf 'install ok installed'; exit 0 ;;
    config-files) printf 'deinstall ok config-files'; exit 0 ;;
    missing) exit 1 ;;
    broken) exit 2 ;;
    weird) printf 'unexpected-state'; exit 0 ;;
esac
exit 1
EOF
    chmod +x "$FAKE_BIN/dpkg-query"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    export FAKE_DPKG_MODE=installed
    local rc=0
    package_manager_query_state APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "installed" ]

    export FAKE_DPKG_MODE=config-files
    rc=0
    package_manager_query_state APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "not-installed" ]

    export FAKE_DPKG_MODE=missing
    rc=0
    package_manager_query_state APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "not-installed" ]

    export FAKE_DPKG_MODE=weird
    rc=0
    package_manager_query_state APT openssh-server || rc=$?
    [ "$rc" -eq 1 ]
    [ -z "$PACKAGE_MANAGER_PACKAGE_STATE" ]

    export FAKE_DPKG_MODE=broken
    rc=0
    package_manager_query_state APT openssh-server || rc=$?
    [ "$rc" -eq 1 ]
    [ -z "$PACKAGE_MANAGER_PACKAGE_STATE" ]

    grep -q '^dpkg-query -W -f=\${Status} openssh-server$' "$FAKE_LOG"
}

@test "rpm-based query handles installed, missing and error states" {
    cat > "$FAKE_BIN/rpm" <<'EOF'
#!/bin/bash
printf 'rpm %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_RPM_RC:-1}"
EOF
    chmod +x "$FAKE_BIN/rpm"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local pm rc
    for pm in DNF YUM Zypper; do
        export FAKE_RPM_RC=0
        rc=0
        package_manager_query_state "$pm" openssh || rc=$?
        [ "$rc" -eq 0 ]
        [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "installed" ]

        export FAKE_RPM_RC=1
        rc=0
        package_manager_query_state "$pm" openssh || rc=$?
        [ "$rc" -eq 0 ]
        [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "not-installed" ]

        export FAKE_RPM_RC=2
        rc=0
        package_manager_query_state "$pm" openssh || rc=$?
        [ "$rc" -eq 1 ]
        [ -z "$PACKAGE_MANAGER_PACKAGE_STATE" ]
    done
    grep -q '^rpm -q openssh$' "$FAKE_LOG"
}

@test "Pacman query uses pacman -Q and handles error states" {
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/bin/bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_PACMAN_RC:-1}"
EOF
    chmod +x "$FAKE_BIN/pacman"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    export FAKE_PACMAN_RC=0
    local rc=0
    package_manager_query_state Pacman openssh || rc=$?
    [ "$rc" -eq 0 ]
    [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "installed" ]

    export FAKE_PACMAN_RC=1
    rc=0
    package_manager_query_state Pacman openssh || rc=$?
    [ "$rc" -eq 0 ]
    [ "$PACKAGE_MANAGER_PACKAGE_STATE" = "not-installed" ]

    export FAKE_PACMAN_RC=2
    rc=0
    package_manager_query_state Pacman openssh || rc=$?
    [ "$rc" -eq 1 ]
    [ -z "$PACKAGE_MANAGER_PACKAGE_STATE" ]

    grep -q '^pacman -Q openssh$' "$FAKE_LOG"
}

@test "install runs the non-interactive command for each package manager" {
    local cmd
    for cmd in apt-get dnf yum pacman zypper; do
        cat > "$FAKE_BIN/$cmd" <<'EOF'
#!/bin/bash
printf '%s %s\n' "$(basename "$0")" "$*" >> "$FAKE_LOG"
exit 0
EOF
        chmod +x "$FAKE_BIN/$cmd"
    done
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    package_manager_install APT openssh-server
    package_manager_install DNF openssh-server
    package_manager_install YUM openssh-server
    package_manager_install Pacman openssh
    package_manager_install Zypper openssh

    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
    grep -q '^dnf install -y openssh-server$' "$FAKE_LOG"
    grep -q '^yum install -y openssh-server$' "$FAKE_LOG"
    grep -q '^pacman --noconfirm -S openssh$' "$FAKE_LOG"
    grep -q '^zypper --non-interactive install openssh$' "$FAKE_LOG"

    local rc=0
    package_manager_install apk openssh-server || rc=$?
    [ "$rc" -eq 1 ]
}
