"""Strict comparison of the headless app's ordered observations."""
from collections import Counter
import hashlib
import json


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), sort_keys=True,
                      allow_nan=False)


def digest(obj):
    return hashlib.sha256(encode(obj).encode()).hexdigest()


def unique(pairs):
    result = {}
    for k, v in pairs:
        if k in result:
            raise ValueError("duplicate JSON key: "+k)
        result[k] = v
    return result


def paths(value, roots):
    if isinstance(value, list):
        return [paths(x, roots) for x in value]
    if isinstance(value, dict):
        return {k: paths(v, roots) for k, v in value.items()}
    if isinstance(value, str):
        for root, label in roots:
            for suffix in ("/", "\\"):
                value = value.replace(root+suffix, label+"/")
            if value == root:
                value = label
    return value


def anchors(sites, symbols):
    # A declaration can have many analysis instances. Intern only navigation
    # payloads. Occurrence lists, query rows and step order remain intact.
    names = [None]
    for s in sites:
        name = f'{s["file"]}:{s["line"]}:{s["column"]} {s["procedure"]} {digest(s)[:16]}'
        if symbols.setdefault(name, s) != s:
            raise ValueError("site key collision")
        names.append(name)
    return names


def resolve(obj, names, fields, lists=()):
    if isinstance(obj, list):
        return [resolve(v, names, fields, lists) for v in obj]
    if not isinstance(obj, dict):
        return obj
    out = {}
    for k, v in obj.items():
        if k in fields and type(v) is int:
            if not 0 <= v < len(names):
                raise ValueError(f"bad site reference {k}={v}")
            out[k] = names[v]
        elif k in lists:
            if not isinstance(v, list) or any(type(i) is not int or not 0 <= i < len(names) for i in v):
                raise ValueError(f"bad site list {k}")
            out[k] = [names[i] for i in v]
        else:
            out[k] = resolve(v, names, fields, lists)
    return out


SITES = {"site","declaration","caller","branch","release_condition","replacement",
         "implementation","related","use","entry","call","handoff","insertion","support","release"}
REPORT = {"site","caller","allocation_site","caller_site","allocator_site","reset_site",
          "last_supported_site"}


def parse(data, roots):
    tables, symbols, views = {}, {}, []
    records = []
    for line in data.decode("utf8").split("\n"):
        if not line.strip():
            continue
        tag, payload = line.split(" ", 1)
        records.append((tag, json.loads(payload, object_pairs_hook=unique)))
    if not records or records[-1] != ("finished", {"ok": True}):
        raise ValueError("missing end marker")
    if [k for k, _ in records].count("dictionary") != 1 or records[-2][0] != "dictionary":
        raise ValueError("missing observation dictionary")
    if records[0][0] != "execution":
        raise ValueError("missing execution provenance")
    dictionary = paths(records[-2][1], roots)
    names = anchors(dictionary["sites"], symbols)
    for tag, raw in records[1:-2]:
        row = paths(raw, roots)
        if tag == "view":
            views.append({})
        if tag == "report":
            refs = anchors(row.pop("sites"), symbols)
            row = resolve(row, refs, REPORT, {"caller_chain"})
        else:
            fields = SITES - {"release", "related", "entry"}
            lists = {"chain","uses"}
            if tag == "warnings":
                fields = fields | {"related"}
            if tag == "clones":
                fields = fields | {"release"}
            if tag == "view":
                fields = fields | {"entry"}
            if tag == "async":
                fields = fields | {"target"}
            if tag == "indirect":
                lists |= {"targets","external","callbacks"}
            if tag == "bookkeeping":
                lists |= {"growth","destroy"}
            if tag == "fates":
                fields = fields | {"top"}
            if tag == "borrows":
                fields = fields | {"owner"}
            row = resolve(row, names, fields, lists)
        dest = views[-1] if views else tables
        dest.setdefault(tag, []).append(row)
    if not tables.get("declarations") or not views or len(tables.get("analysis", [])) != 1:
        raise ValueError("empty or missing analysis")
    for v in views:
        if any(len(v.get(k, [])) != 1 for k in ("view","report","map","remainder")):
            raise ValueError("incomplete view capture")
        if v["report"][0]["error"]:
            raise ValueError(v["report"][0]["error"])
    if sum(a["outcomes"] for a in tables.get("allocations", [])) != len(tables.get("outcomes", [])):
        raise ValueError("missing allocation outcomes")
    return (dict(tables, views=views, sites=symbols, decisions=dictionary["decisions"]),
            records[0][1])


