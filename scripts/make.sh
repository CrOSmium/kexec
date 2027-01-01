#!/bin/bash

# made by appleflyer
# i know the script is really shit but this is good enough until i have time to refactor it
set -euo pipefail #due to my shit code, i need this
# set -x
. ./patch_cgroups.sh
. ./min_cros_chroot.sh

SKIP_CLONE=0
for arg in "$@"; do
  case "$arg" in
    --skip-clone) SKIP_CLONE=1 ;;
  esac
done

# user mod here
CHROMIUMOS_DIR="$1"
KEXEC_DIR="$2"
MANIFEST_BRANCH="$3"
DATE_KERN="$4"

BOARDNAME_BUILD="$5"
KERNEL_VER_SHORT="$6"
KERNEL_VERSION="$7"

KERNEL_VERSION_SHORT_DASHED="${KERNEL_VER_SHORT//./_}"
KERNEL_PN="chromeos-kernel-$KERNEL_VERSION_SHORT_DASHED"
# user mod end here

cleanup_chroot_mounts() {
  local status=$?

  if [ -n "${PATCHED_CLASSMAP_FILE:-}" ] && [ -n "${PATCHED_CLASSMAP_BACKUP:-}" ] && [ -f "$PATCHED_CLASSMAP_BACKUP" ]; then
    cp "$PATCHED_CLASSMAP_BACKUP" "$PATCHED_CLASSMAP_FILE" || true
    rm -f "$PATCHED_CLASSMAP_BACKUP" || true
  fi
  min_cros_unmount_chroot "$CHROMIUMOS_DIR" || true
  exit "$status"
}
trap cleanup_chroot_mounts EXIT

# second stage module usage
KERNEL_SRC="$CHROMIUMOS_DIR/src/third_party/kernel/v$KERNEL_VER_SHORT"
KERNEL_SRC_BUILD="$KERNEL_SRC"
KERNEL_BUILD_DIR="$CHROMIUMOS_DIR/out/build/$BOARDNAME_BUILD/var/cache/portage/sys-kernel/$KERNEL_PN"
WORKON_SRCROOT=""
PATCHED_CLASSMAP_FILE=""
PATCHED_CLASSMAP_BACKUP=""

case "$KERNEL_VER_SHORT" in
  3.18) KERNEL_COMPAT=3.18 ;;
  4.*) KERNEL_COMPAT=4.x ;;
  5.4) KERNEL_COMPAT=5.4 ;;
  5.15) KERNEL_COMPAT=5.15 ;;
  6.1) KERNEL_COMPAT=6.1 ;;
  6.*) KERNEL_COMPAT=6.1 ;;
  *)
    echo "unsupported KERNEL_VER_SHORT=$KERNEL_VER_SHORT" >&2
    exit 1
    ;;
esac

# kernel build tools
HOSTCC_PATH="$KEXEC_DIR/tools/gcc-ovrd"
PIN_MANIFEST_SCRIPT="$KEXEC_DIR/scripts/pin_manifest_by_date.py"
PINNED_MANIFEST_DIR="$KEXEC_DIR/generated-manifests"
PINNED_MANIFEST_NAME="kexec-pinned.xml"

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

prepare_compat_workon_srcroot() {
  local src=${1:?source dir required}
  local dst=${2:?destination dir required}
  local src_head dst_head

  src_head=$(git -C "$src" rev-parse HEAD)
  if [ -d "$dst/.git" ]; then
    dst_head=$(git -C "$dst" rev-parse HEAD 2>/dev/null || true)
    [ "$dst_head" = "$src_head" ] && return 0
    rm -rf "$dst"
  fi

  mkdir -p "$(dirname "$dst")"
  git clone --no-local "$src" "$dst"
}

patch_old_selinux_host_headers() {
  local kernel_src=${1:?kernel source dir required}
  local classmap="$kernel_src/security/selinux/include/classmap.h"

  [ -f "$classmap" ] || return 0
  grep -Eq '^#if PF_MAX > [0-9]+$' "$classmap" || return 0

  PATCHED_CLASSMAP_FILE="$classmap"
  PATCHED_CLASSMAP_BACKUP=$(mktemp)
  cp "$classmap" "$PATCHED_CLASSMAP_BACKUP"
  perl -0pi -e 's/^#if PF_MAX > [0-9]+$/#if PF_MAX > 999/mg' "$classmap"
}

