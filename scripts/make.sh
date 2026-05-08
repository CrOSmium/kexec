# made by appleflyer
# i know the script is really shit but this is good enough until i have time to refactor it
set -euo pipefail #due to my shit code, i need this

. ./patch_cgroups.sh
. ./min_cros_chroot.sh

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
MANIFEST_BRANCH="factory-octopus-11512.B"
DATE_KERN="2021-05-14 03:38:12 -0700"

BOARDNAME_BUILD=octopus
KERNEL_VERSION_SHORT_DASHED=4_14
KERNEL_VER_SHORT=4.14
KERNEL_VERSION=4.14.91-18023-g2ab161c540baf
# user mod end here

# second stage module usage
KERNEL_SRC="$CHROMIUMOS_DIR/src/third_party/kernel/v$KERNEL_VER_SHORT"
KERNEL_BUILD_TMP=/tmp/kexec-kern

# first stage header usage
KERNEL_BUILD_DIR="$CHROMIUMOS_DIR/kexec-kern"
CHROOT_KERNEL_BUILD_DIR="/mnt/host/source/kexec-kern"

# kexec tools
KEXEC_KERNELCONF_PATH="$KEXEC_DIR/tools/kernelconf-board"
HOSTCC_PATH="$KEXEC_DIR/tools/gcc-ovrd"

# start script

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

#patch_cros_sdk_cgroups "$CHROMIUMOS_DIR/chromite/lib/cgroups.py"

# cros_sdk start
CROS_SDK_SCRIPT="$(
  cat <<EOF
set -euo pipefail
BOARDNAME_BUILD=$(printf '%q' "$BOARDNAME_BUILD")
KERNEL_VERSION_SHORT_DASHED=$(printf '%q' "$KERNEL_VERSION_SHORT_DASHED")
CHROOT_KERNEL_BUILD_DIR=$(printf '%q' "$CHROOT_KERNEL_BUILD_DIR")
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

"$KERNEL_SRC/scripts/config" --file "$KERNEL_BUILD_TMP/.config" \
  --disable SECURITY_SELINUX \
  --disable SECURITY_SELINUX_BOOTPARAM \
  --disable SECURITY_SELINUX_DISABLE \
  --disable SECURITY_SELINUX_DEVELOP \
  --disable SECURITY_SELINUX_AVC_STATS \
  --set-str DEFAULT_SECURITY ""

make -C "$KERNEL_SRC" O="$KERNEL_BUILD_TMP" ARCH=x86 HOSTCC="$HOSTCC_PATH" olddefconfig
make -C "$KERNEL_SRC" O="$KERNEL_BUILD_TMP" ARCH=x86 HOSTCC="$HOSTCC_PATH" scripts modules_prepare

make -C ~/kexec/kernel clean \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD_TMP" \
  ARCH=x86 \
  HOSTCC="$HOSTCC_PATH" \
  KERNEL_COMPAT="$KERNEL_VER_SHORT" \
  KERNEL_VERSION="$KERNEL_VERSION"

make -C ~/kexec/kernel \
  KERNEL_SRC="$KERNEL_SRC" \
  KERNEL_BUILD="$KERNEL_BUILD_TMP" \
  ARCH=x86 \
  HOSTCC="$HOSTCC_PATH" \
  KERNEL_COMPAT="$KERNEL_VER_SHORT" \
  KERNEL_VERSION="$KERNEL_VERSION"

# debug, to delete
strings ~/kexec/kernel/kexec_mod.ko | grep '^vermagic='

# remember to unmount and delete
min_cros_unmount_chroot "$CHROMIUMOS_DIR"
