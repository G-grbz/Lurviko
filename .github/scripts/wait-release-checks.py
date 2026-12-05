#!/usr/bin/env python3
"""Reuse the exact tagged commit's main-branch CI/CodeQL runs before publishing."""
import json
import os
import re
import subprocess
import time
from urllib.parse import urlencode


WORKFLOWS = ("ci.yml", "codeql.yml")


def latest_push_run(payload, sha):
    runs = [run for run in payload["workflow_runs"]
            if run["head_sha"] == sha and run["head_branch"] == "main" and run["event"] == "push"]
    return max(runs, key=lambda item: item["id"], default=None)


def successful_run(payload, sha):
    run = latest_push_run(payload, sha)
    if run is None or run["status"] != "completed":
        return False
    if run["conclusion"] != "success":
        raise RuntimeError(f"Required check did not pass: {run.get('html_url', run['id'])} ({run['conclusion']})")
    return True


def full_matrix_passed(jobs):
    complete = {"Arch Linux / Qt 6 / KDE Frameworks 6", "Debian 13 / Qt 6.8 (minimum supported Qt)"}
    passed = {job["name"] for job in jobs if job["conclusion"] == "success"
              and any(step["name"] == "Full CI / all suites" and step["conclusion"] == "success"
                      for step in job["steps"])}
    return complete <= passed


def api(endpoint):
    result = subprocess.run(["gh", "api", endpoint], check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def wait_for_checks(repository, sha, timeout=4200, interval=20, fetch=api):
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise ValueError("Invalid repository")
    if not re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", sha):
        raise ValueError("Invalid commit SHA")
    query = urlencode({"branch": "main", "event": "push", "head_sha": sha, "per_page": 100})
    deadline = time.monotonic() + timeout
    previous = None
    while True:
        checks = {workflow: fetch(f"repos/{repository}/actions/workflows/{workflow}/runs?{query}")
                  for workflow in WORKFLOWS}
        pending = [workflow for workflow in WORKFLOWS if not successful_run(checks[workflow], sha)]
        if not pending:
            # CodeQL analysis jobs can succeed while reporting findings. Do not
            # publish over an open finding just because the workflow is green.
            alerts = fetch(f"repos/{repository}/code-scanning/alerts?state=open&ref=refs/heads/main&per_page=1")
            if alerts:
                raise RuntimeError("Open CodeQL findings require review before publication")
            print(f"Build/tests and CodeQL passed for {sha}; no open CodeQL findings.", flush=True)
            return latest_push_run(checks["ci.yml"], sha)["id"]
        if pending != previous:
            print(f"Waiting for existing commit checks: {', '.join(pending)}", flush=True)
            previous = pending
        if time.monotonic() >= deadline:
            raise TimeoutError("Commit checks were not successful within the release timeout")
        time.sleep(interval)


if __name__ == "__main__":
    if os.environ.get("GITHUB_REF_TYPE") != "tag":
        raise SystemExit("Select a version tag; publish its commit to main before creating the release.")
    repository = os.environ["GITHUB_REPOSITORY"]
    run_id = wait_for_checks(repository, os.environ["GITHUB_SHA"])
    jobs = api(f"repos/{repository}/actions/runs/{run_id}/jobs?filter=latest&per_page=100")["jobs"]
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as outputs:
        print("full_covered=" + str(full_matrix_passed(jobs)).lower(), file=outputs)
