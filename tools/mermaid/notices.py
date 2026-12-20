"""Regenerate NOTICES.txt after changing Cargo.lock. Only needed by maintainers."""
from collections import defaultdict
import json
from pathlib import Path
import subprocess

here = Path(__file__).resolve().parent
metadata = json.loads(subprocess.check_output(
    ["cargo", "metadata", "--locked", "--format-version=1"], cwd=here,
))
licenses = defaultdict(list)
packages = []
for package in sorted(metadata["packages"], key=lambda p: (p["name"], p["version"])):
    if not package["source"]:
        continue
    root = Path(package["manifest_path"]).parent
    name = f'{package["name"]}-{package["version"]}'
    packages.append(f'{name} ({package["license"]})  https://crates.io/crates/{package["name"]}/{package["version"]}')
    files = [p for p in root.iterdir() if p.name.lower().startswith(
        ("license", "licence", "copying", "notice", "third_party_notice", "third_party_license"))]
    assert files, name
    for path in sorted(files):
        for file in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if file.is_file():
                text = "\n".join(line.rstrip() for line in file.read_text().strip().splitlines())
                licenses[text].append(f"{name}/{file.relative_to(root).as_posix()}")

with (here / "NOTICES.txt").open("w", encoding="utf-8", newline="\n") as out:
    print("Odviser Mermaid renderer dependencies", file=out)
    print("The following unmodified crate sources are available at the listed URLs.\n", file=out)
    print(*packages, sep="\n", file=out)
    for text, names in licenses.items():
        print("\n" + "-" * 72, file=out)
        print(*names, sep="\n", file=out)
        print("\n" + text, file=out)
