# Linux Cgroup Always

Ghostty-like `linux-cgroup = always` feature via systemd-run. The benefit is overall improved desktop interactivity by preventing resource hogging, enhancing isolation, and ensuring fair resource distribution.

This works with { `alacritty`, `deepin-terminal`, `foot`, `kitty`, `konsole`, `mate-terminal`, `qterminal`, `roxterm`, `screen`, `terminator`, `terminology`, `tmux: server`, `urxvt`, `urxvtd`, `wezterm-gui`, `wezterm-mux-server`, `xfce4-terminal`, `xterm`, `zellij` } and interactive shells { `bash`, `fish`, `zsh` }. For GUI desktop applications and standalone commands, use `cgrun` and `cgutil`. Refer to the end of the readme for Ghostty and GNOME Terminal setup.

> [!NOTE]
> Modern VTE-based terminals (such as Guake, LXTerminal, Ptyxis, Sakura, and Tilix) isolate tabs natively via `vte-spawn-*.scope` and require no extra configuration.

### Why Cgroup Isolation Works

* **Per-group CPU division:** In Linux cgroup v2 (`cpu.weight`), CPU bandwidth is partitioned **per cgroup first**, not per process. If your desktop session runs in one scope and a `make -j32` build runs in another at the default equal weight (`100`), the build scope is capped at **50% (1/2)** of total CPU under full contention rather than starving the desktop.
* **Contained thread contention:** Those 32 compiler processes split that 50% share among themselves (~1.5% each), while your desktop scope keeps uninterrupted access to its 50% share.

## Desktop Applications (`cgrun` & `cgutil`)

Standalone utilities in `bin/` allow launching GUI desktop applications (or arbitrary commands) inside isolated systemd user scopes with full `cpu`, `io`, and `cpuset` controller support. Running `cgrun` or `cgutil` without any resource-tuning options simply places the application in its own dedicated cgroup scope for fair resource isolation.

### Installation

Copy the utilities to `/usr/local/bin`:

```bash
sudo cp bin/cgrun bin/cgutil /usr/local/bin/
sudo chmod +x /usr/local/bin/cgrun /usr/local/bin/cgutil
```

To uninstall, remove the two files:

```bash
sudo rm -f /usr/local/bin/cgrun /usr/local/bin/cgutil
```

### Wrapping `.desktop` Applications with `cgutil`

`cgutil` copies a system (or Flatpak) `.desktop` file into `~/.local/share/applications/`, sets `DBusActivatable=false`, and prefixes all `Exec=` lines with `cgrun`.

```bash
# Find the .desktop filename for an installed application
$ cgutil --search obs
com.obsproject.Studio.desktop (OBS Studio)

$ cgutil --search handbrake
fr.handbrake.ghb.desktop (HandBrake)

# Wrap an application with default cgroup settings
$ cgutil com.obsproject.Studio.desktop

# Wrap an application with custom nice priority, CPU quota, or CPU affinity
$ cgutil --nice 10 --quota 75 --cpus 0-7 fr.handbrake.ghb.desktop
Installed: /home/mario/.local/share/applications/fr.handbrake.ghb.desktop
Exec=/usr/local/bin/cgrun --nice 10 --quota 75 --cpus 0-7 -- ghb %f

# Pin a game launcher (e.g. Steam) to specific CCDs and export WINE_CPU_TOPOLOGY
$ cgutil --cpus 0-5,24-29 steam
Installed: /home/mario/.local/share/applications/steam.desktop
Exec=/usr/local/bin/cgrun --cpus 0-5,24-29 -- /usr/bin/steam %U
Exec=/usr/local/bin/cgrun --cpus 0-5,24-29 -- /usr/bin/steam steam://store
...

# List wrapped .desktop files
$ cgutil --list
com.obsproject.Studio.desktop
  Exec=/usr/local/bin/cgrun obs
fr.handbrake.ghb.desktop
  Exec=/usr/local/bin/cgrun --nice 10 --quota 75 --cpus 0-7 -- ghb %f
steam.desktop
  Exec=/usr/local/bin/cgrun --cpus 0-5,24-29 -- /usr/bin/steam %U
  Exec=/usr/local/bin/cgrun --cpus 0-5,24-29 -- /usr/bin/steam steam://store
  ...

# Remove a local .desktop override
$ cgutil --remove steam
Removed: /home/mario/.local/share/applications/steam.desktop
```

Alternatively, to pin individual games rather than the entire Steam client, set the game's **Launch Options** in Steam to use `cgrun` (or CachyMod `taskmod` if you don't need a separate systemd scope):

```text
cgrun --cpus 0-5,24-29 -- %command%
```

### Running Commands Directly with `cgrun`

`cgrun` can also wrap commands directly from a terminal or custom launcher. When `--cpus` is provided, `cgrun` expands comma-separated CPUs, ranges (`start-end`), and strides (`start-end:step`), applying `AllowedCPUs` to the scope and exporting `WINE_CPU_TOPOLOGY` in the exact order specified.

