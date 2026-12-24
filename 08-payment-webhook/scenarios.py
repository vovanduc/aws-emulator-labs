"""Run the three sources of duplicates in both modes and print what came out.

Usage: scenarios.py [retry] [batch] [race]   (no argument runs all three and prints the summary table)
"""
import sys
import time

import lab

parts = sys.argv[1:] or ["retry", "batch", "race"]
run_id, results, started = lab.new_run_id(), {}, time.monotonic()
try:
    for mode in ("naive", "fixed"):
        print(f"\n################ MODE={mode}")
        row = []
        if "retry" in parts:
            retry = lab.gateway_retry(mode, mode[0] + run_id)
            print(f"gateway sends one payment 3 times: {retry['runs']} runs, +{retry['points']} points")
            row.append(retry["points"])
        if "batch" in parts:
            batch = lab.batch(mode, mode[0] + run_id[:6])
            print("batch of 10 with one webhook for a missing order:")
            lab.print_batch(batch)
            print(f"+{batch['points']} points of 9, {len(batch['dead'])} messages in the DLQ")
            row += [batch["points"], len(batch["dead"]), sum(r["runs"] for r in batch["table"])]
        if "race" in parts:
            race = lab.race(mode, mode[0] + run_id)
            print(f"two runs of one payment at once: +{race['points']} points (10 expected)")
            row.append(race["points"])
        results[mode] = row
finally:
    lab.set_mode("fixed")  # the deploy default

if len(parts) == 3:
    print(f"\n{'':<44}{'expected':>9}{'naive':>7}{'fixed':>7}")
    for label, expected, naive, fixed in zip(
            ["points after 3 sends of one payment", "batch: points credited (9 good payments)",
             "batch: messages in the DLQ (1 bad message)", "batch: message runs in total", "race: points for one payment"],
            [12, 9, 1, 12, 10], results["naive"], results["fixed"]):
        print(f"{label:<44}{expected:>9}{naive:>7}{fixed:>7}")
print(f"\nscenarios took {time.monotonic() - started:.0f} s")
