# Module execution probe

This external module qualifies the Android experimental module loader. Its
initialization calls through a relocated function pointer and leaves the
read-only `result` parameter at 42 only after the call succeeds. Unloading it
exercises the module exit path. It grants no permissions and changes no hooks
or SELinux policy.

The standalone kernel builder owns the opt-in `--module-probe` configuration
and out-of-tree module build. Neither compiling the module nor enabling
`CONFIG_MODULES` establishes that executable module memory works on iOS.
KernelSU and its hooks need separate qualification after this probe runs.
The experimental profile keeps product features built-in and rejects any
in-tree `=m` setting; only this external module qualifies the loader.
