"""Compare our rules with CADB, where people labeled whole photos by composition type.

  python3 audit/cadb.py sample            pick the fixed sample (writes audit/cadb-sample.txt once)
  .build/release/score-photos --whole datasets/cadb/sample > out/cadb-sample.tsv
  python3 audit/cadb.py report out/cadb-sample.tsv

Photos are already framed, so never tune crop sizes or zoom on them.
"""
import collections, csv, json, os, random, statistics, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DATA = os.path.join(ROOT, "datasets/cadb/CADB_Dataset")
MANIFEST = os.path.join(ROOT, "audit/cadb-sample.txt")
OURS = {"center": "Center", "symmetric": "Center", "rule_of_thirds": "Thirds", "horizontal": "Horizon", "diagonal": "Diagonal",
        "vanishing_point": "Leading lines", "vertical": "Verticals"}
labels = json.load(open(f"{DATA}/composition_elements.json"))
mean = {k: v["mean"] for k, v in json.load(open(f"{DATA}/composition_scores.json")).items()}


def sample():
    """15 photos per type (score 3+ first), all 18 'none' photos, 12 photos scored 1.6 or less."""
    if not os.path.exists(MANIFEST):
        rng, chosen = random.Random(1), []
        order = sorted(labels)
        rng.shuffle(order)
        types = collections.Counter(t for v in labels.values() for t in v if t != "none")
        for t in sorted(types, key=types.get):  # rare types first
            pool = [p for p in order if t in labels[p] and p not in chosen]
            chosen += sorted(pool, key=lambda p: mean[p] < 3)[:13 if t == "radial" else 15]
        chosen += [p for p in order if "none" in labels[p] and p not in chosen]
        chosen += [p for p in order if mean[p] <= 1.6 and p not in chosen][:12]
        open(MANIFEST, "w").write("\n".join(chosen) + "\n")
    target = os.path.join(ROOT, "datasets/cadb/sample")
    os.makedirs(target, exist_ok=True)
    names = open(MANIFEST).read().split()
    for n in names:
        if not os.path.lexists(f"{target}/{n}"):
            os.symlink(os.path.abspath(f"{DATA}/images/{n}"), f"{target}/{n}")
    print(len(names), "photos")


def auc(yes, no):
    """Chance that a photo with the label scores higher than one without it. 0.5 is a coin flip."""
    ranked = sorted([(v, 1) for v in yes] + [(v, 0) for v in no])
    total, i = 0.0, 0
    while i < len(ranked):
        j = i
        while j < len(ranked) and ranked[j][0] == ranked[i][0]: j += 1
        total += (i + j + 1) / 2 * sum(y for _, y in ranked[i:j])
        i = j
    return (total - len(yes) * (len(yes) + 1) / 2) / (len(yes) * len(no))


def report(path, cut=0.55):
    rows = {r["file"]: r for r in csv.DictReader(open(path), delimiter="\t")}
    print(f"{len(rows)} photos. 'caught' = whole photo scores {cut}+, the app's bar for showing a box.\n")
    print(f"{'people say':17}{'n':>5}{'caught':>8}{'right rule':>11}   shown as")
    groups = collections.defaultdict(list)
    for f, r in rows.items():
        for t in labels[f]: groups[t].append(r)
        if mean[f] <= 2: groups["(score 2 or less)"].append(r)
        if mean[f] >= 3.5: groups["(score 3.5+)"].append(r)
    for t, g in sorted(groups.items(), key=lambda x: -len(x[1])):
        hit = [r for r in g if float(r["score"]) >= cut]
        shown = collections.Counter(r["label"] for r in hit)
        right = f"{shown[OURS[t]] / len(g):.0%}" if t in OURS else "-"
        print(f"{t:17}{len(g):5}{len(hit) / len(g):8.0%}{right:>11}   {dict(shown)}")
    boxes = collections.Counter(b for r in rows.values() for b in (r["searchBoxes"] or "").split(",") if b)
    print(f"\nBoxes the app would draw: {dict(boxes.most_common())}, none on {sum(not r['searchBoxes'] for r in rows.values()) / len(rows):.0%}")
    print("\nDoes each rule's own score separate its type from the rest? (0.5 = coin flip)")
    for t, rule in OURS.items():
        yes = [float(r[rule]) for f, r in rows.items() if t in labels[f]]
        no = [float(r[rule]) for f, r in rows.items() if t not in labels[f]]
        if yes and no: print(f"  {rule:13} for {t:15} {auc(yes, no):.2f}   applies to {sum(v >= 0 for v in yes) / len(yes):.0%} of them")
    good = [float(r["score"]) for f, r in rows.items() if mean[f] >= 3.5]
    bad = [float(r["score"]) for f, r in rows.items() if mean[f] <= 2]
    if good and bad: print(f"  total score, good photos against weak ones: {auc(good, bad):.2f}")
    print("\nSubject detection: distance from the subject people marked to our nearest one (share of photo)")
    for t in ("center", "rule_of_thirds", "golden_ratio"):
        d = []
        for f, r in rows.items():
            boxes = [[float(v) for v in s.split(",")] for s in r["subjects"].split(";") if s]
            for x1, y1, x2, y2 in labels[f].get(t, []):
                cx, cy = (x1 + x2) / 2 / float(r["width"]), (y1 + y2) / 2 / float(r["height"])
                d.append(min((((x + w / 2 - cx) ** 2 + (y + h / 2 - cy) ** 2) ** 0.5 for x, y, w, h in boxes), default=1))
        if d: print(f"  {t:15} median {statistics.median(d):.2f}, within 0.1: {sum(v <= 0.1 for v in d) / len(d):.0%}")


assert auc([2, 3], [0, 1]) == 1 and auc([1], [1]) == 0.5
sample() if sys.argv[1] == "sample" else report(sys.argv[2])
