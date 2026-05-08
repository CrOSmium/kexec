#!/usr/bin/env bash

# Minimal ChromeOS SDK chroot helpers. These intentionally avoid cros_sdk's
# make_chroot.sh update_chroot path and only unpack/mount enough to run simple
# SDK commands.

min_cros_sdk_version() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local conf

  for conf in \
    "$chromiumos_dir/src/third_party/chromiumos-overlay/chromeos/binhost/host/sdk_version.conf" \
    "$chromiumos_dir/src/third_party/chromiumos-overlay/chromeos/config/sdk_version.conf" \
    "$chromiumos_dir/src/third_party/chromiumos-overlay/chromeos/config/chromeos_version.sh"; do
    if [ -f "$conf" ]; then
      # shellcheck disable=SC1090
      . "$conf"
      if [ -n "${SDK_LATEST_VERSION:-}" ]; then
        printf '%s\n' "$SDK_LATEST_VERSION"
        return 0
      fi
    fi
  done

  echo "failed to determine SDK_LATEST_VERSION" >&2
  return 1
}

min_cros_sdk_bucket() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local conf

  for conf in \
    "$chromiumos_dir/src/third_party/chromiumos-overlay/chromeos/binhost/host/sdk_version.conf" \
    "$chromiumos_dir/src/third_party/chromiumos-overlay/chromeos/config/sdk_version.conf"; do
    if [ -f "$conf" ]; then
      # shellcheck disable=SC1090
      . "$conf"
      if [ -n "${SDK_BUCKET:-}" ]; then
        printf '%s\n' "$SDK_BUCKET"
        return 0
      fi
    fi
  done

  printf '%s\n' chromiumos-sdk
}

min_cros_chroot_version() {
  local chromiumos_dir=${1:?chromiumos dir required}

  ls "$chromiumos_dir/src/scripts/chroot_version_hooks.d" | \
    sed -n 's/^\([0-9][0-9]*\).*/\1/p' | \
    sort -n | \
    tail -1
}

min_cros_fetch_sdk() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local sdk_version=${2:-$(min_cros_sdk_version "$chromiumos_dir")}
  local sdk_dir="$chromiumos_dir/.cache/sdks"
  local bucket tarball ext

  mkdir -p "$sdk_dir"
  bucket=$(min_cros_sdk_bucket "$chromiumos_dir")

  for tarball in \
    "$sdk_dir/cros-sdk-$sdk_version.tar.zst" \
    "$sdk_dir/cros-sdk-$sdk_version.tar.xz"; do
    if [ -s "$tarball" ]; then
      printf '%s\n' "$tarball"
      return 0
    fi
  done

  for ext in tar.zst tar.xz; do
    tarball="$sdk_dir/cros-sdk-$sdk_version.$ext"
    if min_cros_download "gs://$bucket/cros-sdk-$sdk_version.$ext" "$tarball"; then
      printf '%s\n' "$tarball"
      return 0
    fi
    rm -f "$tarball"
  done

  echo "failed to fetch cros-sdk-$sdk_version from gs://$bucket" >&2
  return 1
}

min_cros_download() {
  local url=${1:?url required}
  local output=${2:?output required}
  local https_url

  if command -v gsutil >/dev/null 2>&1; then
    gsutil cp "$url" "$output" && return 0
  fi

  https_url=$url
  case "$https_url" in
    gs://*) https_url="https://storage.googleapis.com/${https_url#gs://}" ;;
  esac

  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 -o "$output" "$https_url" && return 0
  fi

  if command -v wget >/dev/null 2>&1; then
    wget -O "$output" "$https_url" && return 0
  fi

  echo "failed to download $url: need gsutil, curl, or wget" >&2
  return 1
}

min_cros_unpack_sdk() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:?chroot dir required}
  local sdk_version=${3:?sdk version required}
  local tarball=${4:?sdk tarball required}
  local bucket fallback

  if sudo tar -xpf "$tarball" -C "$chroot_dir"; then
    return 0
  fi

  case "$tarball" in
    *.tar.zst)
      bucket=$(min_cros_sdk_bucket "$chromiumos_dir")
      fallback="$chromiumos_dir/.cache/sdks/cros-sdk-$sdk_version.tar.xz"
      if [ ! -s "$fallback" ]; then
        min_cros_download "gs://$bucket/cros-sdk-$sdk_version.tar.xz" "$fallback"
      fi
      sudo tar -xpf "$fallback" -C "$chroot_dir"
      ;;
    *)
      return 1
      ;;
  esac
}