```bash
# Run a background job with low priority and a CPU quota
$ cgrun --nice 10 --quota 80 -- /usr/bin/ffmpeg -i input.mp4 output.mp4
$ cgrun --nice 15 -- make -j$(nproc)

# Pin to physical cores only (stride 2) with explicit weight and NUMA node affinity
$ cgrun --weight 500 --cpus 0-47:2 --memnodes 0-1 -- ./my-simulation-job
```

---

## Terminal Shell Activation

Preferably, source the environment file near the top of your shell startup script for early activation.

```bash
# ~/.bashrc
source /path/to/env-systemd/attach_shell_to_unique_cgroup.bash

# ~/.config/fish/config.fish
source /path/to/env-systemd/attach_shell_to_unique_cgroup.fish

# ~/.zshrc
source /path/to/env-systemd/attach_shell_to_unique_cgroup.zsh
```

Or copy the env file to your shell function folder. Comment out the line calling `attach_shell_to_unique_cgroup`. Instead, call it near the top of your shell startup script.

## Verification

Launch the terminal application and check the cgroup membership.

```bash
$ cat /proc/self/cgroup 
---------------------------------------------------------------
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope
```

The `systemd-cgtop` command can be used to monitor resource usage. Being deeply nested, `cgtop` shows one service entry where the `app.slice` task groups reside.

```bash
$ systemd-cgtop
----------------------------------------------------------------------
CGroup                            Tasks   %CPU Memory Input/s Output/s
/                                   986 1600.9     5G       -        -
user.slice                          470 1599.8     2G       -        -
user.slice/user-1000.slice          470 1599.8   1.9G       -        -
user.slice/.../user@1000.service    155 1598.1 580.7M       -        -
user.slice/.../session-2.scope      306    0.2   1.1G       -        -
system.slice                         66    0.1 444.9M       -        -
```

## Starting tmux or Terminal Emulator interactively

The `INVOCATION_ID` environment variable is set by `systemd` for all processes started as part of a service unit, including those launched via `systemd-run`. If starting `screen`, `tmux`, `zellij`, or another terminal emulator from inside the shell, clear the `INVOCATION_ID` variable.

```bash
$ env INVOCATION_ID= konsole -e zsh
$ env INVOCATION_ID= qterminal -e zsh
$ env INVOCATION_ID= screen -S my_project
$ env INVOCATION_ID= tmux
$ env INVOCATION_ID= zellij
```

## Terminal Helper Functions 

### cgterm_cpus

The `cgterm_cpus [list|range|stride|preset|all]` function gets or sets CPU affinity, restricting tasks to a chosen set of logical processors. It accepts individual IDs, ranges (`start-end`), and stepped strides (`start-end:step`).

```bash
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope

$ cgterm_cpus
cpus: 0-31

$ cgterm_cpus 0-7:2,12
cpus: 0,2,4,6,12

$ cgterm_cpus 0-7,16,20
cpus: 0-7,16,20

$ cgterm_cpus all
memnodes: 0-1
cpus: 0-31
```

Ten user-defined environment variables can be used to define named CPU presets (`performance`, `powersave`, `ccd1`..`ccd4`, and `list1`..`list4`). Set the IDs to your CPU specification or custom layout—such as isolating specific CCDs or excluding SMT siblings—in your shell config or `/etc/environment` so both `cgterm_cpus` and `cgrun`/`cgutil` can reference them by name.

| Preset Name        | Environment Variable                       |
| :---               | :---                                       |
| `performance`      | `CGTERM_PERFORMANCE_CPUS`                  |
| `powersave`        | `CGTERM_POWERSAVE_CPUS`                    |
| `ccd1` .. `ccd4`   | `CGTERM_CCD1_CPUS` .. `CGTERM_CCD4_CPUS`   |
| `list1` .. `list4` | `CGTERM_LIST1_CPUS` .. `CGTERM_LIST4_CPUS` |

```bash
$ export CGTERM_PERFORMANCE_CPUS="0-7"
$ export CGTERM_PERFORMANCE_CPUS="0-7:2" # exclude SMT
$ cgterm_cpus performance
cpus: 0,2,4,6

$ export CGTERM_POWERSAVE_CPUS="8-23"
$ cgterm_cpus powersave
cpus: 8-23

$ export CGTERM_CCD1_CPUS="0-5,24-29"
$ cgterm_cpus ccd1
cpus: 0-5,24-29

$ export CGTERM_LIST1_CPUS="0-5,24-29,12-17,36-41"
$ cgterm_cpus list1
cpus: 0-5,24-29,12-17,36-41
```

### cgterm_memnodes

The `cgterm_memnodes [list,range,all]` function can be used to get/set the CPU affinity, which restricts the tasks to a specific set of memory nodes.

