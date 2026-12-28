"""Test a trusted local release archive against the checkout that built it."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

from package_info import RENDERERS, ROOT, linux_requirements, source_digest


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unpack(archive, destination):
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as package:
            package.extractall(destination)
        return destination
    with tarfile.open(archive, "r:gz") as package:
        for member in package:
            path = Path(member.name)
            require((member.isfile() or member.isdir()) and not path.anchor
                    and ".." not in path.parts, f"Unexpected archive member {member.name}")
        package.extractall(destination)
    return destination / "Odviser-linux-x64"


def check_source(folder, renderer="mermaid"):
    marker = folder / "SOURCE.sha256"
    require(marker.is_file() and marker.read_text(encoding="ascii").strip() == source_digest(renderer=renderer),
            f"Missing or stale source fingerprint for {renderer}. Rebuild from this checkout or check --renderer.")


def check_renderer(folder, expected, actual):
    require(actual == expected, f"Expected {expected} renderer, executable reported {actual!r}")
    notice = folder / "licenses/Mermaid.txt"
    if expected == "mermaid":
        require(notice.is_file(), "Missing licenses/Mermaid.txt")
        require(notice.read_bytes() == (ROOT / "tools/mermaid/NOTICES.txt").read_bytes(),
                "Mermaid.txt differs from the renderer notices in this checkout")
    else:
        require(not notice.exists(), "Unexpected Mermaid.txt in a basic Markdown package")


def check_contracts(run, work):
    for package, writers in [("state_when_names", ["generic_input", "local_boolean", "nested"]),
                             ("state_when_package", ["selected"]),
                             ("state_when_targets", ["architecture", "system"])]:
        project = work / package
        project.mkdir()
        source = project / "main.odin"
        shutil.copyfile(ROOT / "tests/fixtures" / package / source.name, source)
        settings = project / ".odviser/readonly.json"
        settings.parent.mkdir()
        for mode in ("comments", "saved", "reader"):
            expected = [] if mode == "reader" else writers
            if mode == "saved":
                source.write_text(source.read_text().replace("// odviser:readonly p", ""))
            if mode != "comments":
                settings.write_text(json.dumps([
                    dict(file=source.name, package_name=package, procedure=name, parameter="p", input=1)
                    for name in [*expected, "read_only"]
                ]))
            report = run("--check-readonly", project, code=1 if expected else 0)
            for name in expected:
                require(f"Violated {package}.{name}(p)" in report, report)
            require(f"Verified {package}.read_only(p)" in report, report)
            require(f"contracts={len(expected)+1} verified=1 violated={len(expected)} "
                    "unverified=0 invalid=0" in report, report)


def check_git_fallback(run, work):
    project = work / "git-fallback"
    generated = project / "generated"
    generated.mkdir(parents=True)
    (project / "main.odin").write_text("package example\n")
    (project / ".gitignore").write_text("generated/\n")
    (generated / "file.odin").write_text(
        "package gen\n// odviser:readonly p\nchange :: proc(p:^int) { p^ = 1 }\n")
    if shutil.which("git"):
        subprocess.run(["git", "init", "--template=", "-q", project], check=True)
        report = run("--check-readonly", project, warning=False)
        require("contracts=0 " in report, report)
        (project / ".git").rename(work / "repository")
    # A broken worktree marker makes the Git query fail even if Git is installed.
    (project / ".git").write_text("gitdir: missing\n")
    index = run("--index", project, warning=True)
    require("Procedure\tgen\tchange" in index, index)
    json.loads(run("--index-c", project, warning=True))
    report = run("--check-readonly", project, code=1, warning=True)
    require("Violated gen.change(p)" in report, report)


def verify(archive, work, renderer="mermaid"):
    folder = unpack(archive, work / "package")
    check_source(folder, renderer)
    windows = archive.suffix == ".zip"
    require(windows == (sys.platform == "win32"), "Verify on the package's target platform")
    app = folder / ("Odviser.exe" if windows else "Odviser")
    libs = ["SDL3.dll", "SDL3_ttf.dll"] if windows else ["lib/libSDL3.so.0", "lib/libSDL3_ttf.so.0"]
    for name in [*libs, "LICENSE", "README.txt", "licenses/SDL3.txt", "licenses/LICENSE.txt",
                 "licenses/NotoSans.txt"]:
        require((folder / name).is_file(), f"Missing {name}")
    if not windows:
        require(linux_requirements(folder) in (folder / "README.txt").read_text(),
                "Linux runtime requirements do not match the packaged binaries")

    home = work / "home"
    home.mkdir()
    env = dict(os.environ, SDL_VIDEO_DRIVER="dummy", SDL_VIDEODRIVER="dummy",
               SDL_RENDER_DRIVER="software")
    for name in ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME",
                 "XDG_DATA_HOME", "XDG_CACHE_HOME"):
        env[name] = str(home)
    for name in ("ODIN_ROOT", "LD_LIBRARY_PATH"):
        env.pop(name, None)

    def run(*args, code=0, warning=None, **extra):
        result = subprocess.run([app, *args], cwd=home, env={**env, **extra}, capture_output=True,
                                text=True, encoding="utf-8", errors="replace", timeout=90)
        require(result.returncode == code,
                f"{args} exited {result.returncode}, expected {code}\n{result.stdout}{result.stderr}")
        if warning is not None:
            message = "Git ignore rules unavailable"
            require(result.stderr.count(message) == int(warning) and message not in result.stdout,
                    f"Unexpected Git warning behavior for {args}\n{result.stdout}{result.stderr}")
        return result.stdout

    check_renderer(folder, renderer, run("--markdown-renderer").strip())
    require("--check-readonly" in run("--help"), "Missing read-only CLI")
    demo = folder / "examples/demo"
    screenshot = work / "first.png"
    require(not (demo / ".odviser").exists(), "Demo contains saved state")
    run("--smoke", "60", "--screenshot", screenshot, PATH="")
    require(screenshot.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), "Missing first-launch PNG")
    require((demo / ".odviser/cache/index.bin").is_file(), "Bundled demo was not indexed")
    for name in ("helpers.odin", "odviser_generated.odin"):
        require((demo / name).read_bytes() == (ROOT / "examples/demo" / name).read_bytes(),
                f"Changed demo source {name}")
    require("Procedure\tmain\tmain" in run("--index", demo), "Missing demo entry point")
    check_contracts(run, work)
    check_git_fallback(run, work)
    if windows:
        # A correct report can still be followed by a crash at DLL teardown.
        default = Path(os.environ["ProgramFiles"]) / "LLVM/bin/libclang.dll"
        if Path(env.get("ODVISER_LIBCLANG") or default).is_file():
            project = work / "foreign_c"
            shutil.copytree(ROOT / "tests/fixtures/foreign_c", project,
                            ignore=shutil.ignore_patterns(".odviser"))
            report = json.loads(run("--index-c", project))
            require(not report["incomplete"] and len(report["bindings"]) == 3
                    and len(report["calls"]) == 8, "Incomplete C index")
    if not windows and (compiler := shutil.which("odin")):
        tools = work / "bin"
        tools.mkdir()
        (tools / "odin").symlink_to(Path(compiler).resolve())
        project = work / "collections"
        project.mkdir()
        (project / "main.odin").write_text(
            'package probe\nimport "core:slice"\n// odviser:readonly xs\n'
            'reader :: proc(xs:[]int) -> bool { return slice.contains(xs,2) }\n')
        report = run("--check-readonly", project, PATH=str(tools))
        require("Verified probe.reader(xs)" in report, report)
    print(f"Verified {archive.name} with {renderer} renderer, notices, first launch, contracts and Git fallback.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--renderer", choices=RENDERERS, default="mermaid",
                        help="Require the selected renderer (default: mermaid)")
    args = parser.parse_args()
    try:
        with tempfile.TemporaryDirectory(prefix="odviser-") as directory:
            verify(args.archive, Path(directory).resolve(), args.renderer)
    except (ValueError, OSError, tarfile.TarError, zipfile.BadZipFile, subprocess.SubprocessError) as error:
        sys.exit(f"Package verification failed: {error}")
