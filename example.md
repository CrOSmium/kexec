```bash
# tested on 4.14.91-18023-g2ab161c540baf build.
KERNEL_SRC=~/chromiumos/src/third_party/kernel/v4.14
KERNEL_BUILD=/tmp/kexec-kern
HOSTCC=~/kexec/tools/gcc-ovrd
KERNEL_VER_SHORT=4.14
KERNEL_COMPAT=4.x
KERNEL_VERSION=4.14.91-18023-g2ab161c540baf
KERNELCONF_BOARD=chromeos-intel-pineview 

rm -rf "$KERNEL_BUILD"
mkdir -p "$KERNEL_BUILD"

cd "$KERNEL_SRC"

./chromeos/scripts/prepareconfig "$KERNELCONF_BOARD" "$KERNEL_BUILD/.config"

scripts/config --file "$KERNEL_BUILD/.config" \
    --disable SECURITY_SELINUX \
    --disable SECURITY_SELINUX_BOOTPARAM \
    --disable SECURITY_SELINUX_DISABLE \
    --disable SECURITY_SELINUX_DEVELOP \
    --disable SECURITY_SELINUX_AVC_STATS \
    --set-str DEFAULT_SECURITY ""

make O="$KERNEL_BUILD" ARCH=x86 HOSTCC="$HOSTCC" olddefconfig

make O="$KERNEL_BUILD" ARCH=x86 HOSTCC="$HOSTCC" scripts modules_prepare

make -C ~/kexec/kernel clean \
    KERNEL_SRC="$KERNEL_SRC" \
    KERNEL_BUILD="$KERNEL_BUILD" \
    ARCH=x86 \
    HOSTCC="$HOSTCC" \
    KERNEL_COMPAT="$KERNEL_COMPAT" \
    KERNEL_VERSION="$KERNEL_VERSION"

make -C ~/kexec/kernel \
    KERNEL_SRC="$KERNEL_SRC" \
    KERNEL_BUILD="$KERNEL_BUILD" \
    ARCH=x86 \
    HOSTCC="$HOSTCC" \
    KERNEL_COMPAT="$KERNEL_COMPAT" \
    KERNEL_VERSION="$KERNEL_VERSION"
```
