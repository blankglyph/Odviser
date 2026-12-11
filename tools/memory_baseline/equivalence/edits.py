"""Compare every mutation in a rolling workspace with an isolated clean run."""
import argparse
import collections
import json
import os
from pathlib import Path
import random
import tempfile
import subprocess
import struct
import threading
from contextlib import contextmanager
import time

from graph import compare_graph
from run_suite import ROOT, build, checked, compare_run, encode, parse, save


@contextmanager
def rolling_capture(exe, src, work, roots, view="scopes"):
    cmd = [exe,src,work,"exclude","edit","0","0",view]
    with subprocess.Popen(cmd, cwd=exe.parent, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def request(workers, seed):
            timer = threading.Timer(90, proc.kill)
            timer.start()
            try:
                proc.stdin.write(struct.pack("<II", workers, seed))
                proc.stdin.flush()
                rows = []
                for line in proc.stdout:
                    if line.strip() == b"generation-end":
                        return parse(b"".join(rows), roots)
                    rows.append(line)
                raise RuntimeError(f"rolling capture failed with exit {proc.wait()}")
            finally:
                timer.cancel()
        try:
            yield request
        finally:
            proc.stdin.close()
            try:
                proc.wait(15)
            except subprocess.TimeoutExpired:
                proc.kill()
                raise
            if proc.returncode:
                raise RuntimeError(f"rolling capture exited {proc.returncode}")


def changes(src, rng, rounds, identity=False):
    base = src / "types.odin"
    owner = src / "owner.odin"
    clients = src / "clients.odin"
    other = src / "extra.odin"
    (src/"lib").mkdir()
    (src/"lib/value.odin").write_bytes(b"package lib\nNumber :: int\n")
    base.write_bytes(b"""package edits
import sys "lib"
Count :: sys.Number
Owned :: struct { value: ^int, owns: bool }
destroy :: proc(a: ^Owned) { if a.owns { free(a.value) } }
Box :: struct { p: ^int }
enabled :: true
global: ^int
Callback :: proc() -> ^int
foreign import api "system:demo"
foreign api { external :: proc(p: ^int) --- }
""")
    owner.write_bytes(b"""package edits
factory :: proc() -> ^int { return new(int, context.allocator) }
alternative :: proc() -> ^int { return new(int) }
pass :: proc(p: ^int) -> ^int { return p }
drop_int :: proc(p: ^int) { free(p) }
drop_float :: proc(p: ^f32) { free(p) }
drop :: proc{drop_int,drop_float}
use :: proc() { b:=Box{p=factory()}; drop(pass(b.p)) }
escape :: proc() { global=factory() }
unknown :: proc() { external(factory()) }
invoke :: proc(f: Callback) -> ^int { return f() }
indirect :: proc() { p:=invoke(factory); free(p) }
choice :: proc() { when enabled { free(factory()) } }
loop_a :: proc(x: bool) -> ^int { if x { return loop_b() }; return factory() }
loop_b :: proc() -> ^int { return loop_a(false) }
""")
    clients.write_bytes(("package edits\n"+"".join(
        f"client_{i} :: proc() {{ p:=factory(); free(p) }}\n" for i in range(8)
    )).encode())
    early, late = src/"aaa.odin", src/"zzz.odin"
    early.write_bytes(b"""package edits
first :: proc() { q:=new(int); free(q) }
step :: proc(n: int) -> int { p:=new(int); defer free(p); p^=n; p^=(p^ * 31) ~ 123; return p^ }
give :: proc() -> ^int { p:=new(int); return p }
transfer :: proc() { drop_int(pass(give())) }
copy_ref :: proc() -> ^int { p:=new(int); q:=p; return q }
temporary :: proc() -> ^int { return new(int, context.temp_allocator) }
twice :: proc() { p:=new(int); defer free(p); free(p) }
shared_use :: proc() { p:=copy_ref(); free(p) }
backing :: proc() { a: [dynamic]^int; append(&a,give()); free(a[0]); delete(a) }
""")
    late.write_bytes(b"package edits\nlast :: proc() { p:=new(int); p^=42 }\n")
    if identity:
        (src/"identity.odin").write_bytes(b"""package edits
relay :: proc(v: $T) -> T { return v }
two_calls :: proc() { p:=relay(factory()); q:=relay(factory()); free(q); free(p) }
nested :: proc() { local :: proc() -> ^int { p:=factory(); return p }; p:=local(); free(p) }
integer :: proc() -> int { p:=relay(int(7)); return p }
""")
    yield "base"
    yield "unchanged"
    shared = src/"supports.odin"
    support = b"package edits\nfill :: proc() { global=give(); global=give() }\n"
    shared.write_bytes(support)
    yield "two_supports"
    shared.write_bytes(support.replace(b"global=give(); ",b""))
    yield "one_support"
    shared.write_bytes(b"package edits\nfill :: proc() {}\n")
    yield "no_support"
    shared.unlink()
    yield "remove_producer"
    mutations = [
        ("early_body", early, b"free(q)", b"q^ = 42"),
        ("late_body", late, b"p^=42", b"free(p)"),
        ("caller", clients, b"free(p)", b"p^ = 42"),
        ("callback", owner, b"invoke(factory)", b"invoke(alternative)"),
        ("group", owner, b"drop_int,drop_float", b"drop_float,drop_int"),
        ("release", owner, b"^int) { free(p)", b"^int) { p^ = 23"),
        ("allocator", owner, b"context.allocator", b"context.temp_allocator"),
        ("layout", base, b"p: ^int }", b"p: ^int, second: ^int }"),
        ("global", base, b"global: ^int", b"global: ^int = nil"),
        ("when", base, b"enabled :: true", b"enabled :: false"),
        ("signature", owner, b"pass :: proc(p: ^int)", b"pass :: proc(p: ^int, n:=1)"),
        ("recursive", owner, b"loop_a(false)", b"alternative()"),
        ("foreign", base, b"external :: proc(p: ^int)", b"external :: proc(p: ^int, n: int = 0)"),
        ("alias", base, b"sys \"lib\"\nCount :: sys.", b"storage \"lib\"\nCount :: storage."),
        ("ownership", base, b"if a.owns {", b"if !a.owns {"),
        ("dependency", src/"lib/value.odin", b"Number :: int", b"Number :: uint"),
    ]
    if identity:
        # Existing viable candidate, additional non-matching candidate,
        # then an absent name becoming a declaration. Revert each in place.
        for label, text in (
            ("overload", b"drop_other :: proc(p: ^bool) { free(p) }\n"),
            ("negative", b"free :: proc(p: ^int) { _ = p }\n"),
        ):
            original = owner.read_bytes()
            changed = original+text
            if label == "overload":
                changed = changed.replace(b"drop_int,drop_float}", b"drop_int,drop_float,drop_other}")
            for action, data in [("add",changed),("undo",original),("redo",changed),("remove",original)]:
                owner.write_bytes(data)
                yield label+"_"+action
    for n in range(rounds):
        rng.shuffle(mutations)
        for label, file, a, b in mutations:
            old = file.read_bytes()
            before, after = (a, b) if n % 2 == 0 else (b, a)
            assert before in old, (file, label)
            stamp = file.stat()
            file.write_bytes(old.replace(before, after, 1))
            os.utime(file, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            yield label
        clients.write_bytes(clients.read_bytes()+f"// tail {n}\n".encode())
        yield "trailing_comment"
        lines = clients.read_bytes().splitlines(keepends=True)
        lines.insert(1, b"// shifts every client and every call\n")
        clients.write_bytes(b"".join(lines))
        yield "positions"
        other.write_bytes(b"package edits\nanother :: proc() { free(factory()) }\n")
        yield "add"
        renamed = other.rename(src / "moved.odin")
        yield "rename"
        lines = clients.read_bytes().splitlines(keepends=True)
        j = rng.choice([i for i, line in enumerate(lines) if line.startswith(b"client_")])
        renamed.write_bytes(renamed.read_bytes()+lines.pop(j))
        clients.write_bytes(b"".join(lines))
        yield "move"
        lines = renamed.read_bytes().splitlines(keepends=True)
        renamed.write_bytes(lines[0]+lines[2]+lines[1])
        yield "order"
        head = early.read_bytes().splitlines(keepends=True)
        moved = head.pop(2)
        early.write_bytes(b"".join(head))
        late.write_bytes(late.read_bytes()+b"    "+moved)
        yield "relocate_leaf"
        late.write_bytes(late.read_bytes().split(b"    step ::")[0])
        head.insert(2, moved)
        early.write_bytes(b"".join(head))
        yield "restore_leaf"
        clients.write_bytes(clients.read_bytes()+lines[2])
        renamed.unlink()
        yield "delete"
        if identity:
            extra = src/"a0_shift.odin"
            extra.write_bytes(b"package edits\nshift :: proc() { p:=new(int); defer free(p); q:=factory(); free(q) }\n")
            yield "insert_values"
            extra = extra.rename(src/"zz_shift.odin")
            yield "shift_values"
            extra.unlink()
            yield "delete_values"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--seed", type=int, default=20261210)
    p.add_argument("--rounds", type=int, default=3)
    p.add_argument("--graph", action="store_true", help="Compare ordered graph occurrences and intermediate facts at every step")
    p.add_argument("--identity", action="store_true")
    p.add_argument("--contributions", action="store_true", help="Require resident attachment and check its cache round trips")
    args = p.parse_args()
    if args.contributions or args.graph:
        args.identity = True
    if args.rounds < 1:
        p.error("need at least one round")
    out = ROOT / "build/memory-equivalence" / f"edits-{time.time_ns()}"
    out.mkdir(parents=True)
    print(out, flush=True)
    rng = random.Random(args.seed)
    totals = collections.Counter()
    with tempfile.TemporaryDirectory(prefix="odviser-edits-") as tmp, (out/"results.jsonl").open("w") as log:
        root = Path(tmp)
        src = root/"project"
        src.mkdir()
        rolling = root/"rolling"
        rolling.mkdir()
        exe = build(ROOT, root/"candidate", graph=args.graph)
        odin = Path(checked(["odin","root"]).decode().strip())
        roots = [(str(odin),"$ODIN"), (str(root),"$CORPUS")]
        roots += [(s.replace("\\","/"),t) for s,t in roots]
        with rolling_capture(exe, src, rolling, roots) as request:
            for step, label in enumerate(changes(src,rng,args.rounds,args.identity)):
                clean = root/f"clean-{step}"
                clean.mkdir()
                def capture(work, phase, workers):
                    return parse(checked([exe,src,work,"exclude",phase,str(workers),str(rng.randrange(1,2**30)),"scopes"],
                                         cwd=exe.parent,timeout=90),roots)
                ref, baseline = capture(clean, "clean", 1)
                assert not baseline["hit"] and not baseline["indexed"] and not baseline["reused"] and not baseline["trace_hits"]
                actual, meta = request(rng.choice([1,2,4,8]),rng.randrange(1,2**30))
                row = compare_run(out, f"{step}-{label}", ref, actual, meta)
                if args.graph:
                    row["graph_bytes"] = compare_graph(clean, rolling, label)
                    totals["graphs"] += 1
                row.update(step=step, label=label, seed=args.seed)
                print(encode(row),file=log,flush=True)
                if row["status"]=="DIFFERENT":
                    save(out/f"{step}-clean.json.gz",ref)
                    raise SystemExit(f"drift after {label} at step {step}")
                if meta["hit"] != (label in ("unchanged","trailing_comment")):
                    raise SystemExit(f"unexpected cache behavior at {step} {label}: {meta}")
                if args.identity:
                    if meta["row_dead"] > meta["row_live"]:
                        raise SystemExit(f"excess obsolete storage at {step}")
                    totals["translated"] += meta["translated"]
                    if args.contributions:
                        totals["attached"] += meta["attached"]
                        totals["attached_edges"] += meta["attached_edges"]
                    if args.graph or meta["translated"] or args.contributions and meta["attached"]:
                        cached, hit = capture(rolling, "cached", 1)
                        check = compare_run(out, f"{step}-restored", ref, cached, hit)
                        if not hit["hit"] or not hit["indexed"] or check["status"] == "DIFFERENT":
                            raise SystemExit(f"restoration mismatch at {step}")
                        if args.graph:
                            compare_graph(clean, rolling, label+"-restore")
                        totals["restored"] += 1
                totals[row["status"]] += 1
                for field in ("forward_rows","backward_rows","link_hits","group_hits","group_checked","walked","replayed","verified","captured","body_hits","bodies","trace_hits","reused","saved_states","traces","candidates","trivia"):
                    totals[field]+=meta[field]
                print(step,label,row["status"],meta["trace_hits"],meta["reused"],meta["replayed"],meta["verified"],meta["captured"],flush=True)
                if not meta["hit"]:
                    if meta["walked"] + meta["replayed"] + meta.get("group_hits",0) != meta["bodies"]:
                        raise SystemExit(f"unaccounted procedure at {step} {label}")
                    if label.startswith("negative_"):
                        # Shadowing free makes every leaf in this single package
                        # ineligible. Removing it has no eligible prior leaf.
                        if meta["replayed"] or meta["verified"] or meta["group_hits"] or meta["walked"] != meta["bodies"]:
                            raise SystemExit("unexpected replay through changed builtin resolution")
                    elif step and not (meta["replayed"] or meta["verified"] or meta["group_hits"]):
                        raise SystemExit(f"no procedure coverage at {step} {label}")
    if args.contributions and not totals["attached_edges"]:
        raise SystemExit("no certified relationships attached")
    if args.identity and not totals["translated"]:
        raise SystemExit("no translated rows")
    if not (totals["replayed"] or totals["verified"]):
        raise SystemExit("no independent leaf coverage")
    for flag,field in (("ODVISER_MEMORY_GROUPS","group_hits"), ("ODVISER_VERIFY_GROUPS","group_checked")):
        if os.environ.get(flag) == "1" and not totals[field]:
            raise SystemExit("no "+field)
    if not min(totals[k] for k in ("forward_rows","backward_rows","link_hits")):
        raise SystemExit("no physical row reuse")
    if not totals["body_hits"] or not totals["trace_hits"] or not totals["reused"] or not totals["trivia"]:
        raise SystemExit("missing reuse coverage")
    print(json.dumps(totals))


if __name__ == "__main__":
    main()
