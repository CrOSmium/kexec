# kexec-mod
Kexec as a loadable kernel module for Linux kernels based on
[kexec-module](https://github.com/amonakov/kexec-module).

## Purpose
This loadable kernel module enables users of Linux kernels without built-in
Kexec support to still make use of Kexec functionality. For instance, you may
use this module to boot to a more recent kernel if you are unable to replace
the boot image.

## Support status

| Kernel | Arch | Status |
| --- | --- | --- |
| Linux 4.14 | x86_64 / `ARCH=x86` | Builds as `kernel/kexec_mod.ko` |
| Linux 5.x | arm64 / `ARCH=arm64` | Original upstream support, not reverified in this fork yet |

The current x86_64 path targets the classic `kexec_load` flow. Crash-kexec and
`kexec_file_load` are not wired up in this module path yet.

## Kernel Build Requirements

This project builds an external kernel module. You do not need to rebuild the
whole kernel, but you do need a prepared build directory for the exact target
kernel. A usable build directory contains generated files such as:

```text
include/generated/autoconf.h
include/generated/utsrelease.h
include/generated/asm-offsets.h
Module.symvers
```

`Module.symvers` is especially important when `CONFIG_MODVERSIONS` is enabled.
The module version string comes from `include/generated/utsrelease.h`; there is
no safe standalone `KERNEL_VERSION` flag. If `UTS_RELEASE` does not match the
target kernel's `uname -r`, `insmod` can reject the module.

On installed systems `/lib/modules/$(uname -r)/build` is often the right path,
but extracted root filesystems may contain a broken absolute symlink. In that
case, use the real build directory or recreate one from matching source and
config.

## Building
The project is comprised of two parts:

- `kernel/` contains the Linux kernel module that exposes Kexec functionality
via `/dev/kexec`.
- `user/` contains a helper library that allows the use of an unpatched
`kexec-tools`.

### Pre-requisites
Make sure you have installed the necessary packages for building Linux kernel
modules on your system (e.g., `make` and `gcc`).

### Kernel module
Enter the `kernel` directory:

```bash
cd kernel/
```

Then build the module against a prepared kernel build directory:

```bash
make KDIR=/path/to/kernel-build
```

You can specify the target architecture explicitly:

```bash
make KDIR=/path/to/kernel-build ARCH=x86
make KDIR=/path/to/kernel-build ARCH=arm64
```

This builds `kexec_mod.ko`. Some architectures may also build an arch-specific
companion module while that support is being consolidated.

For out-of-tree kernel builds where `KDIR` is the source tree and generated
files live elsewhere, pass `O`:

```bash
make KDIR=/path/to/linux-source O=/path/to/linux-build ARCH=x86
```

For ChromiumOS 4.14 x86_64, use `ARCH=x86`, not `ARCH=x86_64`:

```bash
make KDIR=/path/to/prepared-4.14-build ARCH=x86
```

For arm64:

```bash
make KDIR=/path/to/prepared-arm64-build ARCH=arm64
```

The ChromiumOS 4.14 x86_64 source tree used for initial verification is:

```bash
/home/appleflyer/chromiumos/src/third_party/kernel/4.14
```

The module was built successfully against a prepared x86_64 output directory:

```bash
make -C kernel KDIR=/tmp/opencode/kexec-kernel-4.14-build ARCH=x86
```

### User-space helper
Enter the `user` directory and build the helper as follows:
```bash
make
```
This will build `redir.so` that acts as an `LD_PRELOAD` interposer for Kexec
syscalls, allowing the use of unpatched `kexec-tools`.

## Usage
Make sure you have built the module and user-space helper. Also check whether you
have installed `kexec-tools`. Then, you can use `kexec-tools` as follows:

```bash
LD_PRELOAD=/root/redir.so kexec -l /boot/vmlinuz --reuse-cmdline
LD_PRELOAD=/root/redir.so kexec -e
```

## License
The code is released under the GPLv2 license. See [COPYING.txt](/COPYING.txt).