kernel_src_needs_compat_workon() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local kernel_src=${2:?kernel source dir required}
  local chroot_kernel_src

  [ -e "$kernel_src/.git" ] || return 1
  [ -d "$kernel_src/.git" ] || return 0

  chroot_kernel_src=${kernel_src/#$chromiumos_dir/\/mnt\/host\/source}
  ! min_cros_run_script "$chromiumos_dir" \
    "git --git-dir=$(printf '%q' "$chroot_kernel_src/.git") rev-parse HEAD >/dev/null" \
    >/dev/null 2>&1
}

ensure_board_overlay_exists() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local board=${2:?board required}

  if [ -d "$chromiumos_dir/src/overlays/overlay-$board" ] || \
     [ -d "$chromiumos_dir/src/private-overlays/overlay-$board" ]; then
    return 0
  fi

  echo "board overlay not found for $board" >&2
  echo "looked for:" >&2
  echo "  $chromiumos_dir/src/overlays/overlay-$board" >&2
  echo "  $chromiumos_dir/src/private-overlays/overlay-$board" >&2
  echo "This board is not buildable from the synced public manifest/overlays." >&2
  exit 1
}

reset_chromiumos_dir_for_clone() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chromiumos_real chroot_real remaining_mount

  [ -d "$chromiumos_dir" ] || return 0
  [ -n "$(find "$chromiumos_dir" -mindepth 1 -maxdepth 1 -print -quit)" ] || return 0

  chromiumos_real=$(readlink -m "$chromiumos_dir")
  case "$chromiumos_real" in
    /|"$HOME"|"$HOME/"|/home|/home/*/|/tmp|/tmp/)
      echo "refusing to remove unsafe CHROMIUMOS_DIR=$chromiumos_dir" >&2
      exit 1
      ;;
  esac

  chroot_real=$(readlink -m "$chromiumos_dir/chroot")
  echo "resetting existing ChromiumOS checkout at $chromiumos_dir"
  min_cros_unmount_chroot "$chromiumos_dir" || true

  if [ ! -r /proc/self/mountinfo ]; then
    echo "refusing to remove $chromiumos_dir: cannot inspect /proc/self/mountinfo" >&2
    exit 1
  fi

  remaining_mount=$(awk -v path="$chroot_real" '
    {
      target = $5
      gsub(/\\040/, " ", target)
      if (target == path || index(target, path "/") == 1) { print target; exit }
    }
  ' /proc/self/mountinfo)
  if [ -n "$remaining_mount" ]; then
    echo "refusing to remove $chromiumos_dir: chroot mounts remain" >&2
    awk -v path="$chroot_real" '
      {
        target = $5
        gsub(/\\040/, " ", target)
        if (target == path || index(target, path "/") == 1) print target
      }
    ' /proc/self/mountinfo >&2
    exit 1
  fi

  sudo rm -rf --one-file-system "$chromiumos_dir"
}

# start script

if [ "$SKIP_CLONE" != 1 ]; then
  export DEPOT_TOOLS_UPDATE=0
  reset_chromiumos_dir_for_clone "$CHROMIUMOS_DIR"
  rm -rf /tmp/depot_tools_rolledback || true
  git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git /tmp/depot_tools_rolledback
  cd /tmp/depot_tools_rolledback
  #git checkout $(git rev-list -n 1 --before="$DATE_KERN" HEAD)
  export PATH=/tmp/depot_tools_rolledback:$PATH

  mkdir -p "$CHROMIUMOS_DIR" "$PINNED_MANIFEST_DIR"
  PINNED_MANIFEST_PATH="$PINNED_MANIFEST_DIR/${MANIFEST_BRANCH}-$(printf '%s' "$DATE_KERN" | sha1sum | cut -d' ' -f1).xml"
  "$PIN_MANIFEST_SCRIPT" \
    --branch "$MANIFEST_BRANCH" \
    --date "$DATE_KERN" \
    --output "$PINNED_MANIFEST_PATH" \
    --jobs "$(nproc)"

  cd "$CHROMIUMOS_DIR"
  repo init \
    -u https://chromium.googlesource.com/chromiumos/manifest/ \
    -b "$MANIFEST_BRANCH" \
    --manifest-depth=1 \
    --depth=1 \
    --no-tags
  cp "$PINNED_MANIFEST_PATH" ".repo/manifests/$PINNED_MANIFEST_NAME"
  repo init \
    -u https://chromium.googlesource.com/chromiumos/manifest/ \
    -b "$MANIFEST_BRANCH" \
    -m "$PINNED_MANIFEST_NAME" \
    --manifest-depth=1 \
    --depth=1 \
    --no-tags
  repo sync -j"$(nproc)" -c --no-clone-bundle --no-tags

  patch_cros_sdk_cgroups "$CHROMIUMOS_DIR/chromite/lib/cgroups.py"
fi

ensure_board_overlay_exists "$CHROMIUMOS_DIR" "$BOARDNAME_BUILD"

if kernel_src_needs_compat_workon "$CHROMIUMOS_DIR" "$KERNEL_SRC"; then
  WORKON_SRCROOT="$CHROMIUMOS_DIR/kexec-workon-src"
  prepare_compat_workon_srcroot \
    "$KERNEL_SRC" \
    "$WORKON_SRCROOT/src/third_party/kernel/v$KERNEL_VER_SHORT"
  KERNEL_SRC_BUILD="$WORKON_SRCROOT/src/third_party/kernel/v$KERNEL_VER_SHORT"
fi

# cros_sdk start
CROS_SDK_SCRIPT="$(
  cat <<EOF
set -euo pipefail
BOARDNAME_BUILD=$(printf '%q' "$BOARDNAME_BUILD")
KERNEL_VERSION_SHORT_DASHED=$(printf '%q' "$KERNEL_VERSION_SHORT_DASHED")
CHROOT_CROS_WORKON_SRCROOT=$(printf '%q' "${WORKON_SRCROOT/#$CHROMIUMOS_DIR/\/mnt\/host\/source}")
EOF
  cat <<'EOF'
KERNEL_PN="chromeos-kernel-$KERNEL_VERSION_SHORT_DASHED"
SOURCE_ROOT="/mnt/host/source/src" # hardcoded in the chroot

setup_board_args=(
  --board="$BOARDNAME_BUILD"
  --skip_chroot_upgrade
  --skip_toolchain_update
  --skip_board_pkg_init
  --quiet
)
setup_board "${setup_board_args[@]}"

CHOST="$(portageq-"$BOARDNAME_BUILD" envvar CHOST || true)"
ensure_tool_wrapper() {
  local dst=${1:?destination tool required}
  local src=${2:?source tool required}
  local src_path

  command -v "$dst" >/dev/null 2>&1 && return 0
  src_path="$(command -v "$src" || true)"
  [ -n "$src_path" ] || return 0
  sudo ln -sfn "$src_path" "/usr/local/bin/$dst"
}

if [ -n "$CHOST" ]; then
  ensure_tool_wrapper "$CHOST-clang" clang
  ensure_tool_wrapper "$CHOST-clang++" clang++
  ensure_tool_wrapper "$CHOST-gcc" gcc
  ensure_tool_wrapper "$CHOST-g++" g++
  ensure_tool_wrapper "$CHOST-ld" ld.lld
  ensure_tool_wrapper "$CHOST-ld.lld" ld.lld
  ensure_tool_wrapper "$CHOST-ar" llvm-ar
  ensure_tool_wrapper "$CHOST-nm" llvm-nm
  ensure_tool_wrapper "$CHOST-objcopy" llvm-objcopy
  ensure_tool_wrapper "$CHOST-objdump" llvm-objdump
  ensure_tool_wrapper "$CHOST-strip" llvm-strip
fi

kernel_dir="$SOURCE_ROOT/third_party/chromiumos-overlay/sys-kernel/$KERNEL_PN"
kernel_ebuild="$kernel_dir/$KERNEL_PN-9999.ebuild"
if [ -z "$kernel_ebuild" ]; then
  echo "failed to find ebuild for $KERNEL_PN" >&2
  exit 1
fi
if [ ! -f "$kernel_ebuild" ]; then
  echo "failed to find 9999 ebuild for $KERNEL_PN at $kernel_ebuild" >&2
  exit 1
fi

ebuild_env=(env USE="${USE:-} -kernel_afdo -kern_arm_afdo")
[ -z "$CHROOT_CROS_WORKON_SRCROOT" ] || ebuild_env+=(CROS_WORKON_SRCROOT="$CHROOT_CROS_WORKON_SRCROOT")
"${ebuild_env[@]}" ebuild-"$BOARDNAME_BUILD" "$kernel_ebuild" clean configure

KERNELCONF_BOARD="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_SPLITCONFIG || true)"
KERNEL_ARCH="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_ARCH || true)"
[ -n "$KERNELCONF_BOARD" ] || echo "warning: CHROMEOS_KERNEL_SPLITCONFIG is empty" >&2
[ -n "$KERNEL_ARCH" ] || KERNEL_ARCH=x86_64
case "$KERNEL_ARCH" in
  x86_64|i386|x86) ARCH=x86 ;;
  arm64) ARCH=arm64 ;;
  *) ARCH="$KERNEL_ARCH" ;;
esac

echo "KERNELCONF_BOARD=$KERNELCONF_BOARD"
echo "ARCH=$ARCH"
echo "CONFIG=/build/$BOARDNAME_BUILD/var/cache/portage/sys-kernel/$KERNEL_PN/.config"
EOF
)"

cd "$CHROMIUMOS_DIR"
rm -f "$KEXEC_DIR/kernel/kexec_mod.ko"

# chroot change compat
min_cros_run_script "$CHROMIUMOS_DIR" "$CROS_SDK_SCRIPT"
echo "chroot configure completed for $BOARDNAME_BUILD $KERNEL_VERSION"

# build the module
if [ ! -f "$KERNEL_BUILD_DIR/.config" ]; then
  echo "missing ebuild-generated kernel config: $KERNEL_BUILD_DIR/.config" >&2
  exit 1
fi
sudo chown -R "$(id -u):$(id -g)" "$KERNEL_BUILD_DIR"

KERNEL_MAKE_CC="$HOSTCC_PATH"
KERNEL_MAKE_HOSTCC="$HOSTCC_PATH"
if [ "$("$KERNEL_SRC_BUILD/scripts/config" --file "$KERNEL_BUILD_DIR/.config" -s CC_IS_CLANG || true)" = y ]; then
  KERNEL_MAKE_CC=clang
  KERNEL_MAKE_HOSTCC=gcc
fi

if [ "$KERNEL_COMPAT" = 3.18 ]; then
  add_old_gcc_header_compat "$KERNEL_BUILD_DIR"
fi
patch_old_selinux_host_headers "$KERNEL_SRC_BUILD"

KERNEL_MAKE_HOSTCFLAGS="-Wno-error=use-after-free -Wno-error=redundant-decls"
KERNEL_MAKE_KCFLAGS="-Wno-error=attributes"
KERNEL_MAKE_ARGS=(-C "$KERNEL_SRC_BUILD" O="$KERNEL_BUILD_DIR" ARCH=x86 HOSTCC="$KERNEL_MAKE_HOSTCC" CC="$KERNEL_MAKE_CC" HOSTCFLAGS="$KERNEL_MAKE_HOSTCFLAGS" KCFLAGS="$KERNEL_MAKE_KCFLAGS" WERROR=0)

make "${KERNEL_MAKE_ARGS[@]}" olddefconfig
make "${KERNEL_MAKE_ARGS[@]}" scripts modules_prepare

MODULE_MAKE_ARGS=(
  KERNEL_SRC="$KERNEL_SRC_BUILD"
  KERNEL_BUILD="$KERNEL_BUILD_DIR"
  ARCH=x86
  HOSTCC="$KERNEL_MAKE_HOSTCC"
  CC="$KERNEL_MAKE_CC"
  KERNEL_COMPAT="$KERNEL_COMPAT"
  KERNEL_VERSION="$KERNEL_VERSION"
)

make -C $KEXEC_DIR/kernel clean "${MODULE_MAKE_ARGS[@]}"
make -C $KEXEC_DIR/kernel "${MODULE_MAKE_ARGS[@]}"

# debug, to delete
built_vermagic=$(strings "$KEXEC_DIR/kernel/kexec_mod.ko" | grep '^vermagic=' || true)
echo "$built_vermagic"
case "$built_vermagic" in
  *"$KERNEL_VERSION"*) ;;
  *)
    echo "built module vermagic does not match requested kernel version $KERNEL_VERSION" >&2
    exit 1
    ;;
esac

# remember to unmount and delete
min_cros_unmount_chroot "$CHROMIUMOS_DIR"

exit 0
