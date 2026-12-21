"""Rollouts on the simulated fleet. Each test starts from a reset fleet: all robots on walk-v1, no jobs.

Needs a running emulator with the lab deployed:
    source emulator/env.sh PORT && 06-robot-fleet-ota/deploy.sh && .venv/bin/pytest 06-robot-fleet-ota/tests -q
"""
import time

import pytest

import fleet
import robot
import rollout

TIMEOUT = 15  # seconds to wait for the job to reach a status; the emulator answers well inside this


@pytest.fixture(autouse=True)
def fresh_fleet():
    fleet.reset()


def wait_for_job(job_id, status):
    deadline, seen = time.time() + TIMEOUT, None
    while time.time() < deadline:
        seen = fleet.iot.describe_job(jobId=job_id)["job"]["status"]
        if seen == status:
            return
        time.sleep(0.5)
    pytest.fail(f"job {job_id} is {seen}, expected {status}, after {TIMEOUT}s")


def statuses(job_id):
    return [fleet.iot.describe_job_execution(jobId=job_id, thingName=t)["execution"]["status"] for t in fleet.THINGS]


def policies():
    return [fleet.get_state(t)["reported"]["policy"] for t in fleet.THINGS]


def deltas():
    return [fleet.get_state(t).get("delta", {}) for t in fleet.THINGS]


def run_walk_v3_until_abort(stage_in_progress=False):
    """The fixed schedule: duck-01 and 02 succeed, 03 and 04 fail, 05 has not started (or is IN_PROGRESS)."""
    fleet.seed("walk-v2")  # walk-v2 is what scenario A left on the robots
    job = rollout.start("walk-v3")
    if stage_in_progress:
        fleet.jobs.start_next_pending_job_execution(thingName="duck-05")
    assert robot.run("duck-01") == ("SUCCEEDED", "")
    assert robot.run("duck-02") == ("SUCCEEDED", "")
    assert robot.run("duck-03", fail=True)[0] == "FAILED"
    assert fleet.iot.describe_job(jobId=job)["job"]["status"] == "IN_PROGRESS"  # 1 of 3 finished robots failed: 33%, below 35%
    assert robot.run("duck-04", fail=True)[0] == "FAILED"                       # 2 of 4: 50%, abort
    wait_for_job(job, "CANCELED")
    return job


def test_walk_v2_reaches_every_robot():
    job = rollout.start("walk-v2")
    for t in fleet.THINGS:
        assert robot.run(t) == ("SUCCEEDED", "")
    wait_for_job(job, "COMPLETED")
    assert statuses(job) == ["SUCCEEDED"] * 5
    assert policies() == ["walk-v2"] * 5
    assert deltas() == [{}] * 5
    assert [fleet.get_state(t)["reported"]["battery_pct"] for t in fleet.THINGS] == [92, 88, 75, 64, 51]


def test_abort_cancels_the_queued_robot_and_nothing_else():
    job = run_walk_v3_until_abort()
    assert statuses(job) == ["SUCCEEDED", "SUCCEEDED", "FAILED", "FAILED", "CANCELED"]
    reason = fleet.iot.describe_job_execution(jobId=job, thingName="duck-03")["execution"]["statusDetails"]
    assert reason["detailsMap"]["reason"] == "policy failed to boot, kept the old one"
    assert robot.run("duck-05") is None  # the canceled execution is not offered any more


def test_failed_robots_keep_walk_v2_and_delta_shows_the_unfinished_rollout():
    run_walk_v3_until_abort()
    assert policies() == ["walk-v3", "walk-v3", "walk-v2", "walk-v2", "walk-v2"]
    assert [fleet.get_state(t)["desired"]["policy"] for t in fleet.THINGS] == ["walk-v3"] * 5
    assert deltas() == [{}, {}] + [{"policy": "walk-v3"}] * 3


def test_abort_does_not_cancel_an_execution_already_in_progress():
    job = run_walk_v3_until_abort(stage_in_progress=True)
    assert statuses(job) == ["SUCCEEDED", "SUCCEEDED", "FAILED", "FAILED", "IN_PROGRESS"]


def test_restore_puts_every_robot_back_and_clears_delta():
    run_walk_v3_until_abort()
    job = rollout.restore("walk-v2")
    # duck-03..05 never left walk-v2, so their delta is gone at once; the two that took walk-v3 need a job
    assert deltas() == [{"policy": "walk-v2"}] * 2 + [{}] * 3
    assert robot.run("duck-01") == ("SUCCEEDED", "")
    assert robot.run("duck-02") == ("SUCCEEDED", "")
    wait_for_job(job, "COMPLETED")
    assert policies() == ["walk-v2"] * 5
    assert deltas() == [{}] * 5


def test_wrong_sha256_makes_the_robot_report_failed():
    rollout.start("walk-v2", sha256="0" * 64)
    status, reason = robot.run("duck-01")
    assert status == "FAILED" and reason.startswith("sha256 mismatch: expected 000000000000, got ")
    assert fleet.get_state("duck-01")["reported"]["policy"] == "walk-v1"


def test_expired_url_makes_the_robot_report_failed():
    rollout.start("walk-v2", url_expires=1)
    time.sleep(2.5)
    status, reason = robot.run("duck-01")
    assert (status, reason) == ("FAILED", "download failed: HTTP 403")
    assert fleet.get_state("duck-01")["reported"]["policy"] == "walk-v1"
