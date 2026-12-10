"""Independent release and evidence checks above the shared decision limit."""
import subprocess
import tempfile
from pathlib import Path

from datasets import generate
from run import ROOT, WINDOWS

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="odviser-guard-check-") as tmp:
        source = Path(tmp) / "project"
        source.mkdir()
        generate(source, "guards", 100000)
        exe = Path(tmp) / ("verify.exe" if WINDOWS else "verify")
        subprocess.run(["odin", "check", source, "-no-entry-point"], check=True, timeout=120)
        subprocess.run(["odin", "test", "tools/memory_semantics", "-out:"+str(exe),
                        "-define:ODVISER_TEST_GUARD_PROJECT="+source.as_posix(),
                        "-define:ODIN_TEST_NAMES=memory_semantics.isolated_cleanup_paths"],
                       cwd=ROOT, check=True, timeout=180)
