"""Print the fleet: each robot's shadow and its execution in a job (the newest job unless you name one).

    python fleet_table.py [JOB_ID]
"""
import sys

from botocore.exceptions import ClientError

import fleet


def latest_job():
    found = [j for page in fleet.iot.get_paginator("list_jobs").paginate() for j in page["jobs"]]
    return max(found, key=lambda j: (j["createdAt"], j["jobId"]))["jobId"] if found else None


def execution(job_id, thing):
    """(status, reason) of the robot's execution, or ('-', '') when the job did not target it."""
    try:
        e = fleet.iot.describe_job_execution(jobId=job_id, thingName=thing)["execution"]
    except ClientError as err:
        if err.response["Error"]["Code"] == "ResourceNotFoundException":
            return "-", ""
        raise
    return e["status"], e.get("statusDetails", {}).get("detailsMap", {}).get("reason", "")


def main(job_id=None):
    job_id = job_id or latest_job()
    if job_id:
        job = fleet.iot.describe_job(jobId=job_id)["job"]
        counts = {k[len("numberOf"):-len("Things")].lower(): v for k, v in job["jobProcessDetails"].items()}
        print(f"job {job_id}: {job['status']}  " + " ".join(f"{k}={v}" for k, v in counts.items() if v))
    else:
        print("no job yet")
    print(f"{'robot':8} {'battery':>7}  {'reported':9} {'desired':9} {'delta':9} {'execution':12} reason")
    for t in fleet.THINGS:
        s = fleet.get_state(t)
        status, reason = execution(job_id, t) if job_id else ("-", "")
        print(f"{t:8} {s['reported']['battery_pct']:>6}%  {s['reported']['policy']:9} "
              f"{s.get('desired', {}).get('policy', '-'):9} {s.get('delta', {}).get('policy', '-'):9} {status:12} {reason}")


if __name__ == "__main__":
    main(*sys.argv[1:2])
