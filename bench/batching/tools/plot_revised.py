"""Figures for the revised batch prompt only (one live sweep), in the style of
plot_fallbacks.py / plot_latency_tokens.py.

  <out>_fallbacks : share of items re-run per item, by K (single column)
  <out>_latency   : run time of batched runs by K, with each program's K = 1 run time (single column)
  <out>_tokens    : tokens per run by K, overhead / prompt content / completion (two panels, full width)

Usage: python3 plot_revised.py <results_dir> <out_prefix> [size] [sweep[,sweep...]]
Defaults: size 50, sweep sweep-live-step6. Several sweeps, comma-separated, are combined:
for each (program, K), the last sweep listed that has rows for it supplies them, e.g.
  sweep-live-step7,sweep-live-step7-k1-k16
takes K = 2/4/8/all from Step 7b and K = 1 and K = 16 from the second sweep. The batch
sizes plotted are the K values in the data. The per-call overhead of each run is its
own calibrated one (prompt_tokens - prompt_tokens_adjusted), so sweeps calibrated at
different values (679 and 686) are split correctly.
Every figure includes the fallback calls: a run's tokens sum every logged call, and its
time is the whole program run.
"""
import csv
import sys
from collections import defaultdict

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.patches import Patch

RESULTS, OUT = sys.argv[1], sys.argv[2]
SIZE = sys.argv[3] if len(sys.argv) > 3 else "50"
SWEEPS = (sys.argv[4] if len(sys.argv) > 4 else "sweep-live-step6").split(",")
SWEEP = " + ".join(SWEEPS)

PROGRAMS = [("review_sentiment", "#257de0", "o", "-", -0.06),
            ("field_extract", "#f47230", "s", "--", 0.06)]
COL = (3.4, 2.7)

plt.rcParams.update({
    "font.size": 8.5, "axes.titlesize": 9, "axes.labelsize": 8.5,
    "xtick.labelsize": 8, "ytick.labelsize": 8, "legend.fontsize": 7.5,
    "pdf.fonttype": 42, "ps.fonttype": 42,
})

rows = {}
for sweep in SWEEPS:
    found = defaultdict(list)
    with open(f"{RESULTS}/{sweep}/sweep.csv") as f:
        for r in csv.DictReader(f):
            if r["size"] == SIZE:
                found[(r["program"], r["k"])].append(r)
    rows.update(found)   # a later sweep replaces an earlier one's rows for the same (program, K)
for key, v in rows.items():
    assert len(v) == 5, (key, len(v))


def k_key(k):
    return float("inf") if k == "all" else int(k)


BATCHED = sorted({k for _, k in rows if k != "1"}, key=k_key)
ALL_K = ["1"] + BATCHED
for prog, *_ in PROGRAMS:
    for k in ALL_K:
        assert (prog, k) in rows, (prog, k)
# per-call overhead of every run, as its sweep calibrated it
OVERHEADS = sorted({round((float(r["prompt_tokens"]) - float(r["prompt_tokens_adjusted"])) / float(r["calls"]))
                    for v in rows.values() for r in v})


def col(prog, k, field, scale=1.0):
    return [scale * float(r[field]) for r in rows[(prog, k)]]


def mean(v):
    return sum(v) / len(v)


def grid(ax, axis="both"):
    ax.grid(True, axis=axis, color="#d9d9d9", linewidth=0.7, zorder=0)
    ax.set_axisbelow(True)


def k_axis(ax, ks):
    ax.set_xticks(range(len(ks)))
    ax.set_xticklabels([f"K = {k}" for k in ks])
    ax.set_xlim(-0.4, len(ks) - 0.6)
    ax.set_xlabel("Batch size")


def errorbars(ax, field, scale=1.0, label=True):
    for prog, colour, marker, ls, dx in PROGRAMS:
        xs, m, lo, hi = [], [], [], []
        for i, k in enumerate(BATCHED):
            v = col(prog, k, field, scale)
            xs.append(i + dx)
            m.append(mean(v))
            lo.append(mean(v) - min(v))
            hi.append(max(v) - mean(v))
        ax.errorbar(xs, m, yerr=[lo, hi], color=colour, marker=marker, markersize=5.5,
                    linestyle=ls, linewidth=1.5, capsize=3, elinewidth=0.9,
                    markeredgecolor="white", markeredgewidth=0.7, zorder=3,
                    label=prog if label else None)


