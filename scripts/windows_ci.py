#!/usr/bin/env python3
"""Runs the Windows job (.github/workflows/Windows.yml) on the committed HEAD, for a Mac or Linux
machine that can't build for Windows itself.

    python3 scripts/windows_ci.py [--timeout <seconds>]

It pushes HEAD to `windows-check/<commit>` on origin, which runs Windows.yml alone (CI.yml skips
those branches), waits for that run with `gh run watch`, prints the failed steps' log when it
fails, and deletes the branch either way. Only committed work is tested: it refuses a dirty tree.
Run again on the same commit, it waits for the new run, never an earlier one's result.
Exits 0 when the run passed and 1 otherwise. Needs `gh`, signed in to the repository's host.
"""

import argparse
import subprocess
import sys
import time

WORKFLOW = "Windows.yml"
BRANCH_PREFIX = "windows-check/"
# How long GitHub may take to start the run after the push.
START_WAIT_SECONDS = 120
POLL_SECONDS = 5


def output(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip()


def run_ids(branch, commit):
    """The ids of Windows.yml's runs of `commit` on `branch`, newest first. Empty while GitHub lists
    none, and also while `gh run list` fails: GitHub doesn't know a workflow that isn't on the
    default branch until its first run starts, so the push that adds Windows.yml lists nothing."""
    listed = subprocess.run(["gh", "run", "list", "--workflow", WORKFLOW, "--branch", branch, "--commit", commit,
                             "--json", "databaseId", "--jq", ".[].databaseId"], capture_output=True, text=True)
    return listed.stdout.split() if listed.returncode == 0 else []


def new_run_id(branch, commit, earlier):
    """The newest run of `commit` on `branch` that isn't one of `earlier`, the runs listed before
    the push, or None while it hasn't started."""
    return next((identifier for identifier in run_ids(branch, commit) if identifier not in earlier), None)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--timeout", type=int, default=START_WAIT_SECONDS,
                        help="seconds to wait for the run to start (default %(default)s)")
    arguments = parser.parse_args()
    if output("git", "status", "--porcelain", "--untracked-files=no"):
        sys.exit("Uncommitted changes: the Windows job tests the committed HEAD alone, so commit them first.")
    commit = output("git", "rev-parse", "HEAD")
    branch = BRANCH_PREFIX + commit[:12]
    # An earlier `just windows` of this commit left its runs on the branch's name; the push starts
    # a new one, and only that one answers.
    earlier = set(run_ids(branch, commit))
    subprocess.run(["git", "push", "--quiet", "origin", f"{commit}:refs/heads/{branch}"], check=True)
    try:
        deadline = time.monotonic() + arguments.timeout
        identifier = new_run_id(branch, commit, earlier)
        while identifier is None and time.monotonic() < deadline:
            time.sleep(POLL_SECONDS)
            identifier = new_run_id(branch, commit, earlier)
        if identifier is None:
            sys.exit(f"No {WORKFLOW} run started for {branch} within {arguments.timeout} s: does the commit "
                     f"hold .github/workflows/{WORKFLOW}, and are Actions enabled?")
        print(f"Watching {WORKFLOW} run {identifier} of {commit[:12]}", file=sys.stderr)
        if subprocess.run(["gh", "run", "watch", identifier, "--exit-status"]).returncode == 0:
            return 0
        subprocess.run(["gh", "run", "view", identifier, "--log-failed"])
        return 1
    finally:
        subprocess.run(["git", "push", "--quiet", "origin", "--delete", branch])


if __name__ == "__main__":
    sys.exit(main())
