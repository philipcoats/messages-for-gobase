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
    """The newest run of each workflow in a repo."""
    out = subprocess.run(["gh", "run", "list", "--repo", repo, "--limit", "50", "--json",
                          "workflowName,conclusion,url,createdAt,displayTitle"],
                         capture_output=True, text=True, check=True).stdout
    newest = {}
    for run in json.loads(out):  # gh lists newest first
        newest.setdefault(run["workflowName"], run)
    return newest.values()

items = []
for repo in sys.argv[1:]:
    for run in latest_runs(repo):
        if run["conclusion"] not in ("failure", "timed_out", "startup_failure"):
            continue
        items.append({"id": f"{repo}/{run['workflowName']}", "title": repo.split("/")[-1],
                      "detail": f"{run['workflowName']} failed: {run['displayTitle']}"[:240],
                      "urgency": "high", "occurredAt": run["createdAt"], "link": run["url"],
                      "cells": [run["workflowName"], {"text": "Failed", "tone": "problem"}]})

card = {"schema": 2, "id": CARD_ID, "name": "Builds", "icon": "hammer",
        "description": "GitHub Actions workflows whose latest run failed.",
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "columns": ["Repo", "Workflow", "Result"], "emptyText": "All builds passing",
        "health": {"state": "attention" if items else "ok",
                   "message": f"{len(items)} failing" if items else "All builds passing"},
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
