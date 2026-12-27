"""Generate standalone Odin call graphs and independent per-parameter answers."""
import argparse
from collections import defaultdict, deque
import json
from pathlib import Path
import random

SHAPES = ("chain", "diamond", "cycle", "fanout")


def graph(shape, size):
    """Size counts forwarding hops, diamonds, cycle members or fan-out arms."""
    if size < 1 or shape not in SHAPES:
        raise ValueError("expected a known shape and positive size")
    edges = {"leaf": []}
    for i in range(size):
        name = f"step_{i}"
        previous = f"step_{i-1}" if i else "leaf"
        if shape == "chain":
            edges[name] = [previous]
        elif shape == "diamond":
            edges[name] = [f"left_{i}", f"right_{i}"]
            edges[f"left_{i}"] = [previous]
            edges[f"right_{i}"] = [previous]
        elif shape == "cycle":
            edges[name] = [f"step_{(i+1) % size}"]
            if not i:
                edges[name].append("leaf")
        else:
            edges.setdefault("root", []).append(name)
            edges[name] = ["leaf"]
    return edges


def generate_effects(root, shape, size, writes=True, seed=None):
    edges = graph(shape, size)
    callers = defaultdict(list)
    for name, children in edges.items():
        for child in children:
            callers[child].append(name)
    # Distance to the nearest store in the graph specification, independent
    # of declaration order, syntax, and the State analyzer.
    distance = {"leaf": 0} if writes else {}
    pending = deque(distance)
    while pending:
        child = pending.popleft()
        for name in callers[child]:
            if name not in distance:
                distance[name] = distance[child] + 1
                pending.append(name)

    order = list(edges)
    if seed is not None:
        random.Random(seed).shuffle(order)
    lines = ["package state_graph", "Player :: struct { health: int }"]
    answers = {}
    for name in order:
        children = edges[name]
        lines.append(f"{name} :: proc(p: ^Player, depth: int) {{")
        if children:
            lines.append("    q := p")
            lines.append("    if depth > 0 {")
            lines.extend(f"        {child}(q, depth-1)" for child in children)
            lines.append("    }")
        else:
            lines.append("    p.health += 1" if writes else "    _ = p.health")
        lines.append("}")
        label = "Read_Only" if name not in distance else "Direct" if name == "leaf" else "Indirect"
        answers[name] = dict(position=0, formal="p", label=label, hops=distance.get(name),
                             path="health" if name in distance else "", calls=children)
    root.mkdir(parents=True, exist_ok=True)
    # Refuse to mix generated cases with other sources in a project.
    if any(root.iterdir()):
        raise ValueError("choose an empty output directory")
    (root / "graph.odin").write_bytes(("\n".join(lines)+"\n").encode())
    report = dict(shape=shape, size=size, writes=writes, seed=seed, expected=answers)
    (root / "expected.json").write_bytes((json.dumps(report, sort_keys=True)+"\n").encode())
    return answers


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("shape", choices=SHAPES)
    parser.add_argument("size", type=int)
    parser.add_argument("--read-only", action="store_true", help="replace the leaf store with a read")
    parser.add_argument("--seed", type=int, help="shuffle declarations deterministically")
    args = parser.parse_args()
    generate_effects(args.output, args.shape, args.size, not args.read_only, args.seed)
