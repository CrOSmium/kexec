# made by appleflyer
# i know the script is really shit but this is good enough until i have time to refactor it
set -euo pipefail #due to my shit code, i need this

. ./patch_cgroups.sh
. ./min_cros_chroot.sh

SKIP_CLONE=0
for arg in "$@"; do
  case "$arg" in
    --skip-clone) SKIP_CLONE=1 ;;
    *)
      echo "unknown argument: $arg" >&2
      echo "usage: $0 [--skip-clone]" >&2
      exit 1
      ;;
  esac
done

    # "octopus": {
    #     "branch": "factory-octopus-11512.B-chromeos-4.14",
    #     "commit": "2ab161c540baf60bfd8a175b1fae64f3cea4b2e8",
    #     "date": "2021-05-14 03:38:12 -0700",
    #     "kernel_version": "4.14",
    #     "manifest_branch": "factory-octopus-11512.B",
    #     "verstring": "4.14.91-18023-g2ab161c540baf"
    # },

# user mod here
CHROMIUMOS_DIR=~/chromiumos
KEXEC_DIR=~/kexec
MANIFEST_BRANCH="factory-nissa-15199.B"
DATE_KERN="2022-12-20 21:24:13 -0800"

BOARDNAME_BUILD=nissa
KERNEL_VER_SHORT=5.15
KERNEL_VERSION_SHORT_DASHED="${KERNEL_VER_SHORT//./_}"
KERNEL_VERSION=5.15.74-14076-g631ce1c040cc
# user mod end here

# second stage module usage
KERNEL_SRC="$CHROMIUMOS_DIR/src/third_party/kernel/v$KERNEL_VER_SHORT"
KERNEL_BUILD_TMP=/tmp/kexec-kern

case "$KERNEL_VER_SHORT" in
  3.18) KERNEL_COMPAT=3.18 ;;
  4.*) KERNEL_COMPAT=4.x ;;
  5.15) KERNEL_COMPAT=5.15 ;;
  *)
    echo "unsupported KERNEL_VER_SHORT=$KERNEL_VER_SHORT" >&2
    exit 1
    ;;
esac

# first stage header usage
KERNEL_BUILD_DIR="$CHROMIUMOS_DIR/kexec-kern"
CHROOT_KERNEL_BUILD_DIR="/mnt/host/source/kexec-kern"

# kexec tools
KEXEC_KERNELCONF_PATH="$KEXEC_DIR/tools/kernelconf-board"
HOSTCC_PATH="$KEXEC_DIR/tools/gcc-ovrd"

add_old_gcc_header_compat() {
  local build_dir=${1:?build dir required}
  local gcc_major

  gcc_major=$(gcc -dumpversion | cut -d. -f1)
  [ "$gcc_major" -le 5 ] && return 0

  mkdir -p "$build_dir/include/linux"
  printf '%s\n' \
    '#ifndef __LINUX_COMPILER_H' \
    '#error "Please do not include <linux/compiler-gcc.h> directly, include <linux/compiler.h> instead."' \
    '#endif' \
    '#include <linux/compiler-gcc5.h>' \
    > "$build_dir/include/linux/compiler-gcc$gcc_major.h"
}

# start script

if [ "$SKIP_CLONE" != 1 ]; then
  export DEPOT_TOOLS_UPDATE=0
  rm -rf /tmp/depot_tools_rolledback || true
  git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git /tmp/depot_tools_rolledback
  cd /tmp/depot_tools_rolledback
  #git checkout $(git rev-list -n 1 --before="$DATE_KERN" HEAD)
  export PATH=/tmp/depot_tools_rolledback:$PATH

  rm -rf $CHROMIUMOS_DIR || true
  mkdir -p $CHROMIUMOS_DIR
  cd $CHROMIUMOS_DIR
  repo init -u https://chromium.googlesource.com/chromiumos/manifest/ -b $MANIFEST_BRANCH
  repo sync -j$(nproc) -c

  export DATE_KERN
  repo forall -c 'git checkout $(git rev-list -n 1 --before="$DATE_KERN" HEAD)'

  patch_cros_sdk_cgroups "$CHROMIUMOS_DIR/chromite/lib/cgroups.py"
fi

# cros_sdk start
CROS_SDK_SCRIPT="$(
  cat <<EOF
set -euo pipefail
BOARDNAME_BUILD=$(printf '%q' "$BOARDNAME_BUILD")
KERNEL_VERSION_SHORT_DASHED=$(printf '%q' "$KERNEL_VERSION_SHORT_DASHED")
CHROOT_KERNEL_BUILD_DIR=$(printf '%q' "$CHROOT_KERNEL_BUILD_DIR")
KERNELCONF_BOARD_OVERRIDE=$(printf '%q' "$KERNELCONF_BOARD")
EOF
  cat <<'EOF'
KERNEL_PN="chromeos-kernel-$KERNEL_VERSION_SHORT_DASHED"
SOURCE_ROOT="/mnt/host/source/src" # hardcoded in the chroot
CHROOT_KERNELCONF_CUSTOM_BINARY_PATH="/mnt/host/source/kernelconf-board"
KERNEL_SRC="$SOURCE_ROOT/third_party/kernel/v${KERNEL_VERSION_SHORT_DASHED/_/.}" # hardcoded in the chroot

