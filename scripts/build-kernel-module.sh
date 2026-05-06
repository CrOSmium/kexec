KERNEL_VER_SHORT_DASHED=4_14
KERNEL_VER_SHORT=4.14
KERNEL_VERSION=4.14.91-18023-g2ab161c540baf
BOARDNAME_BUILD=octopus

KERNEL_SRC=~/chromiumos/src/third_party/kernel/v$KERNEL_VER_SHORT
KERNEL_BUILD=/tmp/kexec-kern
HOSTCC=~/kexec/tools/gcc-ovrd

rm -rf "$KERNEL_BUILD"
mkdir -p "$KERNEL_BUILD"

cp ~/chromiumos/kexec-kern/.config "$KERNEL_BUILD/.config"

"$KERNEL_SRC/scripts/config" --file "$KERNEL_BUILD/.config" \
  --disable SECURITY_SELINUX \
  --disable SECURITY_SELINUX_BOOTPARAM \
  --disable SECURITY_SELINUX_DISABLE \
  --disable SECURITY_SELINUX_DEVELOP \
  --disable SECURITY_SELINUX_AVC_STATS \
  --set-str DEFAULT_SECURITY ""

make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=x86 HOSTCC="$HOSTCC" olddefconfig
make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=x86 HOSTCC="$HOSTCC" scripts modules_prepare

make -C ~/kexec/kernel clean \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD" \
  ARCH=x86 \
  HOSTCC="$HOSTCC" \
  KERNEL_COMPAT="$KERNEL_VER_SHORT" \
  KERNEL_VERSION="$KERNEL_VERSION"

make -C ~/kexec/kernel \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD" \
  ARCH=x86 \
  HOSTCC="$HOSTCC" \
  KERNEL_COMPAT="$KERNEL_VER_SHORT" \
  KERNEL_VERSION="$KERNEL_VERSION"

strings ~/kexec/kernel/kexec_mod.ko | grep '^vermagic='