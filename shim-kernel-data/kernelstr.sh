#!/bin/bash
# Returns the Linux kernel build string from KERN-A for a given ChromeOS recovery image URL.
# By default, we use KERN-A (partition 2).

# Usage: ./kernelstr.sh {recovery_image_url}

set -e

KERNEL_PARTNUM=2
KERNEL_START=
KERNEL_SECTORS=
KERNEL_STRING=

KERN_DOWNLOADED_PATH="$(mktemp)"
IMG_URL=$1

cleanup() {
    rm -f "$KERN_DOWNLOADED_PATH"
}
trap cleanup EXIT

if [ -z "$IMG_URL" ]; then
    echo "usage: $0 {recovery_image_url}" 1>&2
    exit 1
fi

extract_offset_sectors_from_image_url() {
    local img_url="$1"
    local part_num="$2"
    local img_bin="$(mktemp)"

    # Grab the first 1MB of the image so we can get the partition offsets.
    curl -s "$img_url" | funzip \
        | dd of="$img_bin" iflag=fullblock bs=512K count=2 conv=notrunc status=none 2>/dev/null

    local part_entries_lba="$(read_le_uint "$img_bin" $((512 + 72)) 8)"
    local part_entry_size="$(read_le_uint "$img_bin" $((512 + 84)) 4)"
    local part_entry_offset=$((part_entries_lba * 512 + (part_num - 1) * part_entry_size))
    local first_lba="$(read_le_uint "$img_bin" $((part_entry_offset + 32)) 8)"
    local last_lba="$(read_le_uint "$img_bin" $((part_entry_offset + 40)) 8)"
    local start=
    local sectors=

    if [ "$first_lba" -gt 0 ] && [ "$last_lba" -ge "$first_lba" ]; then
        start=$first_lba
        sectors=$((last_lba - first_lba + 1))
    fi

    rm -f "$img_bin"

    if [ ! "$start" ] || [ ! "$sectors" ]; then
        echo "error: could not find partition $part_num" 1>&2
        return 1
    fi

    KERNEL_START=$start
    KERNEL_SECTORS=$sectors
}

read_le_uint() {
    local file="$1"
    local offset="$2"
    local size="$3"
    local value=0
    local shift=0
    local byte

    for byte in $(dd if="$file" bs=1 skip="$offset" count="$size" status=none | od -An -v -t u1); do
        value=$((value + (byte << shift)))
        shift=$((shift + 8))
    done

    printf '%s\n' "$value"
}

obtain_kernel() {
    local img_url="$1"
    local kern_path="$2"
    local kern_start="$3"
    local kern_len="$4"

    curl -s "$img_url" \
        | funzip \
        | dd bs=512 skip="$kern_start" count="$kern_len" of="$kern_path" status=none
}

obtain_kernel_string_from_kernel() {
    local kern_path="$1"
    local vmlinuz_start
    local vmlinux_path="$(mktemp)"
    local found_gzip=
    local raw_linux=
    local raw_version=
    local raw_smp=

    while IFS= read -r vmlinuz_start; do
        found_gzip=1
        : > "$vmlinux_path"

        dd if="$kern_path" bs=1 skip="$vmlinuz_start" status=none | zcat > "$vmlinux_path" 2>/dev/null || true

        if [ ! -s "$vmlinux_path" ]; then
            continue
        fi

        KERNEL_STRING="$(strings "$vmlinux_path" | grep -i "SMP PREEMPT" | head -n 1)"

        if [ -z "$KERNEL_STRING" ]; then
            KERNEL_STRING="$(strings "$vmlinux_path" | grep -i "Linux version" | head -n 1)"
        fi

        if [ -n "$KERNEL_STRING" ]; then
            break
        fi
    done < <(grep -a -b -o $'\x1f\x8b\x08' "$kern_path" | cut -d: -f1 || true)

    if [ -z "$KERNEL_STRING" ]; then
        raw_linux="$(strings "$kern_path" | grep -i "Linux version" | head -n 1)"
        raw_version="$(strings "$kern_path" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+-g[0-9a-f]+)?$' | head -n 1)"
        raw_smp="$(strings "$kern_path" | grep -Ei '^#?[0-9]+ .*SMP|SMP PREEMPT' | head -n 1)"

        if [ -n "$raw_linux" ] && [[ "$raw_linux" == *"#"* ]]; then
            KERNEL_STRING="$raw_linux"
        elif [ -n "$raw_linux" ] && [ -n "$raw_smp" ]; then
            KERNEL_STRING="$raw_linux $raw_smp"
        elif [ -n "$raw_version" ] && [ -n "$raw_smp" ]; then
            KERNEL_STRING="Linux version $raw_version $raw_smp"
        elif [ -n "$raw_linux" ]; then
            KERNEL_STRING="$raw_linux"
        elif [ -n "$raw_smp" ]; then
            KERNEL_STRING="$raw_smp"
        fi
    fi

    rm -f "$vmlinux_path"

    if [ -z "$KERNEL_STRING" ] && [ -z "$found_gzip" ]; then
        echo "error: could not find gzip-compressed vmlinuz in kernel partition" 1>&2
        return 1
    fi

    if [ -z "$KERNEL_STRING" ]; then
        echo "error: could not find kernel string" 1>&2
        return 1
    fi
}

extract_offset_sectors_from_image_url "$IMG_URL" "$KERNEL_PARTNUM"
obtain_kernel "$IMG_URL" "$KERN_DOWNLOADED_PATH" "$KERNEL_START" "$KERNEL_SECTORS"
obtain_kernel_string_from_kernel "$KERN_DOWNLOADED_PATH"

printf '%s\n' "$KERNEL_STRING"

exit 0