rm -rf "$CHROOT_KERNEL_BUILD_DIR"
mkdir -p "$CHROOT_KERNEL_BUILD_DIR"

if command -v "portageq-$BOARDNAME_BUILD" >/dev/null 2>&1; then
  KERNELCONF_BOARD="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_SPLITCONFIG)"
  KERNEL_ARCH="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_ARCH)"
else
  KERNELCONF_BOARD="$("$CHROOT_KERNELCONF_CUSTOM_BINARY_PATH" "$BOARDNAME_BUILD" "$SOURCE_ROOT")"
  KERNEL_ARCH=""
fi

if [ -z "$KERNELCONF_BOARD" ]; then
  echo "failed to resolve KERNELCONF_BOARD" >&2
  exit 1
fi

if [ -z "$KERNEL_ARCH" ]; then
  case "$KERNELCONF_BOARD" in
    *arm64*|*mediatek*|*qualcomm*|*rockchip64*) ARCH=arm64 ;;
    *) ARCH=x86 ;;
  esac
else
  case "$KERNEL_ARCH" in
    x86_64|i386|x86) ARCH=x86 ;;
    arm64) ARCH=arm64 ;;
    *) ARCH="$KERNEL_ARCH" ;;
  esac
fi

cd "$KERNEL_SRC"

if [ -d chromeos/config ]; then
  CHROMEOS_KERNEL_FAMILY_DETECTED=""

  for family_dir in chromeos/config/*; do
    [ -d "$family_dir" ] || continue
    family="${family_dir##*/}"
    if find "$family_dir" -type f -name "$KERNELCONF_BOARD*" -print -quit | grep -q .; then
      CHROMEOS_KERNEL_FAMILY_DETECTED="$family"
      break
    fi
  done

  if [ -n "$CHROMEOS_KERNEL_FAMILY_DETECTED" ]; then
    export CHROMEOS_KERNEL_FAMILY="$CHROMEOS_KERNEL_FAMILY_DETECTED"
  elif [ -d chromeos/config/chromeos ]; then
    export CHROMEOS_KERNEL_FAMILY=chromeos
  fi
fi

./chromeos/scripts/prepareconfig "$KERNELCONF_BOARD" "$CHROOT_KERNEL_BUILD_DIR/.config"
make O="$CHROOT_KERNEL_BUILD_DIR" ARCH="$ARCH" olddefconfig

echo "KERNELCONF_BOARD=$KERNELCONF_BOARD"
echo "ARCH=$ARCH"
echo "CONFIG=$CHROOT_KERNEL_BUILD_DIR/.config"
EOF
)"

cp "$KEXEC_KERNELCONF_PATH" "$CHROMIUMOS_DIR/kernelconf-board"
chmod +x "$CHROMIUMOS_DIR/kernelconf-board"

cd "$CHROMIUMOS_DIR"

# chroot change compat
min_cros_run_script "$CHROMIUMOS_DIR" "$CROS_SDK_SCRIPT"

# build the module
rm -rf "$KERNEL_BUILD_TMP"
mkdir -p "$KERNEL_BUILD_TMP"

cp "$KERNEL_BUILD_DIR/.config" "$KERNEL_BUILD_TMP/.config"

if [ "$KERNEL_COMPAT" = 3.18 ]; then
  add_old_gcc_header_compat "$KERNEL_BUILD_TMP"
fi

"$KERNEL_SRC/scripts/config" --file "$KERNEL_BUILD_TMP/.config" \
  --disable SECURITY_SELINUX \
  --disable SECURITY_SELINUX_BOOTPARAM \
  --disable SECURITY_SELINUX_DISABLE \
  --disable SECURITY_SELINUX_DEVELOP \
  --disable SECURITY_SELINUX_AVC_STATS \
  --set-str DEFAULT_SECURITY ""

make -C "$KERNEL_SRC" O="$KERNEL_BUILD_TMP" ARCH=x86 HOSTCC="$HOSTCC_PATH" olddefconfig
make -C "$KERNEL_SRC" O="$KERNEL_BUILD_TMP" ARCH=x86 HOSTCC="$HOSTCC_PATH" CC="$HOSTCC_PATH" scripts modules_prepare

make -C ~/kexec/kernel clean \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD_TMP" \
  ARCH=x86 \
  HOSTCC="$HOSTCC_PATH" \
  CC="$HOSTCC_PATH" \
  KERNEL_COMPAT="$KERNEL_COMPAT" \
  KERNEL_VERSION="$KERNEL_VERSION"

make -C ~/kexec/kernel \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD_TMP" \
  ARCH=x86 \
  HOSTCC="$HOSTCC_PATH" \
  CC="$HOSTCC_PATH" \
  KERNEL_COMPAT="$KERNEL_COMPAT" \
  KERNEL_VERSION="$KERNEL_VERSION"

# debug, to delete
strings ~/kexec/kernel/kexec_mod.ko | grep '^vermagic='

# remember to unmount and delete
min_cros_unmount_chroot "$CHROMIUMOS_DIR"
