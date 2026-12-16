"""Do our scores rank crops the way people do? GAIC has about 86 rated crops per photo.

  python3 audit/gaic.py train     1,036 photos, for tuning
  python3 audit/gaic.py test      200 photos, only for confirming a finished change

Run `swift build -c release` first. GAIC crops are large (about half the photo or more), so
this says nothing about small zoomed-in boxes.
"""
import collections, glob, os, statistics, subprocess, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DATA = os.path.join(ROOT, "datasets/gaic/GAIC")


def ranks(v):
    order, r, i = sorted(range(len(v)), key=v.__getitem__), [0.0] * len(v), 0
    while i < len(v):
        j = i
        while j < len(v) and v[order[j]] == v[order[i]]: j += 1
        for k in order[i:j]: r[k] = (i + j - 1) / 2
        i = j
    return r


def spearman(a, b):
    a, b = ranks(a), ranks(b)
    if len(set(a)) < 2 or len(set(b)) < 2: return 0.0
    return statistics.correlation(a, b)


def size(path):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], capture_output=True, text=True).stdout.split()
    return int(out[-3]), int(out[-1])


def main(split):
    human, lines, areas = collections.defaultdict(list), [], collections.defaultdict(list)
    for path in sorted(glob.glob(f"{DATA}/images/{split}/*.jpg")):
        name, (w, h) = os.path.basename(path), size(path)
        for row in open(f"{DATA}/annotations/{name[:-4]}.txt"):
            y1, x1, y2, x2, s = map(float, row.split())
            if s < 0: continue  # not rated
            human[name].append(s)
            areas[name].append((x2 - x1) * (y2 - y1) / w / h)
            lines.append(f"{name} {x1 / w} {y1 / h} {(x2 - x1) / w} {(y2 - y1) / h}")
    out = subprocess.run([f"{ROOT}/.build/release/score-photos", "--crops", f"{DATA}/images/{split}"],
                         input="\n".join(lines), capture_output=True, text=True, check=True).stdout.splitlines()
    columns, ours = out[0].split("\t"), collections.defaultdict(lambda: collections.defaultdict(list))
    for line in out[1:]:
        row = line.split("\t")
        for c, v in zip(columns[2:], row[2:]): ours[c][row[0]].append(float(v))
    ours["(crop size only)"] = areas
    assert all(len(ours["score"][n]) == len(human[n]) for n in human)
    print(f"{split}: {len(human)} photos, {len(lines)} crops, areas {min(map(min, areas.values())):.0%} to 100%")
    print(f"{'':18}{'rank match':>11}{'top pick in':>13}{'top pick':>10}")
    print(f"{'':18}{'(-1..1)':>11}{'best 10':>13}{'gain':>10}")
    for c, v in ours.items():
        rho, top, gain = [], [], []
        for n, h in human.items():
            rho.append(spearman(v[n], h))
            best = max(v[n]); picks = [i for i, x in enumerate(v[n]) if x == best]  # ties share the credit
            cut = sorted(h)[-10]
            top.append(sum(h[i] >= cut for i in picks) / len(picks))
            gain.append(statistics.mean(h[i] for i in picks) - statistics.mean(h))
        print(f"{c:18}{statistics.mean(rho):11.3f}{statistics.mean(top):13.0%}{statistics.mean(gain):10.2f}")
    chance = statistics.mean(sum(x >= sorted(h)[-10] for x in h) / len(h) for h in human.values())
    print(f"{'(random pick)':18}{0:11.3f}{chance:13.0%}{0:10.2f}")


assert spearman([1, 2, 3], [2, 4, 9]) > 0.999 and spearman([1, 2, 3], [3, 2, 1]) < -0.999
main(sys.argv[1])
