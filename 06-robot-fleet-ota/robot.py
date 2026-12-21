"""One simulated walking robot. Takes the next pending job, checks the policy file, reports back.

    python robot.py duck-03 [--fail]

--fail makes the new policy "fail to boot". The robot then reports FAILED and keeps its old policy:
it never touches `reported` unless the new policy booted.
"""
import hashlib
import json
import os
import sys

import requests

import fleet


def run(thing, fail=False):
    """Handle one pending job. Returns (status, reason), or None when nothing is pending."""
    execution = fleet.jobs.start_next_pending_job_execution(thingName=thing).get("execution")
    if not execution:
        return None
    doc = json.loads(execution["jobDocument"])
    status, reason = "SUCCEEDED", ""
    try:
        r = requests.get(doc["url"], verify=os.environ.get("AWS_CA_BUNDLE", True), timeout=10)
        r.raise_for_status()
        digest = hashlib.sha256(r.content).hexdigest()
        if digest != doc["sha256"]:
            status, reason = "FAILED", f"sha256 mismatch: expected {doc['sha256'][:12]}, got {digest[:12]}"
        elif fail or not r.content.startswith(b"FAKE-ONNX"):  # the lab's "policy boots" check
            status, reason = "FAILED", "policy failed to boot, kept the old one"
    except requests.RequestException as e:  # not str(e): it would copy the signed URL into the status
        code = getattr(e.response, "status_code", None)
        status, reason = "FAILED", f"download failed: {'HTTP ' + str(code) if code else type(e).__name__}"
    if status == "SUCCEEDED":
        fleet.put_state(thing, reported={"policy": doc["policy"]})
    fleet.jobs.update_job_execution(
        thingName=thing, jobId=execution["jobId"], status=status,
        statusDetails={"reason": reason} if reason else {})
    return status, reason


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--fail"]
    if len(args) != 1:
        sys.exit(__doc__)
    result = run(args[0], fail="--fail" in sys.argv)
    print(f"{args[0]}: " + (" ".join(filter(None, result)) if result else "no pending job"))
