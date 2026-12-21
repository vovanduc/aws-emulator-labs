"""Synthetic drone flight over Ho Chi Minh City. No real flight data, no real no-fly rules.

DEMO-ZONE is a rectangle I drew for this lab. It is not an airport and not an official zone.
The flight is a straight line from west to east through the rectangle, one sample every 2 s,
with a stretch above 120 m before the zone and another one inside it. 120 m is the lab's
own alert threshold.
"""
from math import cos, radians

# (lon, lat) corners, counter-clockwise, closed ring; AWS wants the exterior ring counter-clockwise
DEMO_ZONE = [[106.700, 10.776], [106.706, 10.776], [106.706, 10.780], [106.700, 10.780], [106.700, 10.776]]
ALT_LIMIT_M = 120
STEP_S = 2
SPEED_MS = 12.0
START = (106.690, 10.7745)  # lon, lat: west of the zone, near District 1
END = (106.716, 10.7815)    # east of the zone


def inside_zone(lon, lat):
    (w, s), (e, n) = DEMO_ZONE[0], DEMO_ZONE[2]
    return w <= lon <= e and s <= lat <= n


def altitude(i):
    """Deterministic profile: climb to 80 m, two stretches above the limit, then come down."""
    if 20 <= i < 28:
        return 125.0 + i - 20          # 8 samples, 125..132 m, before the zone
    if 48 <= i < 52:
        return 140.0 - 2 * (i - 48)    # 4 samples, 140..134 m, inside the zone
    return min(80.0, 30.0 + 2.5 * i) if i < 70 else max(20.0, 80.0 - 3.0 * (i - 70))


def generate(start_ts):
    """Return the telemetry messages, one per 2 s, with `ts` counted from start_ts (epoch seconds)."""
    dlon = (END[0] - START[0]) * 111_320 * cos(radians(START[1]))
    dlat = (END[1] - START[1]) * 110_540
    length_m = (dlon ** 2 + dlat ** 2) ** 0.5
    n = int(length_m / (SPEED_MS * STEP_S)) + 1
    points = []
    for i in range(n):
        f = i / (n - 1)
        points.append({
            "ts": start_ts + i * STEP_S,
            "lat": round(START[1] + f * (END[1] - START[1]), 6),
            "lon": round(START[0] + f * (END[0] - START[0]), 6),
            "alt_m": altitude(i),
            "speed_ms": SPEED_MS,
            "battery_pct": round(100 - 0.2 * i, 1),
        })
    return points


if __name__ == "__main__":
    pts = generate(0)
    inside = [p for p in pts if inside_zone(p["lon"], p["lat"])]
    print(f"{len(pts)} points, {pts[-1]['ts']} s; inside DEMO-ZONE: {len(inside)} "
          f"(ts {inside[0]['ts']}..{inside[-1]['ts']}); alt_m > {ALT_LIMIT_M}: "
          f"{sum(p['alt_m'] > ALT_LIMIT_M for p in pts)}")
