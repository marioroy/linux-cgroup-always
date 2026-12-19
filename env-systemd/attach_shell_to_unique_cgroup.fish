# This file must be sourced in Fish:

function attach_shell_to_unique_cgroup
    # Launch a new fish shell within a systemd-run scope,
    # with the CPU controller explicitly enabled.

    # If not running interactively or previously attached, do nothing.
    if not status --is-interactive
        or test -n "$INVOCATION_ID"
        return 0
    end

    # Modern versions of VTE (libvte) natively delegate child shell
    # processes to systemd user scopes (vte-spawn-*.scope) whenever
    # systemd user sessions are active. These terminals are supported
    # out of the box and do not need to be added to the list below
    # (e.g., Guake, LXTerminal, Ptyxis, Sakura, Tilix).
    #
    # Ghostty provides support with the "linux-cgroup = always" option.
    # Refer to README for GNOME Terminal. Other terminal applications
    # can be supported, by adding /proc/$ppid/comm result to the list.

    # If the parent terminal command is not in the list, do nothing.
    read -l stat < /proc/self/stat
    set -l ppid (string split ' ' -- $stat)[4]
    read -l cmd < "/proc/$ppid/comm"

    switch "$cmd"
        case alacritty deepin-terminal foot kitty konsole mate-terminal \
             qterminal roxterm terminator terminology urxvt urxvtd \
             wezterm-gui xfce4-terminal xterm
            # supported - proceed
        case screen sshd-session "tmux: server" wezterm-mux-ser zellij
            # supported
        case '*'
            return 0
    end

    # Launch shell with the cgroup CPU controller enabled.
    # Using lscpu as nproc may differ depending on CPU affinity.
    set --local cpus (lscpu --parse=cpu)
    set --local ncpus (math "$cpus[-1] + 1")
    set --local FISH (status fish-path)

    exec systemd-run -q --user --scope --unit="shell-$fish_pid" \
         -p CPUQuota="$ncpus"00% -p IOAccounting=yes \
         -p AllowedCPUs="0-$cpus[-1]" -- "$FISH"
end

function _cgterm_expand_cpu_list
    set --local list "$argv[1]"
    set --local cpus

    for part in (string split "," -- "$list")
        if string match -rq '^(?<start>[0-9]+)-(?<end>[0-9]+)(:(?<step>[0-9]+))?$' -- "$part"
            test -z "$step"; and set step 1
            if test "$start" -gt "$end" -o "$step" -lt 1
                echo "Invalid CPU range: $part" >&2
                return 1
            end
            for i in (seq "$start" "$step" "$end")
                if not contains -- "$i" $cpus
                    set --append cpus "$i"
                end
            end
        else if string match -rq '^[0-9]+$' -- "$part"
            if not contains -- "$part" $cpus
                set --append cpus "$part"
            end
        else
            echo "Invalid CPU specification: $part" >&2
            return 1
        end
    end

    if test (count $cpus) -eq 0
        echo "Empty CPU list" >&2
        return 1
    end

    string join "," -- $cpus
end

function cgterm_cpus
    # Get or set the cgroup list of CPU indices or ranges.
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)
    set --local arg $argv[1]

    if not test -e "/sys/fs/cgroup/$cpath/cpuset.cpus"
        echo "cannot access cpuset.cpus: not available"
        return 1
    end

    if test -z "$arg"
        read -l cpus < "/sys/fs/cgroup/$cpath/cpuset.cpus"
        if test -z "$cpus"
            read cpus < "/sys/fs/cgroup/$cpath/cpuset.cpus.effective"
        end
        echo "cpus: $cpus"
    else
        if string match --quiet --regex -- "$match" "$cgroup"
            echo "cannot apply change: attached to a base cgroup"
            return 1
        end

        set --local spec "$arg"
        set --local reset_mems 0

        if test "$spec" = "all"
            set --local cpus (lscpu --parse=cpu)
            set spec "0-$cpus[-1]"
            set reset_mems 1
        else if string match -rq '^(performance|powersave|ccd[1-4]|list[1-4])$' -- "$spec"
            set --local var_name "CGTERM_"(string upper "$spec")"_CPUS"
            if not set -q $var_name; or test -z "$$var_name"
                echo "cannot apply change: $var_name undefined"
                return 1
            end
            set spec "$$var_name"
            set reset_mems 1
        end

        set --local expanded (_cgterm_expand_cpu_list "$spec"); or return 1
        echo "$expanded" > "/sys/fs/cgroup/$cpath/cpuset.cpus"; or return 1

        if test "$reset_mems" -eq 1 -a -z "$argv[2]"
            cgterm_memnodes "all" "_internal_use_"
        end

        cgterm_cpus
    end
