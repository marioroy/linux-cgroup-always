## Uninstall

The deprecated "cgconfig.uninstall" script is left here.

Run the uninstall script to drop the shared pool support.

```text
$ ./cgconfig.uninstall

Removing pool of cgroup entries from /etc/cgconfig.conf
group user.slice/user-ID.slice/term-0 {
        perm {
                admin {
                        uid = [USER];
                        gid = [USER];
                }
                task {
                        tuid = [USER];
                        tgid = [USER];
                }
        }
}
...
Disabling and removing set-owner-cgroup-procs-ID.service
Removed '/etc/systemd/system/sysinit.target.wants/set-owner...
Please reboot the machine for the changes to take effect
```

