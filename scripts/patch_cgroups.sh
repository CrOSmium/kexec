patch_cros_sdk_cgroups() {
  local file=$1
  python3 - "$file" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
needle = "def IsSupported(cls):"
idx = text.find(needle)
if idx == -1:
    raise SystemExit(f"could not find {needle} in {path}")

line_start = text.rfind("\n", 0, idx) + 1
indent = text[line_start:idx]
next_def = text.find("\n" + indent + "def ", idx + 1)
func_end = next_def if next_def != -1 else len(text)
func_text = text[idx:func_end]

if "Disabled for hosts where Chromite cgroup v1 setup fails" in func_text:
    print(f"already patched {path}")
    raise SystemExit(0)

doc_start = text.find('"""', idx, func_end)
doc_end = text.find('"""', doc_start + 3, func_end)
if doc_start == -1 or doc_end == -1:
    raise SystemExit(f"could not find IsSupported docstring in {path}")

insert_at = text.find("\n", doc_end + 3, func_end)
if insert_at == -1:
    raise SystemExit(f"could not find insertion point in {path}")
insert_at += 1

next_code = insert_at
while next_code < func_end:
    line_end = text.find("\n", next_code)
    if line_end == -1:
        line_end = func_end
    line = text[next_code:line_end]
    stripped = line.strip()
    if stripped and not stripped.startswith("#"):
        body_indent = line[:len(line) - len(line.lstrip())]
        break
    next_code = line_end + 1
else:
    body_indent = indent + "    "

patch = body_indent + "return False  # Disabled for hosts where Chromite cgroup v1 setup fails.\n"
text = text[:insert_at] + patch + text[insert_at:]
path.write_text(text)
print(f"patched {path}")
PY
  grep -A5 'def IsSupported(cls):' "$file"
}
