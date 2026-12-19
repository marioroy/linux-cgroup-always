# This file must be sourced in Bash:

function attach_shell_to_unique_cgroup {
    # Launch a new bash shell within a systemd-run scope,
    # with the CPU controller explicitly enabled.

    # If not running interactively or previously attached, do nothing.
    [[ $- != *i* || -n "$INVOCATION_ID" ]] && return 0

    # Modern versions of VTE (libvte) natively delegate child shell
    # processes to systemd user scopes (vte-spawn-*.scope) whenever
    # systemd user sessions are active. These terminals are supported
    # out of the box and do not need to be added to the list below
    # (e.g., Guake, LXTerminal, Ptyxis, Sakura, Tilix).
    #
    # Ghostty provides support with the "linux-cgroup = always" option.
    # Refer to README for GNOME Terminal. Other terminal applications
    # can be supported, by adding /proc/$PPID/comm result to the list.

    # If the parent terminal command is not in the list, do nothing.
    local cmd=""
    read -r cmd < "/proc/$PPID/comm"

    case "$cmd" in
        alacritty | deepin-terminal | foot | kitty | konsole | mate-terminal | \
        qterminal | roxterm | terminator | terminology | urxvt | urxvtd | \
        wezterm-gui | xfce4-terminal | xterm )
            # supported - proceed
            ;;
        screen | sshd-session | "tmux: server" | wezterm-mux-ser | zellij )
            # supported
            ;;
        *) return 0
    esac

    # Launch shell with the cgroup CPU controller enabled.
    # Using lscpu as nproc may differ depending on CPU affinity.
    local cpus=(); readarray -t cpus < <(lscpu --parse=cpu)
    local ncpus=$((${cpus[-1]} + 1))

    exec systemd-run -q --user --scope --unit="shell-$$" \
         -p CPUQuota=${ncpus}00% -p IOAccounting=yes \
         -p AllowedCPUs="0-${cpus[-1]}" -- "$BASH"
}