min_cros_mount_if_needed() {
  local source=${1:?source required}
  local target=${2:?target required}
  local mode=${3:---bind}

  sudo mkdir -p "$target"
  if ! findmnt -M "$target" >/dev/null 2>&1; then
    sudo mount "$mode" "$source" "$target"
  fi
  if [ "$mode" = --rbind ]; then
    sudo mount --make-rslave "$target"
  fi
}

min_cros_bind_ro_if_needed() {
  local source=${1:?source required}
  local target=${2:?target required}
  local mode=${3:---bind}

  [ -e "$source" ] || return 0
  if [ -d "$source" ]; then
    sudo mkdir -p "$target"
  else
    sudo mkdir -p "$(dirname "$target")"
    sudo touch "$target"
  fi
  if ! findmnt -M "$target" >/dev/null 2>&1; then
    sudo mount "$mode" "$source" "$target"
    if [ "$mode" = --rbind ]; then
      sudo mount --make-rslave "$target"
    fi
    sudo mount -o remount,bind,ro "$target"
  fi
}

min_cros_mount_type_if_needed() {
  local fstype=${1:?fstype required}
  local source=${2:?source required}
  local target=${3:?target required}

  sudo mkdir -p "$target"
  if ! findmnt -M "$target" >/dev/null 2>&1; then
    sudo mount -t "$fstype" "$source" "$target"
  fi
}

min_cros_bind_out_dir() {
  local out_dir=${1:?out dir required}
  local source_subdir=${2:?source subdir required}
  local chroot_dir=${3:?chroot dir required}
  local dest_subdir=${4:?dest subdir required}
  local mode=${5:-}
  local source="$out_dir/$source_subdir"
  local target="$chroot_dir/$dest_subdir"

  if [ -n "$mode" ]; then
    mkdir -p -m "$mode" "$source"
  else
    mkdir -p "$source"
  fi
  sudo mkdir -p "$target"
  if ! findmnt -M "$target" >/dev/null 2>&1; then
    sudo mount --rbind "$source" "$target"
  fi
  sudo mount --make-rslave "$target"
}

min_cros_prepare_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:-"$chromiumos_dir/chroot"}
  local depot_tools_dir=${3:-$(dirname "$(command -v repo)")}
  local sdk_version=${4:-$(min_cros_sdk_version "$chromiumos_dir")}
  local out_dir="$chromiumos_dir/out"
  local tarball chroot_version user_name user_id group_id

  tarball=$(min_cros_fetch_sdk "$chromiumos_dir" "$sdk_version")

  sudo mkdir -p "$chroot_dir"
  if [ ! -x "$chroot_dir/bin/bash" ]; then
    echo "unpacking SDK $sdk_version to $chroot_dir"
    min_cros_unpack_sdk "$chromiumos_dir" "$chroot_dir" "$sdk_version" "$tarball"
    echo "finished unpacking SDK $sdk_version"
  fi

  mkdir -p "$out_dir"

  sudo mkdir -p \
    "$chroot_dir/mnt/host/source" \
    "$chroot_dir/mnt/host/out" \
    "$chroot_dir/mnt/host/depot_tools" \
    "$chroot_dir/dev" \
    "$chroot_dir/dev/pts" \
    "$chroot_dir/proc" \
    "$chroot_dir/sys"

  min_cros_mount_if_needed "$chromiumos_dir" "$chroot_dir/mnt/host/source" --rbind
  min_cros_mount_if_needed "$out_dir" "$chroot_dir/mnt/host/out" --rbind
  min_cros_mount_if_needed "$depot_tools_dir" "$chroot_dir/mnt/host/depot_tools" --rbind
  min_cros_bind_out_dir "$out_dir" tmp "$chroot_dir" tmp 1777
  min_cros_bind_out_dir "$out_dir" home "$chroot_dir" home
  min_cros_bind_out_dir "$out_dir" build "$chroot_dir" build
  min_cros_bind_out_dir "$out_dir" sdk/bin "$chroot_dir" usr/local/bin
  min_cros_bind_out_dir "$out_dir" sdk/cache "$chroot_dir" var/cache
  min_cros_bind_out_dir "$out_dir" sdk/run "$chroot_dir" run
  min_cros_bind_out_dir "$out_dir" sdk/logs "$chroot_dir" var/log
  min_cros_bind_out_dir "$out_dir" sdk/tmp "$chroot_dir" var/tmp 1777
  mkdir -p "$chromiumos_dir/.cache/distfiles"
  sudo mkdir -p "$chroot_dir/var/cache/chromeos-cache"
  min_cros_mount_if_needed "$chromiumos_dir/.cache/distfiles" "$chroot_dir/var/cache/chromeos-cache" --rbind
  mkdir -p "$chromiumos_dir/.cache/distfiles/ccache"
  if [ ! -f "$chromiumos_dir/.cache/distfiles/ccache/ccache.conf" ]; then
    printf '%s\n' 'max_files = 0' 'max_size = 11G' > "$chromiumos_dir/.cache/distfiles/ccache/ccache.conf"
  fi
  sudo mkdir -p "$chroot_dir/var/cache/chromeos-cache/ccache"
  min_cros_mount_if_needed "$chromiumos_dir/.cache/distfiles/ccache" "$chroot_dir/var/cache/chromeos-cache/ccache" --rbind
  min_cros_bind_ro_if_needed /etc/resolv.conf "$chroot_dir/etc/resolv.conf"
  min_cros_bind_ro_if_needed /etc/hosts "$chroot_dir/etc/hosts"
  min_cros_bind_ro_if_needed /lib/modules "$chroot_dir/lib/modules" --rbind
  min_cros_mount_if_needed /dev "$chroot_dir/dev" --rbind
  min_cros_mount_if_needed /dev/pts "$chroot_dir/dev/pts" --bind
  min_cros_mount_type_if_needed proc proc "$chroot_dir/proc"
  min_cros_mount_type_if_needed sysfs sysfs "$chroot_dir/sys"

  if [ -d "$chroot_dir/proc/sys/fs/binfmt_misc" ] && \
    grep -qw binfmt_misc /proc/filesystems && \
    ! findmnt -M "$chroot_dir/proc/sys/fs/binfmt_misc" >/dev/null 2>&1; then
    sudo mount -t binfmt_misc binfmt_misc "$chroot_dir/proc/sys/fs/binfmt_misc" 2>/dev/null || true
  fi

  user_name=${SUDO_USER:-${USER:-}}
  if [ -n "$user_name" ] && id "$user_name" >/dev/null 2>&1; then
    user_id=$(id -u "$user_name")
    group_id=$(id -g "$user_name")
    mkdir -p "$out_dir/home/$user_name"
    sudo chown "$user_id:$group_id" "$out_dir/home/$user_name"
  fi

  chroot_version=$(min_cros_chroot_version "$chromiumos_dir")
  if [ -n "$chroot_version" ]; then
    echo "$chroot_version" | sudo tee "$chroot_dir/etc/cros_chroot_version" >/dev/null
  fi
}