end

function cgterm_memnodes
    # Get or set the cgroup list of memory nodes indices or ranges.
    # Call cgterm_cpus with a list of CPUs for given memory nodes.
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)
    set --local arg $argv[1]

    if not test -e "/sys/fs/cgroup/$cpath/cpuset.mems"
        echo "cannot access cpuset.mems: not available"
        return 1
    end

    if test -z "$arg"
        read -l nodes < "/sys/fs/cgroup/$cpath/cpuset.mems"
        if test -z "$nodes"
            read nodes < "/sys/fs/cgroup/$cpath/cpuset.mems.effective"
        end
        echo "memnodes: $nodes"
    else
        if string match --quiet --regex -- "$match" "$cgroup"
            echo "cannot apply change: attached to a base cgroup"
            return 1
        end
        if test "$arg" = "all"
            set --local nodes (lscpu --parse=node)
            set --local last $nodes[-1]
            # Check for null in case NUMA disabled from kernel config
            if test -z "$last"; or string match -q "# Node" "$var"
                set last 0
            end
            echo "0-$last" > "/sys/fs/cgroup/$cpath/cpuset.mems" || return 1
            if test -z $argv[2]
                cgterm_memnodes
                # prevent recursion with "all" argument
                cgterm_cpus "all" "_internal_use_"
            end
        else
            echo "$arg" > "/sys/fs/cgroup/$cpath/cpuset.mems" || return 1
            read -l nodes < "/sys/fs/cgroup/$cpath/cpuset.mems"
            set nodes (string split ',' -- $nodes)

            # Expand a mixed range string like "0-1,3" into a list of integers
            set --local integers ""
            for part in $nodes
                if string match --quiet --regex -- "\A[0-9]+-[0-9]+\Z" "$part"
                    set part (string split '-' -- $part)
                    set --local begin $part[1]
                    set --local end $part[2]
                    set integers "$integers"(seq "$begin" "$end" | tr '\n' '|')
                else
                    set integers "$integers""$part|"
                end
            end

            # Build a list of CPUs connected to the memory nodes
            set integers (string trim -r -c '|' $integers)
            set --local lscpu (lscpu --parse=cpu,node)
            set --local cpus ""
            for line in $lscpu
                if string match --quiet --regex -- ",($integers)\Z" "$line"
                    set line (string split ',' -- $line)
                    set cpus "$cpus""$line[1] "
                end
            end

            # Display memory nodes and apply CPU affinity
            cgterm_memnodes
            if test -z "$cpus"
                cgterm_cpus all
            else
                cgterm_cpus "$cpus"
            end
        end
    end
end

function cgterm_nice
    # Get or set the cgroup nice value [-20..19, idle, normal].
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)
    set --local arg $argv[1]

    read -l idle < "/sys/fs/cgroup/$cpath/cpu.idle"
    read -l nice < "/sys/fs/cgroup/$cpath/cpu.weight.nice"

    if test -z "$arg"
        if test "$idle" = "1"
            echo "nice: idle"
        else
            echo "nice: $nice"
        end
    else
        if string match --quiet --regex -- "$match" "$cgroup"
            echo "cannot apply change: attached to a base cgroup"
            return 1
        end
        if test "$arg" = "idle"
            echo "1" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                echo "1" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "nice: idle"
        else if test "$arg" = "normal"
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "nice: 0"
        else if string match --quiet --regex -- "\A-?[0-9]+\Z" "$arg"
                and test "$arg" -ge -20
                and test "$arg" -le  19
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "$arg" > "/sys/fs/cgroup/$cpath/cpu.weight.nice" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                read -l weight < "/sys/fs/cgroup/$cpath/cpu.weight"
                echo "$weight" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "nice: $arg"
        else
            echo "invalid argument"
            return 1
        end
    end