def coverage(snapshot):
    reasons, uncertainty, probes = Counter(), Counter(), Counter()
    for v in snapshot["views"]:
        limits = v["report"][0]["limits"]
        for key in ("overview","conditions","points","reset_discovery","ordered_allocations",
                    "ownership_observations","async_handoffs","borrow_queries","summarized_loops",
                    "summarized_containers"):
            if limits[key]:
                reasons[key] += int(limits[key])
        for key in ("allocator","returned_values","type_resolution","handoffs","interrupted"):
            if limits.get(key):
                reasons[key] += 1
        view = v["view"][0]
        if view["incomplete"] or limits.get("scope"):
            reasons["scope"] += 1
        if view.get("uncertain"):
            uncertainty["scope"] += len(view["uncertain"])
        for p in v["report"][0]["paths"]:
            if p["stop"] in ("Search_Limit","Invalid_Selection") or p["outcome_limited"] or p["ordering_limited"]:
                reasons["report_path"] += 1
    for table, rows in snapshot.items():
        if table in ("views","sites","decisions"):
            continue
        for r in rows:
            if r.get("budget_probe"):
                probes[r["stop"]] += 1
                continue
            if any(r.get(k) for k in ("limited","order_limited","allocator_limited","conditions_limited",
                                      "partial","widened_loops")) or r.get("result", {}).get("limited"):
                reasons[table] += 1
            lifetime = r.get("lifetime", {})
            if lifetime.get("state") == "Incomplete" or lifetime.get("stop") == "Search_Limit":
                reasons["lifetime"] += 1
            if table == "transitions" and r.get("kind") == "Unresolved":
                if "limit" in r["detail"].lower():
                    reasons["handoff"] += 1
                else:
                    uncertainty["handoff"] += 1
            if table == "proofs":
                stop = r["stop"]
                if stop in ("Search_Limit","Invalid_Selection"):
                    reasons[stop] += 1
                elif stop not in ("Complete","No_Release_Observed","Allocator_Managed"):
                    uncertainty[stop] += 1
    return dict(limits=dict(reasons), uncertainty=dict(uncertainty), probes=dict(probes))


def differences(before, after, pointer="", context=None):
    """JSON Pointer locations plus both values. No set or subsequence matching."""
    if type(before) is type(after) is dict:
        anchor = {k: before[k] for k in ("site","caller","query","kind","section","title","declaration")
                  if k in before and before[k] is not None}
        for key in sorted(before.keys() | after.keys()):
            loc = pointer+"/"+key.replace("~","~0").replace("/","~1")
            if key not in before:
                yield dict(path=loc, change="added", after=after[key], context=anchor or context)
            elif key not in after:
                yield dict(path=loc, change="removed", before=before[key], context=anchor or context)
            else:
                yield from differences(before[key], after[key], loc, anchor or context)
    elif type(before) is type(after) is list:
        for i in range(max(len(before), len(after))):
            loc = f"{pointer}/{i}"
            if i >= len(before):
                yield dict(path=loc, change="added", after=after[i], context=context)
            elif i >= len(after):
                yield dict(path=loc, change="removed", before=before[i], context=context)
            else:
                yield from differences(before[i], after[i], loc, context)
    elif type(before) is not type(after) or before != after:
        yield dict(path=pointer, change="changed", before=before, after=after, context=context)

