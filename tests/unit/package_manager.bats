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

@test "APT install uses non-interactive command with temporary policy-rc.d suppression" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
[[ -f $RABBITBOOT_POLICY_RC_D ]] && printf 'policy-present\n' >> "$FAKE_STATE_FILE"
[[ -x $RABBITBOOT_POLICY_RC_D ]] && printf 'policy-executable\n' >> "$FAKE_STATE_FILE"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/apt-get"
    mkdir -p "$TEST_ROOT/etc"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/etc/policy-rc.d"
    export FAKE_STATE_FILE="$TEST_ROOT/policy-state"
    export PATH="$FAKE_BIN:/usr/bin:/bin"
    : > "$FAKE_STATE_FILE"

    local rc=0
    package_manager_install APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
    grep -qx 'policy-present' "$FAKE_STATE_FILE"
    grep -qx 'policy-executable' "$FAKE_STATE_FILE"
    [ ! -e "$RABBITBOOT_POLICY_RC_D" ]
    [ "$PACKAGE_MANAGER_SERVICE_SUPPRESSION" = "temporary-policy-rc.d" ]
}

@test "APT install cleans temporary policy-rc.d after installer failure" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
exit 100
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/etc/policy-rc.d"
    mkdir -p "$TEST_ROOT/etc"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install APT nginx || rc=$?
    [ "$rc" -eq 100 ]
    grep -qx 'apt-get install -y nginx' "$FAKE_LOG"
    [ ! -e "$RABBITBOOT_POLICY_RC_D" ]
    [ "$PACKAGE_MANAGER_SERVICE_SUPPRESSION" = "temporary-policy-rc.d" ]
}

@test "existing policy-rc.d is never overwritten and blocks installation" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/etc/policy-rc.d"
    mkdir -p "$TEST_ROOT/etc"
    printf '#!/bin/sh\nexit 0\n' > "$RABBITBOOT_POLICY_RC_D"
    chmod 700 "$RABBITBOOT_POLICY_RC_D"
    local before
    before=$(cat "$RABBITBOOT_POLICY_RC_D")
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install APT nginx || rc=$?
    [ "$rc" -eq 3 ]
    [ "$PACKAGE_MANAGER_SERVICE_SUPPRESSION" = "existing-policy-rc.d" ]
    [ "$(cat "$RABBITBOOT_POLICY_RC_D")" = "$before" ]
    [ ! -e "$FAKE_LOG" ] || [ ! -s "$FAKE_LOG" ]
}

@test "package managers without safe temporary suppression fail closed" {
    local cmd pm
    for pm in DNF YUM Pacman Zypper; do
        case $pm in
            DNF) cmd=dnf ;;
            YUM) cmd=yum ;;
            Pacman) cmd=pacman ;;
            Zypper) cmd=zypper ;;
        esac
        cat > "$FAKE_BIN/$cmd" <<EOF
#!/usr/bin/env bash
printf '$cmd %s\n' "\$*" >> "\$FAKE_LOG"
exit 0
EOF
        chmod +x "$FAKE_BIN/$cmd"
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        local rc=0
        package_manager_install "$pm" testpkg || rc=$?
        [ "$rc" -eq 3 ]
        [ "$PACKAGE_MANAGER_SERVICE_SUPPRESSION" = "unsupported" ]
        ! grep -q "^${cmd} " "$FAKE_LOG"
    done
}

@test "package_manager_install rejects unknown package managers" {
    local rc=0
    package_manager_install apk pkg || rc=$?
    [ "$rc" -eq 1 ]
    rc=0
    package_manager_install APT "" || rc=$?
    [ "$rc" -eq 1 ]
}

