#!/bin/bash
# Calls kernelstr.sh for each recovery image URL in a text file and writes the results.

# Usage: ./kernelstr_batch.sh {input_links.txt} {output_kernel_strings.txt}

set -e

INPUT_FILE=$1
OUTPUT_FILE=$2
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
KERNELSTR_SCRIPT="$SCRIPT_DIR/kernelstr.sh"

if [ -z "$INPUT_FILE" ] || [ -z "$OUTPUT_FILE" ]; then
    echo "usage: $0 {input_links.txt} {output_kernel_strings.txt}" 1>&2
    exit 1
fi

if [ ! -f "$INPUT_FILE" ]; then
    echo "error: input file not found: $INPUT_FILE" 1>&2
    exit 1
fi

if [ ! -x "$KERNELSTR_SCRIPT" ]; then
    echo "error: kernelstr.sh not found or not executable: $KERNELSTR_SCRIPT" 1>&2
    exit 1
fi

: > "$OUTPUT_FILE"

while IFS= read -r img_url || [ -n "$img_url" ]; do
    img_url="${img_url%$'\r'}"

    if [ -z "$img_url" ]; then
        continue
    fi

    zip_name="${img_url%%\?*}"
    zip_name="${zip_name##*/}"

    if kernel_string="$($KERNELSTR_SCRIPT "$img_url" 2>&1)"; then
        {
            printf '%s:\n' "$zip_name"
            printf '%s\n\n' "$kernel_string"
        } >> "$OUTPUT_FILE"
    else
        printf 'error: %s: %s\n' "$zip_name" "$kernel_string" 1>&2

        {
            printf '%s:\n' "$zip_name"
            printf 'ERROR: could not obtain kernel string: %s\n\n' "$kernel_string"
        } >> "$OUTPUT_FILE"
    fi
done < "$INPUT_FILE"
