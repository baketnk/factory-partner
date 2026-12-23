"""Live, save-scoped recipes. JSON data only, no code or recursive calls."""

import json
import re
from .policy import select, validate, READS

HELP = """
You can teach yourself reusable routines. Return ONLY {"define":"four_belts","steps":[{"action":"craft","recipe":"transport-belt","count":2},{"action":"line","item":"transport-belt","x":0,"y":0,"direction":"east","count":4}]} to save a tool without executing it. Use a new lowercase identifier, 1-5 steps, no mine or nested tools. In definitions x,y are offsets from an anchor. To perform a known tool return ONLY {"use":"four_belts","x":18.5,"y":0.5}. These are absolute anchor coordinates. A use ends the errand. Never retry a partial build blindly. If only asked to define, do not use it."""


def check(name, steps):
    if not isinstance(name, str) or not re.fullmatch("[a-z][a-z0-9_]{0,23}", name):
        raise ValueError("bad routine name")
    if not isinstance(steps, list) or not 1 <= len(steps) <= 5:
        raise ValueError("one to five steps required")
    for step in steps:
        if (
            not validate(step, {"position": {"x": 0, "y": 0}, "targets": []})
            or step["action"] in READS or step["action"] == "watch"
        ):
            raise ValueError("invalid routine step")


class Book:
    def __init__(self, path=None):
        self.path = path
        self.tools = {}
        if path and path.exists():
            data = json.loads(path.read_text())
            if not isinstance(data, dict) or len(data) > 12:
                raise ValueError("bad routine book")
            for k, v in data.items():
                check(k, v)
            self.tools = data

    def define(self, name, steps):
        check(name, steps)
        if name in self.tools or len(self.tools) >= 12:
            raise ValueError("name taken or book full")
        new = {**self.tools, name: steps}
        if self.path:
            tmp = self.path.with_suffix(".tmp")
            tmp.write_text(json.dumps(new, indent=2) + "\n")
            tmp.replace(self.path)
        self.tools = new

    def run(self, game, state, name, x, y, *, headless=False):
        if not isinstance(name, str) or name not in self.tools:
            raise ValueError("unknown tool")
        if not validate({"action": "walk_to", "x": x, "y": y}, state):
            raise ValueError("invalid anchor")
        receipts = []
        for step in self.tools[name]:
            now = game.call("brief", after=state["chat_id"])
            if not headless and (
                not now.get("players") or now["chat_id"] != state["chat_id"]
            ):
                return dict(status="interrupted", receipts=receipts)
            if not now.get("position") or now.get("surface") != state.get("surface"):
                raise ValueError("character moved worlds")
            a = (
                step
                if "x" not in step
                else dict(step, x=x + step["x"], y=y + step["y"])
            )
            action = select(game, now, {"options": [a]})
            receipt = game.act(action)
            receipts.append(receipt)
            if receipt["status"] != "completed" or (
                a["action"] in ("take", "insert") and receipt.get("count") != a["count"]
            ):
                return dict(status="incomplete", receipts=receipts)
        return dict(status="completed", receipts=receipts)
