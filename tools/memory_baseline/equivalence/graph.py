"""Bounded ordered comparison for the headless app capture."""
from contextlib import ExitStack
import heapq
import struct
import tempfile

WORD = struct.Struct("@n")
EDGE = struct.Struct("@6n")


def verify_reverse(folder, chunk=131072):
    """Independently require a reversed occurrence for each forward link.

    Keep duplicates. Spill sorted runs rather than retaining a Python object
    for every edge. The staged Odin writer uses the same native word width.
    """
    def records(file):
        while data := file.read(EDGE.size):
            yield data

    def direction(file, reverse, stack):
        # Merge groups of 24 runs. Bound file descriptors without repeatedly
        # rewriting all preceding runs on every new chunk.
        levels = []
        def spill(items):
            run = stack.enter_context(tempfile.TemporaryFile())
            run.write(b"".join(sorted(items)))
            run.seek(0)
            for level in levels:
                level.append(run)
                if len(level)<24:
                    return
                joined = stack.enter_context(tempfile.TemporaryFile())
                joined.writelines(heapq.merge(*(records(r) for r in level)))
                for prior in level:
                    prior.close()
                level.clear()
                joined.seek(0)
                run = joined
            levels.append([run])

        while True:
            batch = []
            for _ in range(chunk):
                data = file.read(EDGE.size)
                src, dst, call, path, kind, evidence = EDGE.unpack(data)
                if src == 0:
                    if data != EDGE.pack(0, reverse, 0, 0, 0, 0):
                        raise ValueError("invalid graph delimiter")
                    return heapq.merge(*(records(r) for level in levels for r in level), sorted(batch))
                if not (0 < src <= limit and 0 < dst <= limit):
                    raise ValueError(("invalid graph endpoints", src, dst))
                batch.append(EDGE.pack(dst, src, -call, path, kind, evidence) if reverse else data)
            spill(batch)

    with (folder/"bound.graph").open("rb") as f, ExitStack() as stack:
        limit, = WORD.unpack(f.read(WORD.size))
        forward = direction(f, False, stack)
        backward = direction(f, True, stack)
        while True:
            left, right = next(forward, None), next(backward, None)
            if left != right:
                raise ValueError(("unpaired graph occurrence", EDGE.unpack(left) if left else None,
                                  EDGE.unpack(right) if right else None))
            if left is None:
                return


def compare_graph(clean, actual, label, *, check_reverse=True):
    with (clean/"bound.graph").open("rb") as a, (actual/"bound.graph").open("rb") as b:
        offset = 0
        last = b""
        while True:
            left, right = a.read(1 << 20), b.read(1 << 20)
            if left != right:
                j = next((i for i,(x,y) in enumerate(zip(left,right)) if x != y), min(len(left),len(right)))
                raise ValueError(f"{label} graph byte {offset+j}: {left[j:j+32].hex()} != {right[j:j+32].hex()}")
            if not left:
                if not last.endswith(b"graph-end"):
                    raise ValueError(f"{label} truncated graph")
                break
            last = last[-9:]+left[-9:]
            offset += len(left)
    if check_reverse:
        verify_reverse(clean)
    return offset