end

function cgterm_quota
    # Get or set the cgroup quota percent [1..100].
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)
    set --local arg $argv[1]

    read -l cpuline < "/sys/fs/cgroup/$cpath/cpu.max"
    set cpuline (string split ' ' -- $cpuline)
    set --local max $cpuline[1]
    set --local period $cpuline[2]
    set --local cpus (lscpu --parse=cpu)
    set --local ncpus (math "$cpus[-1] + 1")

    if test "$max" = "max"
        set max (math "$ncpus * $period")
    end

    if test -z "$arg"
        echo "quota:" (math -s0 "$max * 100 / $ncpus / $period")
    else
        if string match --quiet --regex -- "$match" "$cgroup"
            echo "cannot apply change: attached to a base cgroup"
            return 1
        end
        if string match --quiet --regex -- "\A[0-9]+\Z" "$arg"
                and test "$arg" -ge 1
                and test "$arg" -le 100
            set max (math -s0 "$ncpus * $period * $arg / 100")
            echo "$max $period" > "/sys/fs/cgroup/$cpath/cpu.max" || return 1
            echo "quota: $arg"
        else
            echo "invalid argument"
            return 1
        end
    end
end

function cgterm_weight
    # Get or set the cgroup weight [1..10000, idle, normal].
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)
    set --local arg $argv[1]

    read -l idle < "/sys/fs/cgroup/$cpath/cpu.idle"
    read -l weight < "/sys/fs/cgroup/$cpath/cpu.weight"

    if test -z "$arg"
        if test "$idle" = "1"
            echo "weight: idle"
        else
            echo "weight: $weight"
        end
    else
        if string match --quiet --regex -- "$match" "$cgroup"
            echo "cannot apply change: attached to a base cgroup"
            return 1
        end
        if test "$arg" = "idle"
            echo "1" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                echo "1" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "weight: idle"
        else if test "$arg" = "normal"
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "weight: 100"
        else if string match --quiet --regex -- "\A[0-9]+\Z" "$arg"
                and test "$arg" -ge 1
                and test "$arg" -le 10000
            echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
            echo "$arg" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1
            if test -e "/sys/fs/cgroup/$cpath/io.weight"
                echo "$arg" > "/sys/fs/cgroup/$cpath/io.weight"
            end
            echo "weight: $arg"
        else
            echo "invalid argument"
            return 1
        end
    end
end

function cgterm_reset
    # Reset the cgroup nice, quota, and weight values.
    set --local UID (id -u)
    set --local match "/user.slice/user-$UID.slice/term-"

    read -l cgroup < "/proc/self/cgroup"
    set --local cpath (string replace -r '^.*::/' '' $cgroup)

    read -l cpuline < "/sys/fs/cgroup/$cpath/cpu.max"
    set cpuline (string split ' ' -- $cpuline)
    set --local period $cpuline[2]

    if string match --quiet --regex -- "$match" "$cgroup"
        echo "cannot reset values: attached to a base cgroup"
        return 1
    end

    echo "max $period" > "/sys/fs/cgroup/$cpath/cpu.max" || return 1
    echo "0" > "/sys/fs/cgroup/$cpath/cpu.idle" || return 1
    echo "100" > "/sys/fs/cgroup/$cpath/cpu.weight" || return 1

    if test -e "/sys/fs/cgroup/$cpath/io.weight"
        echo "100" > "/sys/fs/cgroup/$cpath/io.weight"
    end

    # Reset the cpuset cpus and mems values.
    if test -e "/sys/fs/cgroup/$cpath/cpuset.cpus"
        set --local lscpu (lscpu --parse=cpu,node)
        set --local last (string split ',' -- $lscpu[-1])
        set --local lastnode $last[2]
        # Check for null in case NUMA disabled from kernel config
        if test -z "$lastnode"
            set lastnode 0
        end
        echo "0-$last[1]" > "/sys/fs/cgroup/$cpath/cpuset.cpus"
        echo "0-$lastnode" > "/sys/fs/cgroup/$cpath/cpuset.mems"
    end

    # Display the key-value pairs.
    cgterm_cpus
    cgterm_memnodes
    cgterm_quota
    cgterm_weight
    cgterm_nice
end

attach_shell_to_unique_cgroup