min_cros_enter_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:-"$chromiumos_dir/chroot"}
  local user_name=${SUDO_USER:-${USER:-}}
  local user_id group_id home_dir chroot_args=()

  if [ -n "$user_name" ] && id "$user_name" >/dev/null 2>&1 && chroot --help 2>&1 | grep -q -- '--userspec'; then
    user_id=$(id -u "$user_name")
    group_id=$(id -g "$user_name")
    home_dir="/home/$user_name"
    chroot_args=(--userspec="$user_id:$group_id")
  else
    user_name=root
    home_dir=/root
  fi

  sudo chroot "${chroot_args[@]}" "$chroot_dir" /usr/bin/env -i \
    HOME="$home_dir" \
    USER="$user_name" \
    LOGNAME="$user_name" \
    SHELL=/bin/bash \
    TERM="${TERM:-xterm}" \
    PORTAGE_USERNAME="$user_name" \
    CROS_WORKON_SRCROOT=/mnt/host/source \
    EXTERNAL_TRUNK_PATH=/mnt/host/source \
    PATH=/mnt/host/source/chromite/bin:/mnt/host/source/src/scripts:/mnt/host/depot_tools:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    /bin/bash -s
}

min_cros_run_script() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local script=${2:?script text required}
  local chroot_dir=${3:-"$chromiumos_dir/chroot"}

  min_cros_prepare_chroot "$chromiumos_dir" "$chroot_dir"
  printf '%s\n' "$script" | min_cros_enter_chroot "$chromiumos_dir" "$chroot_dir"
}

min_cros_unmount_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:-"$chromiumos_dir/chroot"}
  local pwd_real chroot_real target targets=()

  chroot_real=$(readlink -f "$chroot_dir")
  pwd_real=$(pwd -P)
  case "$pwd_real" in
    "$chroot_real"|"$chroot_real"/*) cd "$chromiumos_dir" ;;
  esac

  while IFS= read -r target; do
    case "$target" in
      "$chroot_real"|"$chroot_real"/*) targets+=("$target") ;;
    esac
  done < <(findmnt -rn -o TARGET | sort -r)

  for target in "${targets[@]}"; do
    sudo umount -R "$target" 2>/dev/null || \
      sudo umount "$target" 2>/dev/null || \
      sudo umount -l "$target" 2>/dev/null || \
      true
  done
}
