#!/usr/bin/env python3
"""Fail-closed admission for a single explicitly selected beta PR commit."""
import argparse
import json
import os
import re
import subprocess

TRUSTED = {"admin", "maintain", "write"}


def approved_sha(pr, reviews, permission):
    if pr.get("state") != "open" or pr.get("draft") or pr.get("base", {}).get("ref") != "main":
        raise ValueError("Beta requires an open, non-draft PR targeting main")
    labels = {item.get("name") for item in pr.get("labels", [])}
    if "beta-approved" not in labels or "skip-beta" in labels:
        raise ValueError("Maintainer beta-approved label required; skip-beta blocks admission")
    sha = pr.get("head", {}).get("sha", "")
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Invalid head SHA")
    author = pr.get("user", {}).get("login", "").casefold()
    if not author:
        raise ValueError("Missing PR author metadata")
    latest = {}
    for review in sorted(reviews, key=lambda item: item.get("id", 0)):
        state = review.get("state")
        if state not in {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}:
            continue
        login = review.get("user", {}).get("login", "")
        if login and login.casefold() != author:
            latest[login.casefold()] = review
    accepted = False
    for review in latest.values():
        login = review["user"]["login"]
        if permission(login) not in TRUSTED:
            continue
        if review["state"] == "CHANGES_REQUESTED":
            raise ValueError("A trusted review still requests changes")
        if review["state"] == "APPROVED" and review.get("commit_id") == sha:
            accepted = True
    if not accepted:
        raise ValueError("An independent trusted approval of the current head SHA is required")
    return sha


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True)
    parser.add_argument("--pr", required=True, type=int)
    parser.add_argument("--expected-sha")
    args = parser.parse_args()
    if args.pr <= 0 or not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        raise SystemExit("Invalid repository or PR")

    def api(path, paginate=False):
        command = ["gh", "api"]
        if paginate:
            command += ["--paginate", "--slurp"]
        result = subprocess.run(command + [path], check=True, text=True, capture_output=True)
        return json.loads(result.stdout)

    prefix = f"repos/{args.repo}"
    pr = api(f"{prefix}/pulls/{args.pr}")
    reviews = [item for page in api(f"{prefix}/pulls/{args.pr}/reviews?per_page=100", True) for item in page]
    sha = approved_sha(pr, reviews, lambda login: api(f"{prefix}/collaborators/{login}/permission")["permission"])
    if args.expected_sha and sha != args.expected_sha:
        raise SystemExit("The PR head changed after admission")
    if output := os.environ.get("GITHUB_OUTPUT"):
        with open(output, "a", encoding="utf-8") as file:
            file.write(f"sha={sha}\n")
    print(f"Approved PR #{args.pr}, commit {sha}")


if __name__ == "__main__":
    main()
