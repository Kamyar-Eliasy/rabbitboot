#!/usr/bin/env bash
# system_info.sh - Collect Linux server information once per session.
# Every source is checked; missing utilities/files yield "Unknown" instead of errors.

[[ -n ${_RABBITBOOT_SYSTEM_INFO_LOADED:-} ]] && return 0
_RABBITBOOT_SYSTEM_INFO_LOADED=1

SYS_OS_NAME="Unknown"
SYS_OS_VERSION="Unknown"
SYS_KERNEL="Unknown"
SYS_CPU_MODEL="Unknown"
SYS_CPU_CORES="Unknown"
SYS_RAM_TOTAL="Unknown"
SYS_RAM_AVAILABLE="Unknown"
SYS_DISK_TOTAL="Unknown"
SYS_DISK_AVAILABLE="Unknown"
SYS_ARCH="Unknown"
SYS_PACKAGE_MANAGER="Unknown"
SYS_COLLECTED=0

_si_trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    printf '%s' "$s"
}

# Convert a value in KiB to a human readable string using awk (no numfmt needed).
_si_kb_to_human() {
    local kb=$1
    [[ $kb =~ ^[0-9]+$ ]] || { printf 'Unknown'; return; }
    awk -v kb="$kb" 'BEGIN {
        gb = kb / 1048576;
        if (gb >= 1) printf "%.1f GiB", gb;
        else printf "%.1f MiB", kb / 1024;
    }' 2>/dev/null || printf 'Unknown'
}

_si_read_os_release() {
    local file=${RABBITBOOT_OS_RELEASE:-/etc/os-release}
    [[ -r $file ]] || return 1

    local line key val name="" pretty="" version_id="" version=""
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*# ]] && continue
        [[ $line == *=* ]] || continue
        key=${line%%=*}
        val=${line#*=}
        val=${val#\"}; val=${val%\"}
        val=${val#\'}; val=${val%\'}
        case $key in
            NAME) [[ -n $val ]] && name=$val ;;
            PRETTY_NAME) [[ -n $val ]] && pretty=$val ;;
            VERSION_ID) [[ -n $val && -z $version_id ]] && version_id=$val ;;
            VERSION) [[ -n $val && -z $version ]] && version=$val ;;
        esac
    done < "$file"
    if [[ -n $name ]]; then SYS_OS_NAME=$name
    elif [[ -n $pretty ]]; then SYS_OS_NAME=$pretty
    fi
    if [[ -n $version_id ]]; then SYS_OS_VERSION=$version_id
    elif [[ -n $version ]]; then SYS_OS_VERSION=$version
    fi
    [[ -n $SYS_OS_NAME ]] || SYS_OS_NAME="Unknown"
    [[ -n $SYS_OS_VERSION ]] || SYS_OS_VERSION="Unknown"
}

# Detect the primary package manager from distribution identity + availability.
# Preference comes from the distribution, not just from which binary exists.
_si_detect_package_manager() {
    local id="" like="" file=${RABBITBOOT_OS_RELEASE:-/etc/os-release}
    if [[ -r $file ]]; then
        local line key val
        while IFS= read -r line || [[ -n $line ]]; do
            line=${line%$'\r'}
            [[ $line == *=* ]] || continue
            key=${line%%=*}
            val=${line#*=}
            val=${val#\"}; val=${val%\"}
            val=${val#\'}; val=${val%\'}
            case $key in
                ID) id=${val,,} ;;
                ID_LIKE) like=${val,,} ;;
            esac
        done < "$file"
    fi

    local family=""
    case " $id $like " in
        *" debian "*|*" ubuntu "*|*" linuxmint "*|*" pop "*|*" kali "*|*" raspbian "*) family="apt" ;;
        *" fedora "*|*" rhel "*|*" centos "*|*" rocky "*|*" almalinux "*) family="dnf" ;;
        *" suse "*|*" opensuse "*|*" sles "*|*" opensuse-leap "*|*" opensuse-tumbleweed "*) family="zypper" ;;
        *" arch "*|*" archlinux "*|*" manjaro "*|*" endeavouros "*|*" garuda "*|*" cachyos "*) family="pacman" ;;
    esac

    _si_pm_available() {
        local candidate=$1
        case $candidate in
            apt) command -v apt-get >/dev/null 2>&1 ;;
            dnf) command -v dnf >/dev/null 2>&1 ;;
            yum) command -v yum >/dev/null 2>&1 ;;
            zypper) command -v zypper >/dev/null 2>&1 ;;
            pacman) command -v pacman >/dev/null 2>&1 ;;
            *) return 1 ;;
        esac
    }

    # When the distribution family is known, only its own package manager
    # family is accepted. If it is missing we report Unknown instead of
    # picking an unrelated manager installed on the system.
    case $family in
        apt)
            if _si_pm_available apt; then printf 'APT'; else printf 'Unknown'; fi
            return ;;
        dnf)
            if _si_pm_available dnf; then printf 'DNF'
            elif _si_pm_available yum; then printf 'YUM'
            else printf 'Unknown'
            fi
            return ;;
        zypper)
            if _si_pm_available zypper; then printf 'Zypper'; else printf 'Unknown'; fi
            return ;;
        pacman)
            if _si_pm_available pacman; then printf 'Pacman'; else printf 'Unknown'; fi
            return ;;
    esac

    # Fallback only when the distribution family could not be identified.
    if _si_pm_available apt; then printf 'APT'
    elif _si_pm_available dnf; then printf 'DNF'
    elif _si_pm_available yum; then printf 'YUM'
    elif _si_pm_available zypper; then printf 'Zypper'
    elif _si_pm_available pacman; then printf 'Pacman'
    else printf 'Unknown'
    fi
}

