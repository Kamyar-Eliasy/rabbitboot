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

@test "APT installs non-interactively without touching policy-rc.d" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
printf 'DEBIAN_FRONTEND=%s\n' "${DEBIAN_FRONTEND:-}" >> "$FAKE_LOG"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/apt-get"
    mkdir -p "$TEST_ROOT/etc"
    local policy="$TEST_ROOT/etc/policy-rc.d"
    printf '#!/bin/sh\nexit 0\n' > "$policy"
    chmod 700 "$policy"
    local before
    before=$(cat "$policy")
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install APT openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'apt-get install -y openssh-server' "$FAKE_LOG"
    grep -qx 'DEBIAN_FRONTEND=noninteractive' "$FAKE_LOG"
    [ "$(cat "$policy")" = "$before" ]
}

@test "DNF installs non-interactively with dnf install -y" {
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'dnf %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/dnf"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install DNF openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'dnf install -y openssh-server' "$FAKE_LOG"
    ! grep -qE '^(apt-get|yum|pacman|zypper) ' "$FAKE_LOG"
}

@test "YUM installs non-interactively with yum install -y" {
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/usr/bin/env bash
printf 'yum %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/yum"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install YUM openssh-server || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'yum install -y openssh-server' "$FAKE_LOG"
    ! grep -qE '^(apt-get|dnf|pacman|zypper) ' "$FAKE_LOG"
}

@test "Pacman installs non-interactively with --noconfirm -S" {
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/pacman"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install Pacman openssh || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'pacman --noconfirm -S openssh' "$FAKE_LOG"
    ! grep -qE '^(apt-get|dnf|yum|zypper) ' "$FAKE_LOG"
}

@test "Zypper installs non-interactively with zypper --non-interactive install" {
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/usr/bin/env bash
printf 'zypper %s\n' "$*" >> "$FAKE_LOG"
exit "${FAKE_INSTALL_RC:-0}"
EOF
    chmod +x "$FAKE_BIN/zypper"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install Zypper openssh || rc=$?
    [ "$rc" -eq 0 ]
    grep -qx 'zypper --non-interactive install openssh' "$FAKE_LOG"
    ! grep -qE '^(apt-get|dnf|yum|pacman) ' "$FAKE_LOG"
}

@test "installation failure returns exact package manager exit code" {
    local pm cmd rc
    for pm in APT DNF YUM Pacman Zypper; do
        case $pm in
            APT) cmd=apt-get ;;
            DNF) cmd=dnf ;;
            YUM) cmd=yum ;;
            Pacman) cmd=pacman ;;
            Zypper) cmd=zypper ;;
        esac
        cat > "$FAKE_BIN/$cmd" <<EOF
#!/usr/bin/env bash
printf '$cmd %s\\n' "\$*" >> "\$FAKE_LOG"
exit 100
EOF
        chmod +x "$FAKE_BIN/$cmd"
        export PATH="$FAKE_BIN:/usr/bin:/bin"
        rc=0
        package_manager_install "$pm" testpkg || rc=$?
        [ "$rc" -eq 100 ]
    done
}

@test "installer error output is not concealed" {
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'simulated repository failure\n' >&2
exit 1
EOF
    chmod +x "$FAKE_BIN/dnf"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    run bash -c 'source "$1/core/package_manager.sh"; package_manager_install DNF nginx' _ "$PROJECT_ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"simulated repository failure"* ]]
}

@test "package_manager_install rejects unknown package managers and empty packages" {
    local rc=0
    package_manager_install apk pkg || rc=$?
    [ "$rc" -eq 1 ]
    rc=0
    package_manager_install APT "" || rc=$?
    [ "$rc" -eq 1 ]
}

@test "missing package manager executable returns 127 without cross-family fallback" {
    cat > "$FAKE_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
    chmod +x "$FAKE_BIN/apt-get"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local rc=0
    package_manager_install DNF nginx || rc=$?
    [ "$rc" -eq 127 ]
    [ ! -s "$FAKE_LOG" ]
}