Calling `cgterm_cpus` with `all`, `performance`, or `powersave` resets the control group `cpuset.mems` to default.

```bash
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope

$ cgterm_memnodes
memnodes: 0-1
$ cgterm_cpus
cpus: 0-31

$ cgterm_memnodes 0
memnodes: 0
cpus: 0-7,16-23

$ cgterm_memnodes all
memnodes: 0-1
cpus: 0-31
```

### cgterm_quota

The `cgterm_quota [1..100]` function can be used to get/set the max CPU quota percentage. The default percent is 100 with a range of 1 to 100.

```bash
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope
$ cgterm_quota
quota: 100

$ primesieve 1e12
Seconds: 5.224

$ cgterm_quota 50
quota: 50

$ primesieve 1e12
Seconds: 10.543
```

### cgterm_weight

The `cgterm_weight [1..10000, idle, normal]` function can be used to get/set the relative priority for CPU and I/O resources, when there is contention. A cgroup with a higher weight will receive a proportionally larger share. The normal weight is 100 with a range of 1 to 10,000. Specifying `idle` will mark the control group for "idle scheduling",
equivalent to running the tasks with the `SCHED_IDLE` policy.

The weight is applied to `cpu.weight` and `io.weight`.

```bash
# terminal one
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope
$ cgterm_weight 100 (default)
weight: 100

$ primesieve 1e12
Seconds: 10.699

# terminal two
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-2715.scope
$ cgterm_weight 500
weight: 500

$ primesieve 1e12
Seconds: 7.041
```

### cgterm_nice

Alternatively, the `cgterm_nice [-20..19, idle, normal]` function can be used to get/set the weight using the same values as the `nice` command, ranging from -20 to 19 (normal 0). A cgroup with a lower nice value will receive a relative larger share. Specifying `idle` will mark the control group for "idle scheduling", its processes become low-priority tasks.

The resulting CPU weight is applied to `io.weight`, as well.

```bash
# terminal one
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-3608.scope
$ cgterm_nice 0 (default)
nice: 0

$ primesieve 1e12
Seconds: 6.039

# terminal two
$ cat /proc/self/cgroup
0::/user.slice/.../user@1000.service/app.slice/shell-2715.scope
$ cgterm_nice 9
nice: 9

$ primesieve 1e12
Seconds: 10.437
```

### cgterm_reset

The `cgterm_reset` function can be used to reset the control group files.

```bash
$ cgterm_reset
cpus: 0-31       # cpuset.cpus      0 or 0-N
memnodes: 0-1    # cpuset.mems      0 or 0-N
quota: 100       # cpu.max          max 100000
weight: 100      # cpu/io.weight    100
nice: 0          # cpu.weight.nice  0
```

---

## Ghostty

Ghostty can isolate each terminal surface directly with the `linux-cgroup = always` option: `~/.config/ghostty/config`

Calling `attach_shell_to_unique_cgroup` is a NO-OP, does nothing.

## GNOME Terminal

Isolating GNOME Terminal windows is possible as well, simply adding the `CPUQuota` entry to the service file.

Likewise, calling `attach_shell_to_unique_cgroup` is a NO-OP.

```bash
mkdir -p ~/.config/systemd/user
cd ~/.config/systemd/user
cp /usr/lib/systemd/user/gnome-terminal-server.service .
```

Edit the file and add line `CPUQuota=100%` to the Service section. Add also, `AllowedCPUs=0-N` matching your system specification.

```text
[Unit]
Description=GNOME Terminal Server
PartOf=graphical-session.target

[Service]
Slice=app-org.gnome.Terminal.slice
CPUQuota=100%
AllowedCPUs=0-15
Type=dbus
BusName=org.gnome.Terminal
ExecStart=/usr/lib/gnome-terminal-server
TimeoutStopSec=5s
KillMode=process
```

Restart the service. This will close any opened GNOME Terminal windows. So, be mindful of any unsave work inside GNOME Terminal.

```bash
systemctl --user daemon-reload
systemctl --user restart gnome-terminal-server.service
```

## VTE-Based Terminals (Guake, LXTerminal, Ptyxis, Sakura, Tilix)

Modern versions of VTE (`libvte`) natively delegate each child shell process to its own systemd user scope (`vte-spawn-<UUID>.scope`) under `app.slice` whenever a systemd user session is active. Because each tab or window is already isolated in a dedicated scope with `cpu` and `cpuset` controllers enabled, calling `attach_shell_to_unique_cgroup` is a NO-OP and all `cgterm_*` helper functions work out of the box.

---

## Acknowledgement

Thank you, CachyOS community with sounding board and testing.

- ms178, nutcase, phusho
- Co-Pilots: Gemini LLM

## LICENSE 

```text
This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 3 of the License, or
at your option any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
```