system_info_collect() {
    if (( SYS_COLLECTED )); then
        return 0
    fi

    local cpu_file=${RABBITBOOT_CPUINFO:-/proc/cpuinfo}
    local mem_file=${RABBITBOOT_MEMINFO:-/proc/meminfo}

    _si_read_os_release || true

    if command -v uname >/dev/null 2>&1; then
        SYS_KERNEL=$(uname -r 2>/dev/null) || SYS_KERNEL="Unknown"
        SYS_ARCH=$(uname -m 2>/dev/null) || SYS_ARCH="Unknown"
    fi
    [[ -n $SYS_KERNEL ]] || SYS_KERNEL="Unknown"
    [[ -n $SYS_ARCH ]] || SYS_ARCH="Unknown"

    # CPU model
    if [[ -r $cpu_file ]]; then
        local model=""
        model=$(awk -F: '/^[[:space:]]*model name[[:space:]]*:/ { sub(/^[^:]*:/, ""); gsub(/^[ \t]+|[ \t]+$/, ""); print; exit }' "$cpu_file" 2>/dev/null || true)
        [[ -n $model ]] && SYS_CPU_MODEL=$model
        if [[ $SYS_CPU_MODEL == "Unknown" ]]; then
            model=$(awk -F: '/^[[:space:]]*Hardware[[:space:]]*:/ { sub(/^[^:]*:/, ""); gsub(/^[ \t]+|[ \t]+$/, ""); print; exit }' "$cpu_file" 2>/dev/null || true)
            [[ -n $model ]] && SYS_CPU_MODEL=$model
        fi
    fi

    # CPU cores (prefer the same cpuinfo source used for the model)
    local cores=""
    if [[ -r $cpu_file ]] && command -v grep >/dev/null 2>&1; then
        cores=$(grep -c '^processor' "$cpu_file" 2>/dev/null || true)
    fi
    if [[ ! $cores =~ ^[0-9]+$ ]] && command -v nproc >/dev/null 2>&1; then
        cores=$(nproc 2>/dev/null || true)
    fi
    [[ $cores =~ ^[0-9]+$ ]] && SYS_CPU_CORES=$cores

    # Memory
    if [[ -r $mem_file ]]; then
        local total_kb avail_kb
        total_kb=$(awk '/^MemTotal:/ { print $2; exit }' "$mem_file" 2>/dev/null || true)
        avail_kb=$(awk '/^MemAvailable:/ { print $2; exit }' "$mem_file" 2>/dev/null || true)
        if [[ -z $avail_kb ]]; then
            avail_kb=$(awk '/^MemFree:/ { print $2; exit }' "$mem_file" 2>/dev/null || true)
        fi
        if [[ -n $total_kb ]]; then
            SYS_RAM_TOTAL=$(_si_kb_to_human "$total_kb")
        fi
        if [[ -n $avail_kb ]]; then
            SYS_RAM_AVAILABLE=$(_si_kb_to_human "$avail_kb")
        fi
    fi

    # Disk usage of root filesystem
    if command -v df >/dev/null 2>&1; then
        local df_out total avail
        df_out=$(df -Pk / 2>/dev/null | awk 'NR==2 { print $2, $4 }')
        if [[ -n $df_out ]]; then
            total=${df_out%% *}
            avail=${df_out##* }
            [[ $total =~ ^[0-9]+$ ]] && SYS_DISK_TOTAL=$(_si_kb_to_human "$total")
            [[ $avail =~ ^[0-9]+$ ]] && SYS_DISK_AVAILABLE=$(_si_kb_to_human "$avail")
        fi
    fi

    SYS_PACKAGE_MANAGER=$(_si_detect_package_manager)
    [[ -n $SYS_PACKAGE_MANAGER ]] || SYS_PACKAGE_MANAGER="Unknown"

    SYS_COLLECTED=1
    return 0
}

system_info_display() {
    printf 'SYSTEM INFORMATION\n'
    ui_line '-'
    printf 'OS: %s %s\n' "$SYS_OS_NAME" "$SYS_OS_VERSION"
    printf 'Kernel: %s\n' "$SYS_KERNEL"
    printf 'CPU: %s (%s cores)\n' "$SYS_CPU_MODEL" "$SYS_CPU_CORES"
    printf 'RAM: %s total / %s available\n' "$SYS_RAM_TOTAL" "$SYS_RAM_AVAILABLE"
    printf 'Disk: %s total / %s available\n' "$SYS_DISK_TOTAL" "$SYS_DISK_AVAILABLE"
    printf 'Architecture: %s\n' "$SYS_ARCH"
    printf 'Package Manager: %s\n' "$SYS_PACKAGE_MANAGER"
}

# Log collected values (no sensitive data).
system_info_log() {
    log_info "System info: OS=${SYS_OS_NAME} ${SYS_OS_VERSION}; Kernel=${SYS_KERNEL}; Arch=${SYS_ARCH}; CPU=${SYS_CPU_MODEL} (${SYS_CPU_CORES} cores); RAM=${SYS_RAM_TOTAL} total/${SYS_RAM_AVAILABLE} available; Disk=${SYS_DISK_TOTAL} total/${SYS_DISK_AVAILABLE} available; Package manager=${SYS_PACKAGE_MANAGER}"
}
