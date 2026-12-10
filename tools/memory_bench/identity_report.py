"""Validate paired identity runs and retain the measurements behind the report."""
import argparse
import json
from pathlib import Path
from statistics import median

from run import compare_cache


def read(path):
    with path.open() as stream:
        header = json.loads(next(stream))
        cases = {}
        for line in stream:
            r = json.loads(line)
            key = r["case"], r["repeat"]
            if key in cases or r["status"] != "ok":
                raise ValueError((key, r["status"]))
            cases[key] = r
    return header, cases


def sample(r):
    edit = r["edited"]
    count = edit["counts"]
    t = edit["times_ns"]
    return dict(
        cold_ms=r["published_ns"][0]/1e6, edit_ms=r["published_ns"][1]/1e6,
        ready_ms=edit["complete_ns"]/1e6, index_ms=t["index"]/1e6,
        cold_scan_us=r["scans"][0][0]/1e3, scan_us=r["scans"][1][0]/1e3,
        peak_bytes=r["peak_bytes"], retained_bytes=edit["retained_rss_bytes"],
        cache_bytes=r["cache_bytes"], forward=count["rows_forward_shared"],
        backward=count["rows_backward_shared"], paired=count["row_links_avoided"],
        **{k: count.get(k) for k in ("row_translated","row_translated_arcs","row_identity_bytes",
                                    "row_bytes","row_obsolete_bytes","row_ambiguous","row_rejected")},
        **{k+"_us": t.get(k,0)/1e3 if "row_identity" in t or k=="row_freeze" else None
           for k in ("row_identity","row_rebind","row_shift","row_freeze")},
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("reference","candidate","output"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    old, a = read(args.reference)
    new, b = read(args.candidate)
    if old.get("verify_graph") or new.get("verify_graph"):
        raise ValueError("verification runs cannot be used for timings")
    if not a or a.keys()!=b.keys() or old["hardware"]!=new["hardware"] or old["flags"]!=new["flags"]:
        raise ValueError("unpaired measurements")
    cases = {}
    for key in sorted(a):
        case, i = key
        r, s = a[key], b[key]
        info = cases.setdefault(case, dict(before=r["before"],after=r["after"],runs=[]))
        for field in ("before","after"):
            if info[field]!=s[field] or r[field]!=s[field]:
                raise ValueError((key,field))
        for phase in ("initial","edited"):
            drift = compare_cache(r[phase],s[phase])
            if drift:
                raise ValueError((key,phase,drift))
        run = dict(repeat=i,reference=sample(r),candidate=sample(s))
        for label, result in (("reference",r),("candidate",s)):
            run[label]["digests"] = [str(x[1]) for x in result["scans"]]
        info["runs"].append(run)
    for name, info in cases.items():
        runs = info["runs"]
        digests = {tuple(x["candidate"]["digests"]) for x in runs}
        if len(digests)!=1:
            raise ValueError((name,"unstable candidate graph scans"))
        info["same_order_as_reference"] = all(x["reference"]["digests"]==x["candidate"]["digests"] for x in runs)
        print(name, "same order", info["same_order_as_reference"])
        for label in ("reference","candidate"):
            print(label, {k: round(median(x[label][k] for x in runs),3)
                          for k,v in runs[0][label].items() if isinstance(v,(float,int))})
    with args.output.open("x") as f:
        json.dump(dict(reference=old,candidate=new,cases=cases),f,indent=2)
        f.write("\n")


if __name__=="__main__":
    main()
