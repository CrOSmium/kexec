BOARDNAME_BUILD=octopus
KERNEL_VERSION_SHORT_DASHED=4_14

CROS_SDK_SCRIPT="$(
  cat <<EOF
BOARDNAME_BUILD=$(printf '%q' "$BOARDNAME_BUILD")
KERNEL_VERSION_SHORT_DASHED=$(printf '%q' "$KERNEL_VERSION_SHORT_DASHED")
EOF
  cat <<'EOF'
set -euo pipefail

KERNEL_PN="chromeos-kernel-$KERNEL_VERSION_SHORT_DASHED"
SOURCE_ROOT="/mnt/host/source/src"
KERNEL_SRC="$SOURCE_ROOT/third_party/kernel/v${KERNEL_VERSION_SHORT_DASHED/_/.}"
KERNEL_BUILD="/mnt/host/source/kexec-kern"
KERNELCONF_CUSTOM="/mnt/host/source/kernelconf-board"

rm -rf "$KERNEL_BUILD"
mkdir -p "$KERNEL_BUILD"

if command -v "portageq-$BOARDNAME_BUILD" >/dev/null 2>&1; then
  KERNELCONF_BOARD="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_SPLITCONFIG)"
  KERNEL_ARCH="$(portageq-"$BOARDNAME_BUILD" envvar CHROMEOS_KERNEL_ARCH)"
else
  KERNELCONF_BOARD="$("$KERNELCONF_CUSTOM" "$BOARDNAME_BUILD" "$SOURCE_ROOT")"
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

if [ -d chromeos/config/chromeos ]; then
  export CHROMEOS_KERNEL_FAMILY="${CHROMEOS_KERNEL_FAMILY:-chromeos}"
fi

./chromeos/scripts/prepareconfig "$KERNELCONF_BOARD" "$KERNEL_BUILD/.config"
make O="$KERNEL_BUILD" ARCH="$ARCH" olddefconfig

echo "KERNELCONF_BOARD=$KERNELCONF_BOARD"
echo "ARCH=$ARCH"
echo "CONFIG=$KERNEL_BUILD/.config"
EOF
)"

cp ~/kexec/tools/kernelconf-board ~/chromiumos/kernelconf-board
chmod +x ~/chromiumos/kernelconf-board

if cros_sdk --help 2>&1 | grep -q -- '--skip-chroot-upgrade'; then
  printf '%s\n' "$CROS_SDK_SCRIPT" | cros_sdk --skip-chroot-upgrade -- bash -s
else
  printf '%s\n' "$CROS_SDK_SCRIPT" | SKIP_UPDATE_CHROOT=1 cros_sdk -- bash -s
fi