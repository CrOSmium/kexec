# Static Binaries

## kexec-static-x86_64-devkexec

Static x86_64 `kexec-tools 2.0.29` build patched for this repo's loadable
kernel module.

Unlike a normal `kexec` binary, this binary does not call the real
`kexec_load(2)` syscall or `reboot(LINUX_REBOOT_CMD_KEXEC)` directly. It talks
to `/dev/kexec`, so it does not need `LD_PRELOAD=redir.so`.

Example:

```bash
insmod ./kexec_mod.ko
./kexec-static-x86_64-devkexec -c -l ./bzImage --reuse-cmdline
./kexec-static-x86_64-devkexec -e
```

The file-based syscall path (`kexec_file_load`) is intentionally disabled in
this patched static build because the module currently implements the classic
`kexec_load` path. Use `-c`/`--kexec-syscall` when loading so kexec-tools does
not try the file-based syscall first.

## vmcore-dmesg-static-x86_64

Unmodified static `vmcore-dmesg` from the same kexec-tools build. It is included
only because it is produced by the build; it is not needed for normal kexec
testing.