_cgterm_expand_cpu_list() {
    local list="$1"
    local part start end step i joined
    local -a cpus=()
    local -A seen=()
    local IFS=','

    for part in $list; do
        if [[ "$part" =~ ^([0-9]+)-([0-9]+)(:([0-9]+))?$ ]]; then
            start=${BASH_REMATCH[1]}
            end=${BASH_REMATCH[2]}
            step=${BASH_REMATCH[4]:-1}
            if (( start > end || step < 1 )); then
                echo "Invalid CPU range: $part" >&2
                return 1
            fi
            for (( i=start; i<=end; i+=step )); do
                if [[ -z "${seen[$i]}" ]]; then
                    seen[$i]=1
                    cpus+=("$i")
                fi
            done
        elif [[ "$part" =~ ^[0-9]+$ ]]; then
            if [[ -z "${seen[$part]}" ]]; then
                seen[$part]=1
                cpus+=("$part")
            fi
        else
            echo "Invalid CPU specification: $part" >&2
            return 1
        fi
    done

    if (( ${#cpus[@]} == 0 )); then
        echo "Empty CPU list" >&2
        return 1
    fi

    (IFS=','; echo "${cpus[*]}")
}

function cgterm_cpus {
    # Get or set the cgroup list of CPU indices or ranges.
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    if [ ! -e "/sys/fs/cgroup/$cpath/cpuset.cpus" ]; then
        echo "cannot access cpuset.cpus: not available"
        return 1
    fi

    if [ -z "$1" ]; then
        local cpus; read -r cpus < "/sys/fs/cgroup/$cpath/cpuset.cpus"
        if [ -z "$cpus" ]; then
            read -r cpus < "/sys/fs/cgroup/$cpath/cpuset.cpus.effective"
        fi
        echo "cpus: $cpus"
    else
        if [[ "$cgroup" = *"$match"* ]]; then
            echo "cannot apply change: attached to a base cgroup"
            return 1
        fi

        local spec="$1"
        local reset_mems=0

        if [[ "$spec" == "all" ]]; then
            local -a cpus=(); readarray -t cpus < <(lscpu --parse=cpu)
            spec="0-${cpus[-1]}"
            reset_mems=1
        elif [[ "$spec" =~ ^(performance|powersave|ccd[1-4]|list[1-4])$ ]]; then
            local var_name="CGTERM_${spec^^}_CPUS"
            if [[ -z "${!var_name}" ]]; then
                echo "cannot apply change: $var_name undefined"
                return 1
            fi
            spec="${!var_name}"
            reset_mems=1
        fi

        local expanded
        expanded=$(_cgterm_expand_cpu_list "$spec") || return 1
        echo "$expanded" > "/sys/fs/cgroup/$cpath/cpuset.cpus" || return 1

        if (( reset_mems )) && [[ -z "$2" ]]; then
            cgterm_memnodes "all" "_internal_use_"
        fi

        cgterm_cpus
    fi
}

function cgterm_memnodes {
    # Get or set the cgroup list of memory nodes indices or ranges.
    # Call cgterm_cpus with a list of CPUs for given memory nodes.
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    if [ ! -e "/sys/fs/cgroup/$cpath/cpuset.mems" ]; then
        echo "cannot access cpuset.mems: not available"
        return 1
    fi

    if [ -z "$1" ]; then
        local nodes; read -r nodes < "/sys/fs/cgroup/$cpath/cpuset.mems"
        if [ -z "$nodes" ]; then
            read -r nodes < "/sys/fs/cgroup/$cpath/cpuset.mems.effective"
        fi
        echo "memnodes: $nodes"
    else
        if [[ "$cgroup" = *"$match"* ]]; then
            echo "cannot apply change: attached to a base cgroup"
            return 1
        fi
        if [ "$1" = "all" ]; then
            local nodes=(); readarray -t nodes < <(lscpu --parse=node)
            local last="${nodes[-1]}"
            # Check for null in case NUMA disabled from kernel config
            [[ -z "$last" || "$last" = "# Node" ]] && last=0
            echo "0-$last" > "/sys/fs/cgroup/$cpath/cpuset.mems" || return 1
            if [ -z "$2" ]; then
                cgterm_memnodes
                # prevent recursion with "all" argument
                cgterm_cpus "all" "_internal_use_"
            fi
        else
            echo "$1" > "/sys/fs/cgroup/$cpath/cpuset.mems" || return 1
            local nodes; read -r nodes < "/sys/fs/cgroup/$cpath/cpuset.mems"
            nodes=(${nodes//,/ })

            # Expand a mixed range string like "0-1,3" into a list of integers
            local integers="" part begin end
            for part in "${nodes[@]}"; do
                if [[ "$part" =~ ^[0-9]+-[0-9]+$ ]]; then
                    begin="${part%-*}"; end="${part#*-}"
                    integers+="$(seq "$begin" "$end" | tr '\n' '|')"
                else
                    integers+="$part|"
                fi
            done

            # Build a list of CPUs connected to the memory nodes
            local regex=",(${integers%|*})$"
            local lscpu=(); readarray -t lscpu < <(lscpu --parse=cpu,node)
            local cpus="" line
            for line in "${lscpu[@]}"; do
                if [[ "$line" =~ $regex ]]; then
                    cpus+="${line%,*} "
                fi
            done

            # Display memory nodes and apply CPU affinity
            cgterm_memnodes
            if [ -z "$cpus" ]; then
                cgterm_cpus all
            else
                cgterm_cpus "$cpus"
            fi
        fi
    fi
}

function cgterm_nice {
    # Get or set the cgroup nice value [-20..19, idle, normal].
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath idle nice

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    read -r idle < "/sys/fs/cgroup/$cpath/cpu.idle"
    read -r nice < "/sys/fs/cgroup/$cpath/cpu.weight.nice"

    if [ -z "$1" ]; then
        if [ "$idle" = "1" ]; then
            echo "nice: idle"
        else
            echo "nice: $nice"
        fi
    else
        if [[ "$cgroup" = *"$match"* ]]; then
            echo "cannot apply change: attached to a base cgroup"
            return 1
        fi
        if [[ "$1" = "idle" ]]; then
            echo "1" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                echo "1" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "nice: idle"
        elif [[ "$1" = "normal" ]]; then
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "nice: 0"
        elif [[ "$1" =~ ^-?[0-9]+$ ]] && (($1 >= -20 && $1 <= 19)); then
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "$1" > "/sys/fs/cgroup/$cpath/cpu.weight.nice" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                local weight
                read -r weight < "/sys/fs/cgroup/$cpath/cpu.weight"
                echo "$weight" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "nice: $1"
        else
            echo "invalid argument"
            return 1
        fi
    fi
}

function cgterm_quota {
    # Get or set the cgroup quota percent [1..100].
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath cpuline max period
    local cpus=(); readarray -t cpus < <(lscpu --parse=cpu)
    local ncpus=$((${cpus[-1]} + 1))

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    read -r cpuline < "/sys/fs/cgroup/$cpath/cpu.max"
    max=${cpuline% *}
    period=${cpuline#* }

    if [ "$max" = "max" ]; then
        max=$((ncpus * period))
    fi

    if [ -z "$1" ]; then
        echo "quota: $((max * 100 / ncpus / period))"
    else
        if [[ "$cgroup" = *"$match"* ]]; then
            echo "cannot apply change: attached to a base cgroup"
            return 1
        fi
        if [[ "$1" =~ ^[0-9]+$ ]] && (($1 >= 1 && $1 <= 100)); then
            max=$((ncpus * period * $1 / 100))
            echo "$max $period" > "/sys/fs/cgroup/$cpath/cpu.max" || return 1
            echo "quota: $1"
        else
            echo "invalid argument"
            return 1
        fi
    fi
}

function cgterm_weight {
    # Get or set the cgroup weight [1..10000, idle, normal].
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath idle weight

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    read -r idle < "/sys/fs/cgroup/$cpath/cpu.idle"
    read -r weight < "/sys/fs/cgroup/$cpath/cpu.weight"

    if [ -z "$1" ]; then
        if [ "$idle" = "1" ]; then
            echo "weight: idle"
        else
            echo "weight: $weight"
        fi
    else
        if [[ "$cgroup" = *"$match"* ]]; then
            echo "cannot apply change: attached to a base cgroup"
            return 1
        fi
        if [[ "$1" = "idle" ]]; then
            echo "1" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                echo "1" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "weight: idle"
        elif [[ "$1" = "normal" ]]; then
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "weight: 100"
        elif [[ "$1" =~ ^[0-9]+$ ]] && (($1 >= 1 && $1 <= 10000)); then
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "$1" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
                echo "$1" > "/sys/fs/cgroup/$cpath/io.weight"
            fi
            echo "weight: $1"
        else
            echo "invalid argument"
            return 1
        fi
    fi
}

function cgterm_reset {
    # Reset the cgroup nice, quota, and weight values.
    local match="/user.slice/user-$UID.slice/term-"
    local cgroup cpath cpuline period

    read -r cgroup < "/proc/self/cgroup"
    cpath=${cgroup#*::/}

    read -r cpuline < "/sys/fs/cgroup/$cpath/cpu.max"
    period=${cpuline#* }

    if [[ "$cgroup" = *"$match"* ]]; then
        echo "cannot reset values: attached to a base cgroup"
        return 1
    fi

    echo "max $period" > "/sys/fs/cgroup/$cpath/cpu.max" || return 1
    echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
    echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1

    if [ -e "/sys/fs/cgroup/$cpath/io.weight" ]; then
        echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
    fi

    # Reset the cpuset cpus and mems values.
    if [ -e "/sys/fs/cgroup/$cpath/cpuset.cpus" ]; then
        local lscpu=(); readarray -t lscpu < <(lscpu --parse=cpu,node)
        local last="${lscpu[-1]}"
        local lastnode=${last#*,}
        # Check for null in case NUMA disabled from kernel config
        [ -z "$lastnode" ] && lastnode=0
        echo "0-${last%,*}" > "/sys/fs/cgroup/$cpath/cpuset.cpus"
        echo "0-$lastnode" > "/sys/fs/cgroup/$cpath/cpuset.mems"
    fi

    # Display the key-value pairs.
    cgterm_cpus
    cgterm_memnodes
    cgterm_quota
    cgterm_weight
    cgterm_nice
}

attach_shell_to_unique_cgroup