@test "package availability reports available, unavailable and unknown for all managers" {
    cat > "$FAKE_BIN/apt-cache" <<'EOF'
#!/usr/bin/env bash
printf 'apt-cache %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
printf 'E: No packages found\n' >&2
exit 100
EOF
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'dnf %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
printf 'Error: No matching Packages to list\n' >&2
exit 1
EOF
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/usr/bin/env bash
printf 'yum %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
printf 'Error: No matching Packages to list\n' >&2
exit 1
EOF
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
printf 'pacman %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
printf "error: package 'testpkg' was not found\n" >&2
exit 1
EOF
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/usr/bin/env bash
printf 'zypper %s\n' "$*" >> "$FAKE_LOG"
if [[ -n ${FAKE_AVAIL_RC:-} ]]; then
    exit "$FAKE_AVAIL_RC"
fi
printf "package 'testpkg' not found\n" >&2
exit 104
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
    grep -q '^dnf info testpkg$' "$FAKE_LOG"
    grep -q '^yum info testpkg$' "$FAKE_LOG"
    grep -q '^pacman -Si testpkg$' "$FAKE_LOG"
    grep -q '^zypper --non-interactive info testpkg$' "$FAKE_LOG"

    rm -f "$FAKE_BIN/apt-cache"
    local saved_path=$PATH
    export PATH="$FAKE_BIN"
    rc=0
    package_manager_package_available APT testpkg || rc=$?
    [ "$rc" -eq 2 ]
    rc=0
    package_manager_package_available unknown testpkg || rc=$?
    [ "$rc" -eq 2 ]
    rc=0
    package_manager_package_available APT "" || rc=$?
    [ "$rc" -eq 2 ]
    export PATH="$saved_path"
}

@test "package availability distinguishes query failures and stale metadata from unavailable packages" {
    cat > "$FAKE_BIN/apt-cache" <<'EOF'
#!/usr/bin/env bash
printf 'E: Could not open file /var/lib/apt/lists/lock\n' >&2
exit 100
EOF
    cat > "$FAKE_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
printf 'Error: Failed to download metadata for repo\n' >&2
exit 1
EOF
    cat > "$FAKE_BIN/yum" <<'EOF'
#!/usr/bin/env bash
printf 'Error: Cannot retrieve repository metadata\n' >&2
exit 1
EOF
    cat > "$FAKE_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
printf 'error: failed to synchronize all databases\n' >&2
exit 1
EOF
    cat > "$FAKE_BIN/zypper" <<'EOF'
#!/usr/bin/env bash
printf 'Problem with the RPM database\n' >&2
exit 1
EOF
    chmod +x "$FAKE_BIN/apt-cache" "$FAKE_BIN/dnf" "$FAKE_BIN/yum" "$FAKE_BIN/pacman" "$FAKE_BIN/zypper"
    export PATH="$FAKE_BIN:/usr/bin:/bin"

    local pm rc
    for pm in APT DNF YUM Pacman Zypper; do
        rc=0
        package_manager_package_available "$pm" testpkg || rc=$?
        [ "$rc" -eq 2 ]
    done
}

@test "availability checks use live configured-repository metadata without cache-only flags" {
    ! grep -qE 'apt-cache .*--no|dnf[[:space:]].*--cacheonly|yum[[:space:]]+-C|pacman[[:space:]]+-Sy|zypper[[:space:]].*--no-refresh' "$PROJECT_ROOT/core/package_manager.sh"
    grep -q 'dnf info "\$package"' "$PROJECT_ROOT/core/package_manager.sh"
    grep -q 'yum info "\$package"' "$PROJECT_ROOT/core/package_manager.sh"
    grep -q 'pacman -Si "\$package"' "$PROJECT_ROOT/core/package_manager.sh"
    grep -q 'zypper --non-interactive info "\$package"' "$PROJECT_ROOT/core/package_manager.sh"
}

@test "package manager helpers contain no service suppression or upgrade logic" {
    ! grep -qE 'policy-rc|RABBITBOOT_POLICY|SERVICE_SUPPRESSION|suppression' "$PROJECT_ROOT/core/package_manager.sh"
    ! grep -qE 'apt-get (upgrade|dist-upgrade|full-upgrade|update)|dnf (upgrade|update)|yum (update|upgrade)|zypper (refresh|update|upgrade)|pacman[[:space:]]+-Sy|add-apt-repository|apt-key' "$PROJECT_ROOT/core/package_manager.sh"
    ! grep -q '|| true' "$PROJECT_ROOT/core/package_manager.sh"
}
