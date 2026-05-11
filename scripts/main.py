import json
import os
import shutil
import subprocess

SHIM_KERNELS_JSON = "../shim-kernel-data/shim_kernels.json"
GENERATED_KO_DIR = os.path.expanduser("~/kexec/generated-ko")

skipped_boards: list[str] = []


def run_script(board: str, board_info: dict) -> None:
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
        print("exited badly, exiting...")
        raise SystemExit(rc)


with open(SHIM_KERNELS_JSON, "r") as file:
    kerns = json.load(file)

for board, board_info in kerns.items():
    generated_ko = os.path.join(GENERATED_KO_DIR, f"{board}_kexec_mod.ko")

    if os.path.getsize(generated_ko) if os.path.exists(generated_ko) else 0:
        # skipped_boards.append(board)
        continue

    # skip board if not x86_64
    if board_info["arch"] != "x86_64":
        skipped_boards.append(board)
        continue

    if not board_info["manifest_branch"]:
        skipped_boards.append(board)
        continue

    if board == "ambassador":
        skipped_boards.append(board)
        continue

    if board_info["kernel_version"] == "5.10":
        print(board)
        skipped_boards.append(board)
        continue

    print(f"on board: {board}")
    run_script(board, board_info)
    shutil.copy(
        os.path.expanduser("~/kexec/kernel/kexec_mod.ko"),
        generated_ko,
    )
print("all boards complete. skipped boards:")
print(skipped_boards)
