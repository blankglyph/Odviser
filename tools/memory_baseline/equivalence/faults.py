"""Inject cancellation and publication failures only in an isolated checked build."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from build import ROOT, HERE, patch


def main():
    with tempfile.TemporaryDirectory(prefix="odviser-faults-") as tmp:
        root = Path(tmp)
        shutil.copytree(ROOT/"src",root/"src",ignore=shutil.ignore_patterns(".odviser","build"))
        engine = root/"src/engine"
        (engine/"fault.odin").write_text("""package engine
fault:string
tripped:bool
interrupt :: proc(stop:^bool,stage:string) {
    if fault==stage && stop!=nil { stop^=true; tripped=true }
}
""",encoding="utf8")
        for file, anchor, name, stop in [
            ("cleanup_review","    bench_lap(.declarations,&phase_clock)","prelude","idx.stop"),
            ("memory_group","    bench_lap(.group_validate,&clock)","validate","b.index.stop"),
            ("memory_connected","    idx.row_build.out.connected=x","capture","idx.stop"),
            ("memory_connected","    r.out.connected=x","pin","idx.stop"),
            ("memory_connected","        bench_add(.connected_rows,len(x.cuts[d]))","direction","idx.stop"),
            ("cleanup_review","    bench_lap(.procedures,&phase_clock)","bodies","idx.stop"),
            ("cleanup_review","    cleanup_solve_fields(&b)","fields","idx.stop"),
            ("cleanup_review","    bench_lap(.linking,&phase_clock)","link","idx.stop"),
            ("memory_rows","            append(&out.blocks,slab)\n            out.obsolete_bytes+=total-n","slab","idx.stop"),
            ("memory_rows","            out.pages[d][i]=dest","directory","idx.stop"),
            ("memory_rows","    out.frozen=true","frozen","idx.stop"),
            ("memory_partitions","        memory_wire_dependencies(&w,&idx.increment.current)","dependencies","stop"),
            ("memory_partitions","    memory_wire_snapshot(&w,idx,o)","snapshot","stop"),
            ("memory_partitions","    copy(manifest,mem.ptr_to_bytes(&header)); copy(manifest[size_of(header):],body)","manifest","stop"),
        ]:
            patch(engine/(file+".odin"),anchor,anchor+f'\n    interrupt({stop},"{name}")')
        for anchor,name in (("        if !reused && !memory_publish_file(path,data,s.owner,w.stop)","part_error"),
                            ("    if !memory_publish_file(path,manifest,owner,stop)","manifest_error")):
            patch(engine/"memory_partitions.odin",anchor,
                  f'    if fault=="{name}" {{ tripped=true; return false }}\n'+anchor)
        (root/"probe").mkdir()
        (root/"source").mkdir()
        shutil.copyfile(HERE/"faults.odin.in",root/"probe/main.odin")
        exe = root/("probe.exe" if os.name=="nt" else "probe")
        subprocess.run(["odin","build","probe","-o:minimal","-define:ODVISER_MEMORY_CONNECTED=true","-out:"+str(exe)],cwd=root,check=True)
        subprocess.run([exe],cwd=root,timeout=120,check=True)


if __name__ == "__main__":
    main()