@test "package availability reports available, unavailable and unknown safely" {
    cat > "$FAKE_BIN/apt-cache" <<'EOF'
#!/usr/bin/env bash
printf 'apt-cache %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_AVAIL_RC:-100}"
EOF
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'dnf %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_AVAIL_RC:-1}"
EOF
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/usr/bin/env bash
printf 'yum %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_AVAIL_RC:-1}"
EOF
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_AVAIL_RC:-1}"
EOF
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/usr/bin/env bash
printf 'zypper %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_AVAIL_RC:-104}"
EOF
    chmod +x "$FAKE_BIN/apt-cache" "$FAKE_BIN/dnf" "$FAKE_BIN/yum" "$FAKE_BIN/pacman" "$FAKE_BIN/zypper"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local pm rc
    for pm in APT DNF YUM Pacman Zypper; do
        export FAKE_AVAIL_RC=0
        rc=0
        package_manager_package_available "$pm" testpkg || rc=$?
        [ "$rc" -eq 0 ]

        unset FAKE_AVAIL_RC
        rc=0
        package_manager_package_available "$pm" testpkg || rc=$?
        [ "$rc" -eq 1 ]

        export FAKE_AVAIL_RC=2
        rc=0
        package_manager_package_available "$pm" testpkg || rc=$?
        [ "$rc" -eq 2 ]
    done
    grep -q '^apt-cache show testpkg$' "$FAKE_LOG"
    grep -q '^dnf --cacheonly info testpkg$' "$FAKE_LOG"
    grep -q '^yum -C info testpkg$' "$FAKE_LOG"
    grep -q '^pacman -Si testpkg$' "$FAKE_LOG"
    grep -q '^zypper --non-interactive --no-refresh info testpkg$' "$FAKE_LOG"

    rm -f "$FAKE_BIN/apt-cache"
    rc=0
    package_manager_package_available APT testpkg || rc=$?
    [ "$rc" -eq 2 ]
    rc=0
    package_manager_package_available unknown testpkg || rc=$?
    [ "$rc" -eq 2 ]
    rc=0
    package_manager_package_available APT "" || rc=$?
    [ "$rc" -eq 2 ]
}

@test "APT install restores existing traps after success" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/etc/policy-rc.d"
    mkdir -p "$TEST_ROOT/etc"
    export PATH="$FAKE_BIN:/usr/bin:/bin"
    trap 'printf old-exit >/dev/null' EXIT
    trap 'printf old-int >/dev/null' INT
    local before_exit before_int after_exit after_int
    before_exit=$(trap -p EXIT)
    before_int=$(trap -p INT)

    local rc=0
    package_manager_install APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    after_exit=$(trap -p EXIT)
    after_int=$(trap -p INT)
    [ "$after_exit" = "$before_exit" ]
    [ "$after_int" = "$before_int" ]
    [ ! -e "$RABBITBOOT_POLICY_RC_D" ]
    trap - EXIT INT
}

@test "APT install removes temporary policy-rc.d when interrupted during installation" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
kill -TERM "$PPID"
sleep 1
exit 143
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/etc/policy-rc.d"
    mkdir -p "$TEST_ROOT/etc"
    export PATH="$FAKE_BIN:/usr/bin:/bin"
    local before
    before=$(trap -p EXIT)

    run bash -c 'source "$1/core/package_manager.sh"; package_manager_install APT openssh-server' _ "$PROJECT_ROOT"
    [ "$status" -eq 143 ]
    grep -q '^apt-get install -y openssh-server$' "$FAKE_LOG"
    [ ! -e "$RABBITBOOT_POLICY_RC_D" ]
    # The child shell restores its inherited EXIT trap only in its own process.
    [ "$(trap -p EXIT)" = "$before" ]
}

@test "APT install fails closed when temporary policy location is not creatable" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export RABBITBOOT_POLICY_RC_D="$TEST_ROOT/missing-dir/policy-rc.d"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install APT nginx || rc=$?
    [ "$rc" -eq 3 ]
    [ "$PACKAGE_MANAGER_SERVICE_SUPPRESSION" = "unavailable" ]
    [ ! -e "$RABBITBOOT_POLICY_RC_D" ]
    [ ! -e "$FAKE_LOG" ] || [ ! -s "$FAKE_LOG" ]
}
