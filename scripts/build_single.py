import argparse
import json
import os
import subprocess

SHIM_KERNELS_JSON = "../shim-kernel-data/shim_kernels.json"


def run_script(board: str) -> None:
    with open(SHIM_KERNELS_JSON, "r") as file:
        kerns = json.load(file)

    if board not in kerns.keys():
        print("board not in json file.")
        return

    board_info = kerns[board]

    process = subprocess.Popen(
        [
            "./make.sh",
            os.path.expanduser("~/chromiumos"),
            os.path.expanduser("~/kexec"),
            board_info["manifest_branch"],
            board_info["date"],
            board,
            board_info["kernel_version"],
            board_info["verstring"],
        ]
    )

    rc = process.wait()
    if rc != 0:
        raise SystemExit(rc)


_argparser = argparse.ArgumentParser(
    prog="build_single_board", description="build a single module for a single board"
)

_argparser.add_argument("board", help="the boardname")

args = _argparser.parse_args()

run_script(args.board)
