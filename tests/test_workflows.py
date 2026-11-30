"""Every GitHub Actions workflow must be valid YAML.

GitHub rejects an invalid workflow before any job starts, so CI cannot
report its own syntax error as a failing test: this catches it locally
(`make test`) before a push.
"""
from pathlib import Path

import yaml

WORKFLOWS = sorted(Path(__file__).resolve().parents[1].glob(".github/workflows/*.y*ml"))


def test_there_is_exactly_one_workflow():
    assert len(WORKFLOWS) == 1, WORKFLOWS


def test_workflows_parse_and_have_jobs():
    for wf in WORKFLOWS:
        data = yaml.safe_load(wf.read_text())
        assert isinstance(data, dict), wf
        assert data.get("jobs"), f"{wf}: no jobs"
