"""Opt-in, allowlisted event log. Deliberately no raw requests or free text."""

import json
from pathlib import Path
import re
import sys
import time
import uuid

path = None
role = "agent"
tick = None


def start(folder):
    global path
    folder = Path(folder)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    p = folder / (uuid.uuid4().hex + ".jsonl")
    p.touch(mode=0o600, exist_ok=False)
    path = p
    print("Recording:", p, flush=True)


def emit(kind, **fields):
    global path
    if path is None:
        return
    try:
        with path.open("a") as out:
            print(
                json.dumps(
                    dict(
                        kind=kind,
                        tick=tick,
                        wall_ns=time.time_ns(),
                        role=role,
                        **fields,
                    ),
                    allow_nan=False,
                ),
                file=out,
            )
    except (OSError, TypeError, ValueError):
        path = None
        print("Recording failed; continuing without it", file=sys.stderr)


def clean(data, keys):
    if not isinstance(data, dict):
        return {}
    return {
        k: v
        for k, v in data.items()
        if k in keys
        and (
            type(v) in (int, float)
            or (isinstance(v, str) and re.fullmatch("[a-zA-Z0-9_-]{1,90}", v))
        )
    }


def rpc(method, params, result):
    global tick
    if not isinstance(result, dict):
        return
    if type(result.get("tick")) is int:
        tick = result["tick"]
    if method == "brief":
        emit("state", position=clean(result.get("position"), ("x", "y")))
    if method in ("action", "result", "select_research", "construction_preview"):
        emit(
            "receipt",
            action=clean(
                params,
                (
                    "action",
                    "name",
                    "recipe",
                    "x",
                    "y",
                    "count",
                    "item",
                    "direction",
                    "technology",
                    "slot",
                ),
            ),
            result=clean(result, ("id", "status", "count", "action", "accepted_count")),
        )


def model(data):
    usage = clean(
        data.get("usage"),
        (
            "input_tokens",
            "output_tokens",
            "total_tokens",
            "prompt_tokens",
            "completion_tokens",
        ),
    )
    emit(
        "usage",
        usage={k: v for k, v in usage.items() if type(v) is int and v >= 0} or None,
    )
