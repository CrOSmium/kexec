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
  local https_url output_dir output_file

  https_url=$url
  case "$https_url" in
    gs://*) https_url="https://storage.googleapis.com/${https_url#gs://}" ;;
  esac

  output_dir=$(dirname "$output")
  output_file=$(basename "$output")

  if command -v aria2c >/dev/null 2>&1; then
    aria2c \
      -x 16 -s 16 -k 8M \
      --file-allocation=none \
      --max-tries=5 \
      --retry-wait=3 \
      -d "$output_dir" \
      -o "$output_file" \
      "$https_url" && return 0
    rm -f "$output" "$output.aria2"
  fi

  if command -v gsutil >/dev/null 2>&1; then
    gsutil \
      -o 'GSUtil:sliced_object_download_threshold=1M' \
      -o 'GSUtil:sliced_object_download_max_components=8' \
      -o 'GSUtil:sliced_object_download_component_size=8M' \
      -o 'GSUtil:parallel_thread_count=2' \
      cp "$url" "$output" && return 0
    rm -f "$output"
  fi

  if command -v wget >/dev/null 2>&1; then
    wget --tries=5 --retry-connrefused -O "$output" "$https_url" && return 0
    rm -f "$output"
  fi

  echo "failed to download $url: need aria2c, gsutil, or wget" >&2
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
  if findmnt -M "$target" >/dev/null 2>&1; then
    return 0
  fi
  if [ -d "$source" ]; then
    sudo mkdir -p "$target"
  else
    sudo mkdir -p "$(dirname "$target")"
    [ -e "$target" ] || sudo touch "$target"
  fi
  sudo mount "$mode" "$source" "$target"
  if [ "$mode" = --rbind ]; then
    sudo mount --make-rslave "$target"
  fi
  sudo mount -o remount,bind,ro "$target"
}

