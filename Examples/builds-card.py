#!/usr/bin/env python3
"""A GoBase card of failing GitHub Actions builds, made from GoBase's agent spec (take66.ai/gobase/agent-spec).

Needs the GitHub CLI, signed in (`gh auth login`). Only reads from GitHub. Run it by hand:
    python3 builds-card.py owner/repo another-owner/another-repo
Then press + on a GoBase dashboard and add "Builds".

This example writes its card UNENCRYPTED (Messages for GoBase seals its card; this short example doesn't). The card goes
to iCloud Drive as plain JSON, so list only repos whose names and workflow titles you don't mind being stored there.
"""
import json, os, subprocess, sys, tempfile
from datetime import datetime, timezone
from pathlib import Path

CARD_ID = "builds"
FOLDER = Path.home() / "Library/Mobile Documents/iCloud~ai~take66~gobase/Documents/Modules/v001"

def latest_runs(repo):
    """The newest finished run of each workflow in a repo, and how many workflows are running now."""
    out = subprocess.run(["gh", "run", "list", "--repo", repo, "--limit", "50", "--json",
                          "workflowName,status,conclusion,url,createdAt,displayTitle"],
                         capture_output=True, text=True, check=True).stdout
    newest, running = {}, set()
    for run in json.loads(out):  # gh lists newest first
        if run["status"] == "completed":
            newest.setdefault(run["workflowName"], run)
        elif run["workflowName"] not in newest:
            running.add(run["workflowName"])
    return newest.values(), len(running)

if len(sys.argv) < 2:
    sys.exit("Name at least one repo: python3 builds-card.py owner/repo")

items, finished, running = [], 0, 0
for repo in sys.argv[1:]:
    runs, now_running = latest_runs(repo)
    finished += len(runs)
    running += now_running
    for run in runs:
        if run["conclusion"] not in ("failure", "timed_out", "startup_failure"):
            continue
        items.append({"id": f"{repo}/{run['workflowName']}", "title": repo.split("/")[-1],
                      "detail": f"{run['workflowName']} failed: {run['displayTitle']}"[:240],
                      "urgency": "high", "occurredAt": run["createdAt"], "link": run["url"],
                      "cells": [run["workflowName"], {"text": "Failed", "tone": "problem"}]})

message = f"{len(items)} failing" if items else "No failing builds" if finished else "No finished builds yet"
if running:
    message += f", {running} running"

card = {"schema": 2, "id": CARD_ID, "name": "Builds", "icon": "hammer",
        "description": "GitHub Actions workflows whose latest finished run failed.",
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "columns": ["Repo", "Workflow", "Result"], "emptyText": message,
        "health": {"state": "attention" if items else "ok",
                   "message": message},
        "badge": len(items), "writtenBy": {"app": "Builds card script"}, "items": items}

path = FOLDER / f"{CARD_ID}.json"
try:
    old = json.loads(path.read_text())
except (OSError, ValueError):
    old = {}
if {**old, "generatedAt": None} != {**card, "generatedAt": None}:  # write only when something changed
    FOLDER.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(dir=FOLDER, prefix=".tmp-")
    with os.fdopen(handle, "w") as file:
        json.dump(card, file, indent=2)
    os.replace(temporary, path)
    subprocess.run(["notifyutil", "-p", "ai.take66.gobase.module-updated"])
print(f"{len(items)} failing build(s); GoBase's feedback: {FOLDER / (CARD_ID + '.status.json')}")
