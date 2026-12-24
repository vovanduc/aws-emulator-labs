import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # lab.py, gateway.py

import lab  # noqa: E402


@pytest.fixture
def run_id():
    """Every test, mode and run uses its own paymentIds, so nothing needs purging between them."""
    return lab.new_run_id()
