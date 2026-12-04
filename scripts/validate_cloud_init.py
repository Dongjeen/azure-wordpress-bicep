"""CI check for infra/cloud-init.yaml: valid YAML, right header, and embedded shell scripts that pass shellcheck."""

import pathlib
import subprocess
import sys
import tempfile

import yaml

path = pathlib.Path(__file__).resolve().parents[1] / "infra" / "cloud-init.yaml"
text = path.read_text(encoding="utf-8")

if not text.startswith("#cloud-config"):
    sys.exit("cloud-init.yaml must start with '#cloud-config', or cloud-init ignores it")

config = yaml.safe_load(text)
for key in ("packages", "write_files", "runcmd"):
    if key not in config:
        sys.exit(f"missing '{key}' section")

scripts = [f for f in config["write_files"] if f["path"].endswith(".sh")]
if not scripts:
    sys.exit("no setup script found in write_files")

for item in scripts:
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as tmp:
        tmp.write(item["content"])
    for cmd in (["bash", "-n", tmp.name], ["shellcheck", tmp.name]):
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode != 0:
            sys.exit(f"{' '.join(cmd[:1])} failed for {item['path']}:\n{result.stdout}{result.stderr}")
    print(f"ok: {item['path']}")

print(f"ok: {path.name} ({len(config['packages'])} packages)")
