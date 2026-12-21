"""Draw the synthetic flight (from the fixture, not from the tracker history) as a PNG.

Usage: python plot_flight.py [OUT.png]   (default: ../docs/diagrams/05-flight-map.png)
"""
import os
import sys

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import Rectangle  # noqa: E402

import flight  # noqa: E402

out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "docs", "diagrams", "05-flight-map.png")
pts = flight.generate(0)
(w, s), (e, n) = flight.DEMO_ZONE[0], flight.DEMO_ZONE[2]

fig, ax = plt.subplots(figsize=(10, 5), dpi=130)
ax.add_patch(Rectangle((w, s), e - w, n - s, facecolor="#f4c7c3", edgecolor="#b3261e", linewidth=1.5, zorder=1))
ax.text((w + e) / 2, n + 0.0003, "DEMO-ZONE (demo zone, not an airport)", ha="center", va="bottom", color="#b3261e", fontsize=10)
ax.plot([p["lon"] for p in pts], [p["lat"] for p in pts], color="#5f6368", linewidth=1, zorder=2)
for inside, color, label in ((False, "#1a73e8", "outside DEMO-ZONE"), (True, "#b3261e", "inside DEMO-ZONE")):
    sel = [p for p in pts if flight.inside_zone(p["lon"], p["lat"]) == inside]
    ax.scatter([p["lon"] for p in sel], [p["lat"] for p in sel], s=14, color=color, label=f"{label} ({len(sel)} points)", zorder=3)
high = [p for p in pts if p["alt_m"] > flight.ALT_LIMIT_M]
ax.scatter([p["lon"] for p in high], [p["lat"] for p in high], s=70, facecolors="none", edgecolors="#e37400", linewidths=1.5,
           label=f"alt_m > {flight.ALT_LIMIT_M} ({len(high)} points)", zorder=4)
ax.annotate("start", (pts[0]["lon"], pts[0]["lat"]), textcoords="offset points", xytext=(0, 10), ha="center", fontsize=9)
ax.annotate("end", (pts[-1]["lon"], pts[-1]["lat"]), textcoords="offset points", xytext=(0, 10), ha="center", fontsize=9)
ax.set_xlabel("longitude")
ax.set_ylabel("latitude")
ax.set_title(f"Synthetic flight over Ho Chi Minh City: {len(pts)} points, one every {flight.STEP_S} s")
ax.set_aspect(1 / 0.982, adjustable="datalim")  # 1 degree of longitude is about 0.98 of a degree of latitude here
ax.legend(loc="lower right", fontsize=8)
ax.grid(alpha=0.25)
fig.tight_layout()
fig.savefig(out)
print(out)
