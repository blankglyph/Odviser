"""Deterministic, source-only benchmark snapshots."""
import hashlib
import os
from pathlib import Path

SIZES = (10000, 50000, 100000, 250000, 500000, 1000000)
SHAPES = ("connected", "deep", "shared", "records", "recursive", "aliases", "stores", "callers", "receivers", "allocators", "guards")


def generate(root, shape, lines):
    if lines < 1000 or lines % 1000 or shape not in ("scale", *SHAPES):
        raise ValueError("expected a known shape and a positive multiple of 1000 lines")
    for file in range(lines // 1000):
        rows = ["package corpus"]
        if shape == "guards":
            # Independent boolean domains. Every positive control frees on
            # both arms. The last procedure in each file omits one arm.
            for i in range(166):
                other = " else { free(p) }" if i != 165 else ""
                rows.extend([f"guard_{file}_{i} :: proc(a, b, c, d: bool) {{",
                             "    p := new(int)",
                             "    yes := a && b && c && d",
                             "    if yes { free(p) }"+other, "}", ""])
            rows.extend([""] * (1000-len(rows)))
            (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())
            continue
        if shape == "allocators":
            # One shared factory per file. Explicit allocator arguments
            # and inherited context both cross the same call boundary.
            rows.extend(['import "core:mem"',
                         f"factory_{file} :: proc(a: mem.Allocator) -> ^int {{",
                         "    buf := make([dynamic]int, 0, 8, a)",
                         "    delete(buf)",
                         "    return new(int)",
                         "}",
                         f"relay_{file} :: proc(a: mem.Allocator) -> ^int {{ return factory_{file}(a) }}",
                         "", ""])
            for i in range(15):
                rows.extend([f"run_{file}_{i} :: proc() {{", "    arena: mem.Dynamic_Arena",
                             "    mem.dynamic_arena_init(&arena)", "    defer mem.dynamic_arena_destroy(&arena)",
                             "    context.allocator = mem.dynamic_arena_allocator(&arena)"])
                for j in range(30):
                    arg = "context.temp_allocator" if j % 2 else "context.allocator"
                    rows.extend([f"    p{j} := relay_{file}({arg})", f"    p{j}^ = {j}"])
                rows.append("}")
            assert len(rows) == 1000
            (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())
            continue
        if shape == "receivers":
            # Every actual has its own object. Two helpers share many
            # callers, with a conditional write to an unrelated member.
            rows.extend([f"Cell_{file} :: struct {{ p: ^int, count: int }}",
                         f"put_{file} :: proc(c: ^Cell_{file}, p: ^int) {{ c.p = p }}",
                         f"forward_{file} :: proc(c: ^Cell_{file}, p: ^int) {{ put_{file}(c, p) }}"])
            for i in range(166):
                rows.extend([f"use_{file}_{i} :: proc(flag: bool) {{",
                             f"    c: Cell_{file}",
                             f"    forward_{file}(&c, new(int))",
                             "    if flag { c.count += 1 }",
                             "    free(c.p)", "}"])
            assert len(rows) == 1000
            (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())
            continue
        if shape == "callers":
            # Many callers of one factory. Both pointers see cleanup,
            # discarded results and distinct named receivers.
            rows.extend([f"pair_{file} :: proc() -> (^int, ^int) {{ return new(int), new(int) }}",
                         ""])
            for i in range(166):
                left, right = ("_", "b") if i % 3 == 0 else ("a", "_") if i % 3 == 1 else ("a", "b")
                rows.extend([f"use_{file}_{i} :: proc() {{",
                             f"    {left}, {right} := pair_{file}()",
                             "    free(a)" if left == "a" else "",
                             "    free(b)" if right == "b" else "", "}", ""])
            rows.append("")
            assert len(rows) == 1000
            (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())
            continue
        if shape == "stores":
            # Each file has one shared source of allocations and many distinct
            # persistent destinations. Mix definite and conditional releases.
            rows.extend([f"pool_{file}: ^int",
                         f"source_{file} :: proc() -> ^int {{ return pool_{file} }}"])
            for i in range(99):
                suffix = f"{file}_{i}"
                rows.extend([f"held_{suffix}: ^int",
                             f"put_{suffix} :: proc(drop: bool) {{",
                             "    p := new(int)",
                             f"    pool_{file} = p",
                             f"    q := source_{file}()",
                             f"    held_{suffix} = q",
                             "    if drop { free(q) }" if i % 2 else "    free(q)",
                             "}", "", ""])
            rows.extend([""] * (1000 - len(rows)))
            (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())
            continue
        for i in range(file * 27, file * 27 + 27):
            block = [f"step_{i} :: proc(n: int) -> int {{", "    p := new(int)",
                     "    defer free(p)", "    p^ = n"]
            if shape in ("deep", "connected", "recursive"):
                block[0] = f"step_{i} :: proc(n: int, prev: ^int = nil) -> int {{"
                block.append("    if prev != nil { p^ += prev^ }")
            if shape == "deep" and i % 135:
                block.append(f"    p^ += step_{i-1}(n, p)")
            elif shape == "recursive":
                block.append(f"    if n > 0 {{ p^ += step_{i}(n-1, p) }}")
            elif shape == "shared":
                block[0] = f"step_{i} :: proc(n: int, a := context.allocator) -> int {{"
                block[1:3] = ["    p := new(int, a)", "    defer free(p, a)"]
                if i % 27 == 0:
                    block.extend(f"    p^ += step_{j}(n, a)" for j in range(i+1, i+27))
            elif shape == "connected":
                block.extend(f"    p^ += step_{j}(n, p)" for j in range(min(24, i)))
            elif shape == "records":
                members = ", ".join(f"v{k}" for k in range(64))
                block.insert(0, f"Record_{i} :: struct {{ {members}: ^int }}")
                block.append(f"    r: Record_{i}")
                for k in range(0, 56, 4):
                    block.extend([f"    r.v{k} = p", f"    r.v{k}^ += 1"])
            elif shape == "aliases":
                block.insert(0, f"alias_{i} :: proc(x: ^int) -> ^int {{ return x }}")
                block.extend(["    a0 := p", *(f"    a{k} := alias_{i}(a{k-1})" for k in range(1, 25)),
                              "    a24^ += 1"])
            while len(block) < 35:
                block.append(f"    p^ = (p^ * 31) ~ {i + len(block)}")
            rows.extend([*block, "    return p^", "}"])
        assert len(rows) == 1000
        (root / f"part_{file:04}.odin").write_bytes(("\n".join(rows)+"\n").encode())


def snapshot(source, dest):
    for folder, dirs, files in os.walk(source, onerror=raise_error):
        folder = Path(folder)
        dirs[:] = sorted(d for d in dirs if d not in (".git", ".odviser", "build")
                         and not linked(folder / d))
        for name in sorted(files):
            path = folder / name
            if name.endswith(".odin") and not linked(path):
                target = dest / path.relative_to(source)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(path.read_bytes())


def raise_error(error):
    raise error


def linked(path):
    return path.is_symlink() or getattr(path, "is_junction", lambda: False)()


def fingerprint(root):
    h = hashlib.sha256()
    files = lines = size = 0
    for path in sorted(root.rglob("*.odin"), key=lambda p: p.relative_to(root).as_posix()):
        data = path.read_bytes()
        files += 1
        lines += len(data.splitlines())
        size += len(data)
        h.update(path.relative_to(root).as_posix().encode() + b"\0" + hashlib.sha256(data).digest())
    if not files:
        raise ValueError(f"No Odin sources in {root}")
    return dict(sha256=h.hexdigest(), files=files, lines=lines, bytes=size)
