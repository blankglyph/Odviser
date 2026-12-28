"""Record the sources used by a portable build and its Linux runtime requirements."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
RENDERERS = ("mermaid", "basic")


def source_digest(root=ROOT, *, renderer="mermaid"):
    """Bind the source inputs and the selected renderer to the same build."""
    paths = [root / name for name in (
        "build.sh", "build.ps1", "LICENSE", "tools/release/package_info.py",
        "tools/mermaid/Cargo.toml", "tools/mermaid/Cargo.lock", "tools/mermaid/NOTICES.txt",
        "examples/demo/helpers.odin", "examples/demo/odviser_generated.odin",
    )]
    paths.extend((root / "src").rglob("*.odin"))
    paths.extend((root / "tools/mermaid/src").rglob("*.rs"))
    for folder in ("fonts", "icons"):
        paths.extend(p for p in (root / "src/desktop" / folder).iterdir() if p.is_file())
    digest = hashlib.sha256()
    digest.update(f"renderer={renderer}\0".encode())
    for path in sorted(paths, key=lambda p: p.relative_to(root).as_posix()):
        digest.update(path.relative_to(root).as_posix().encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def symbol_versions(text):
    """Read only version requirements. Libraries also list versions they provide."""
    library = None
    for line in text.splitlines():
        if line.startswith("Version "):
            library = None
        if match := re.search(r"\bFile: (\S+)", line):
            library = match[1]
        if library and (match := re.search(r"\bName: (GLIBC_|V_)([\d.]+)\s", line)):
            if match[1] == "GLIBC_":
                yield "glibc", match[2]
            elif library.startswith("libxkbcommon.so."):
                yield "libxkbcommon", match[2]


def linux_requirements(folder):
    floors = {}
    for binary in [folder / "Odviser", *sorted((folder / "lib").glob("*.so*"))]:
        info = subprocess.check_output(["readelf", "-V", binary], text=True,
                                       env={**os.environ, "LC_ALL": "C"})
        for name, version in symbol_versions(info):
            floors[name] = max(floors.get(name, ()), tuple(map(int, version.split("."))))
    if "glibc" not in floors:
        raise ValueError("Could not determine the Linux package's glibc requirement")
    versions = [f"{name} {'.'.join(map(str, version))}" for name, version in sorted(floors.items())]
    return "This build requires " + " and ".join(versions) + " or newer."


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--renderer", choices=RENDERERS, default="mermaid")
    parser.add_argument("folder", type=Path, nargs="?", help="Report Linux requirements for this folder")
    args = parser.parse_args()
    print(linux_requirements(args.folder) if args.folder else source_digest(renderer=args.renderer))