min_cros_install_file_if_present() {
  local source=${1:?source required}
  local target=${2:?target required}

  [ -e "$source" ] || return 0
  sudo mkdir -p "$(dirname "$target")"
  sudo install -C -m 0644 "$source" "$target"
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

min_cros_configure_sudo() {
  local chroot_dir=${1:?chroot dir required}
  local user_name=${SUDO_USER:-${USER:-}}
  local user_id chroot_user_name sudoers_d sudoers_file

  [ -n "$user_name" ] && id "$user_name" >/dev/null 2>&1 || return 0
  user_id=$(id -u "$user_name")
  chroot_user_name=$(awk -F: -v uid="$user_id" '$3 == uid { print $1; exit }' "$chroot_dir/etc/passwd" 2>/dev/null || true)
  chroot_user_name=${chroot_user_name:-$user_name}

  sudoers_d="$chroot_dir/etc/sudoers.d"
  sudoers_file="$sudoers_d/kexec-min-cros"
  sudo mkdir -p "$sudoers_d"
  printf '%s\n' \
    "Defaults:${chroot_user_name} !requiretty" \
    "${chroot_user_name} ALL=(ALL) NOPASSWD: ALL" \
    "%${chroot_user_name} ALL=(ALL) NOPASSWD: ALL" \
    | sudo tee "$sudoers_file" >/dev/null
  sudo chmod 0440 "$sudoers_file"

  if [ -f "$chroot_dir/etc/sudoers" ] && ! sudo grep -Eq '^[[:space:]]*#includedir[[:space:]]+/etc/sudoers\.d' "$chroot_dir/etc/sudoers"; then
    printf '%s\n' '#includedir /etc/sudoers.d' | sudo tee -a "$chroot_dir/etc/sudoers" >/dev/null
  fi
}

min_cros_reset_incomplete_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:?chroot dir required}
  local chromiumos_real chroot_real

  [ -x "$chroot_dir/bin/bash" ] && return 0
  [ -d "$chroot_dir" ] || return 0

  chromiumos_real=$(readlink -f "$chromiumos_dir")
  chroot_real=$(readlink -m "$chroot_dir")
  case "$chroot_real" in
    "$chromiumos_real/chroot"|"$chromiumos_real/chroot-"*) ;;
    *)
      echo "refusing to reset unexpected chroot path: $chroot_dir" >&2
      return 1
      ;;
  esac

  if [ -n "$(sudo find "$chroot_dir" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    echo "resetting incomplete SDK chroot at $chroot_dir"
    min_cros_unmount_chroot "$chromiumos_dir" "$chroot_dir" || true
    sudo rm -rf --one-file-system \
      "$chroot_dir"/* \
      "$chroot_dir"/.[!.]* \
      "$chroot_dir"/..?*
  fi
}

min_cros_prepare_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:-"$chromiumos_dir/chroot"}
  local depot_tools_dir=${3:-$(dirname "$(command -v repo)")}
  local sdk_version=${4:-$(min_cros_sdk_version "$chromiumos_dir")}
  local out_dir="$chromiumos_dir/out"
  local tarball chroot_version user_name user_id group_id

  tarball=$(min_cros_fetch_sdk "$chromiumos_dir" "$sdk_version")

  min_cros_reset_incomplete_chroot "$chromiumos_dir" "$chroot_dir"
  sudo mkdir -p "$chroot_dir"
  if [ ! -x "$chroot_dir/bin/bash" ]; then
    echo "unpacking SDK $sdk_version to $chroot_dir"
    min_cros_unpack_sdk "$chromiumos_dir" "$chroot_dir" "$sdk_version" "$tarball"
    echo "finished unpacking SDK $sdk_version"
  fi

  if [ "$(readlink "$chroot_dir/etc/make.conf.user" 2>/dev/null || true)" = /etc/make.conf.user ]; then
    sudo rm -f "$chroot_dir/etc/make.conf.user"
    sudo touch "$chroot_dir/etc/make.conf.user"
    sudo chmod 644 "$chroot_dir/etc/make.conf.user"
  fi

  sudo mkdir -p "$chroot_dir/usr/local/portage"
  sudo ln -sfn /mnt/host/source/src/third_party/chromiumos-overlay "$chroot_dir/usr/local/portage/chromiumos"
  if [ -d "$chromiumos_dir/src/third_party/eclass-overlay" ]; then
    sudo ln -sfn /mnt/host/source/src/third_party/eclass-overlay "$chroot_dir/usr/local/portage/eclass-overlay"
  fi
  if [ -d "$chromiumos_dir/src/third_party/portage-stable" ]; then
    sudo ln -sfn /mnt/host/source/src/third_party/portage-stable "$chroot_dir/usr/local/portage/stable"
  fi
  sudo mkdir -p "$chroot_dir/usr/local/portage/crossdev"

  if [ -L "$chroot_dir/etc/portage/make.profile" ] && \
    [ ! -e "$chroot_dir/etc/portage/make.profile/parent" ] && \
    [ -d "$chromiumos_dir/src/third_party/chromiumos-overlay/profiles/default/linux/amd64" ]; then
    sudo ln -sfn /mnt/host/source/src/third_party/chromiumos-overlay/profiles/default/linux/amd64 \
      "$chroot_dir/etc/portage/make.profile"
  fi

  min_cros_configure_sudo "$chroot_dir"

  mkdir -p "$out_dir"

  sudo mkdir -p \
    "$chroot_dir/mnt/host/source" \
    "$chroot_dir/mnt/host/out" \
    "$chroot_dir/mnt/host/depot_tools" \
    "$chroot_dir/dev" \
    "$chroot_dir/dev/pts" \
    "$chroot_dir/proc" \
    "$chroot_dir/sys"

  min_cros_mount_type_if_needed proc proc "$chroot_dir/proc"
  min_cros_mount_type_if_needed sysfs sysfs "$chroot_dir/sys"
  if [ -d "$chroot_dir/proc/sys/fs/binfmt_misc" ] && \
    grep -qw binfmt_misc /proc/filesystems && \
    ! findmnt -M "$chroot_dir/proc/sys/fs/binfmt_misc" >/dev/null 2>&1; then
    sudo mount -t binfmt_misc binfmt_misc "$chroot_dir/proc/sys/fs/binfmt_misc" 2>/dev/null || true
  fi
  min_cros_mount_if_needed /dev "$chroot_dir/dev" --bind
  min_cros_mount_if_needed /dev/pts "$chroot_dir/dev/pts" --bind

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
  min_cros_install_file_if_present /etc/resolv.conf "$chroot_dir/etc/resolv.conf"
  min_cros_install_file_if_present /etc/hosts "$chroot_dir/etc/hosts"
  min_cros_bind_ro_if_needed /lib/modules "$chroot_dir/lib/modules" --rbind
  # Mount the checkout last. It contains the chroot directory, so mounting it
  # earlier lets subsequent chroot mounts appear through /mnt/host/source/chroot.
  min_cros_mount_if_needed "$chromiumos_dir" "$chroot_dir/mnt/host/source" --bind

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
  local user_id group_id chroot_user_name home_dir chroot_bin chroot_args=()

  chroot_bin=$(command -v chroot || true)
  if [ -z "$chroot_bin" ] && [ -x /usr/sbin/chroot ]; then
    chroot_bin=/usr/sbin/chroot
  fi
  if [ -z "$chroot_bin" ]; then
    echo "failed to find chroot binary" >&2
    return 1
  fi

  if [ -n "$user_name" ] && id "$user_name" >/dev/null 2>&1 && "$chroot_bin" --help 2>&1 | grep -q -- '--userspec'; then
    user_id=$(id -u "$user_name")
    group_id=$(id -g "$user_name")
    chroot_user_name=$(awk -F: -v uid="$user_id" '$3 == uid { print $1; exit }' "$chroot_dir/etc/passwd" 2>/dev/null || true)
    chroot_user_name=${chroot_user_name:-$user_name}
    home_dir="/home/$chroot_user_name"
    mkdir -p "$chromiumos_dir/out/home/$chroot_user_name"
    sudo chown "$user_id:$group_id" "$chromiumos_dir/out/home/$chroot_user_name"
    chroot_args=(--userspec="$user_id:$group_id")
  else
    chroot_user_name=root
    home_dir=/root
  fi

  sudo "$chroot_bin" "${chroot_args[@]}" "$chroot_dir" /usr/bin/env -i \
    HOME="$home_dir" \
    USER="$chroot_user_name" \
    LOGNAME="$chroot_user_name" \
    SHELL=/bin/bash \
    TERM="${TERM:-xterm}" \
    PORTAGE_USERNAME="$chroot_user_name" \
    CROS_WORKON_SRCROOT=/mnt/host/source \
    EXTERNAL_TRUNK_PATH=/mnt/host/source \
    PATH=/mnt/host/source/chromite/bin:/mnt/host/source/src/scripts:/mnt/host/depot_tools:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    /bin/bash -s
}

min_cros_run_script() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local script=${2:?script text required}
  local chroot_dir=${3:-"$chromiumos_dir/chroot"}
  local script_file status

  min_cros_prepare_chroot "$chromiumos_dir" "$chroot_dir"
  mkdir -p "$chromiumos_dir/out/tmp"
  script_file=$(mktemp "$chromiumos_dir/out/tmp/kexec-cros-script.XXXXXX")
  printf '%s\n' "$script" > "$script_file"
  set +e
  min_cros_enter_chroot "$chromiumos_dir" "$chroot_dir" < "$script_file"
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    echo "chroot script failed with status $status; saved script at $script_file" >&2
    return "$status"
  fi
  rm -f "$script_file"
}

min_cros_unmount_chroot() {
  local chromiumos_dir=${1:?chromiumos dir required}
  local chroot_dir=${2:-"$chromiumos_dir/chroot"}
  local pwd_real chroot_real target targets_file
  local umount_script=

  if [ ! -r /proc/self/mountinfo ]; then
    echo "cannot inspect mounts: /proc/self/mountinfo is not readable" >&2
    return 1
  fi

  chroot_real=$(readlink -m "$chroot_dir")
  pwd_real=$(pwd -P)
  case "$pwd_real" in
    "$chroot_real"|"$chroot_real"/*) cd "$chromiumos_dir" ;;
  esac

  targets_file=$(mktemp)
  awk -v path="$chroot_real" '
    {
      target = $5
      gsub(/\\040/, " ", target)
      if (target == path || index(target, path "/") == 1)
        print length(target), target
    }
  ' /proc/self/mountinfo | sort -rn | cut -d' ' -f2- > "$targets_file"

  if [ ! -s "$targets_file" ]; then
    rm -f "$targets_file"
    return 0
  fi

  while IFS= read -r target; do
    umount_script+="umount $(printf '%q' "$target") 2>/dev/null || umount -l $(printf '%q' "$target") 2>/dev/null || true; "
  done < "$targets_file"
  rm -f "$targets_file"

  sudo bash -c "$umount_script"
}