def save(fig, name):
    fig.savefig(f"{OUT}_{name}.pdf")
    fig.savefig(f"{OUT}_{name}.png", dpi=300)


# ---------- fallbacks ----------
fig, ax = plt.subplots(figsize=COL, constrained_layout=True)
errorbars(ax, "fallback_rate", 100)
k_axis(ax, BATCHED)
ax.set_ylim(-4, 104)
ax.set_yticks(range(0, 101, 20))
ax.set_ylabel(f"Items re-run (% of {SIZE})")
ax.legend(loc="upper left", frameon=True, framealpha=0.95, edgecolor="#bbbbbb")
grid(ax)
save(fig, "fallbacks")

# ---------- latency ----------
fig, ax = plt.subplots(figsize=(COL[0], 3.0), constrained_layout=True)
ymax = 0
for prog, colour, *_ in PROGRAMS:
    ax.axhline(mean(col(prog, "1", "latency_s")), color=colour, linestyle=":", linewidth=1.4, zorder=2)
    # the K = 1 line counts too: it can sit above every batched run
    ymax = max([ymax, mean(col(prog, "1", "latency_s"))] + [max(col(prog, k, "latency_s")) for k in BATCHED])
errorbars(ax, "latency_s", label=False)
k_axis(ax, BATCHED)
ax.set_ylim(0, ymax * 1.08)
ax.yaxis.set_major_locator(plt.MultipleLocator(5))
ax.set_ylabel(f"Run time (s), {SIZE} items")
grid(ax)
handles = [Line2D([], [], color=c, marker=m, linestyle=ls, linewidth=1.5, markersize=5.5,
                  markeredgecolor="white") for _, c, m, ls, _ in PROGRAMS]
handles += [Line2D([], [], color="#555555", marker="o", linestyle="-", linewidth=1.5, markersize=5,
                   markeredgecolor="white"),
            Line2D([], [], color="#555555", linestyle=":", linewidth=1.4)]
labels = [p for p, *_ in PROGRAMS] + ["batched", "per-item (K = 1)"]
fig.legend(handles, labels, loc="outside lower center", ncol=2, frameon=True, framealpha=0.95,
           edgecolor="#bbbbbb")
save(fig, "latency")

# ---------- tokens ----------
C_OVER, C_PROMPT, C_COMP = "#b7d4f5", "#257de0", "#f47230"
plt.rcParams.update({"font.size": 9, "axes.titlesize": 9.5, "axes.labelsize": 9,
                     "xtick.labelsize": 8.5, "ytick.labelsize": 8.5, "legend.fontsize": 8})
fig, axes = plt.subplots(1, 2, figsize=(7.0, 2.8), sharey=True, constrained_layout=True)
for ax, (prog, *_) in zip(axes, PROGRAMS):
    over, content, comp = [], [], []
    for k in ALL_K:
        o = mean([float(r["prompt_tokens"]) - float(r["prompt_tokens_adjusted"]) for r in rows[(prog, k)]])
        over.append(o)
        content.append(mean(col(prog, k, "prompt_tokens")) - o)
        comp.append(mean(col(prog, k, "completion_tokens")))
    x = list(range(len(ALL_K)))
    kw = dict(width=0.62, edgecolor="white", linewidth=1.0, zorder=3)
    ax.bar(x, over, color=C_OVER, **kw)
    ax.bar(x, content, bottom=over, color=C_PROMPT, **kw)
    ax.bar(x, comp, bottom=[a + b for a, b in zip(over, content)], color=C_COMP, **kw)
    ax.set_title(prog)
    ax.set_xticks(x)
    ax.set_xticklabels([f"K = {k}" for k in ALL_K])
    ax.set_xlabel("Batch size")
    ax.yaxis.set_major_formatter(plt.FuncFormatter(lambda v, _: f"{v / 1000:g}k"))
    grid(ax, "y")
axes[0].set_ylabel(f"Tokens per run, {SIZE} items")
fig.legend([Patch(color=C_OVER), Patch(color=C_PROMPT), Patch(color=C_COMP)],
           [f"Per-call overhead ({'/'.join(str(v) for v in OVERHEADS)} prompt tokens × calls)", "Prompt content",
            "Completion"],
           loc="outside lower center", ncol=3, frameon=True, framealpha=0.95, edgecolor="#bbbbbb")
save(fig, "tokens")
print("wrote", OUT + "_{fallbacks,latency,tokens}.{pdf,png} from", SWEEP)
