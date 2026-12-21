"""Operator side: send a policy version to the whole fleet, or put the fleet back on one.

    python rollout.py walk-v2                  # desired state + a job for the group `ducks`
    python rollout.py walk-v3 --sha256 HEX     # lie about the hash, to see robots refuse the file
    python rollout.py --restore walk-v2        # desired back to walk-v2; a job only for robots not on it
"""
import argparse
import hashlib
import json
import time

import fleet

# Cancel the job once 4 robots have executed and FAILED is at least 35% of them. With the lab's schedule
# (2 succeed, then 2 fail) the first failure is 1 of 3 finished (33%) and the second is 2 of 4 (50%), or 2 of
# the 5 targets (40%) if you count that way, so only the second failure aborts, however the docs' ratio is read.
ABORT = {"criteriaList": [{"failureType": "FAILED", "action": "CANCEL",
                           "thresholdPercentage": 35, "minNumberOfExecutedThings": 4}]}
# At most 2 robots notified per minute. The emulator ignores it (see README).
ROLLOUT = {"maximumPerMinute": 2}


def thing_arn(thing):
    return fleet.iot.describe_thing(thingName=thing)["thingArn"]


def create_job(prefix, version, targets, sha256=None, url_expires=3600, guarded=True):
    key = f"{version}.onnx"
    body = fleet.s3.get_object(Bucket=fleet.BUCKET, Key=key)["Body"].read()
    # The operator signs the URL now, because the emulator does not fill in the job-document placeholder.
    # It has to stay valid for the whole rollout, so this is not a short-lived URL.
    url = fleet.s3.generate_presigned_url(
        "get_object", Params={"Bucket": fleet.BUCKET, "Key": key}, ExpiresIn=url_expires)
    job_id = f"{prefix}-{time.strftime('%Y%m%dT%H%M%S', time.gmtime())}-{version}"
    extra = {"jobExecutionsRolloutConfig": ROLLOUT, "abortConfig": ABORT} if guarded else {}
    fleet.iot.create_job(
        jobId=job_id, targets=targets, **extra,
        document=json.dumps({"operation": "update-policy", "policy": version, "url": url,
                             "sha256": sha256 or hashlib.sha256(body).hexdigest()}))
    return job_id


def start(version, **kw):
    for t in fleet.THINGS:
        fleet.put_state(t, desired={"policy": version})
    group = fleet.iot.describe_thing_group(thingGroupName=fleet.GROUP)["thingGroupArn"]
    return create_job("rollout", version, [group], **kw)


def restore(version):
    """Desired back to `version` for everyone; a job only for the robots that run something else."""
    for t in fleet.THINGS:
        fleet.put_state(t, desired={"policy": version})
    stale = [t for t in fleet.THINGS if fleet.get_state(t)["reported"]["policy"] != version]
    return create_job("restore", version, [thing_arn(t) for t in stale], guarded=False) if stale else None


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("version", nargs="?")
    p.add_argument("--restore", metavar="VERSION")
    p.add_argument("--sha256")
    p.add_argument("--url-expires", type=int, default=3600, metavar="SECONDS")
    a = p.parse_args()
    if a.restore:
        print(restore(a.restore) or f"nothing to do, every robot already runs {a.restore}")
    elif a.version:
        print(start(a.version, sha256=a.sha256, url_expires=a.url_expires))
    else:
        p.error("give a version or --restore VERSION")
