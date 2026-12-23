"""Read-only actions; no user-chosen RPC, surface, force, or arbitrary filters."""

import re

FIELDS = {
    "find": ("name",),
    "inspect": ("x", "y"),
    "recipe": ("name",),
    "tech": ("name",),
    "shore": (),
    "fits": ("item", "x", "y", "direction"),
}


def survey(game, action, **params):
    if action not in FIELDS or set(params) != set(FIELDS[action]):
        raise ValueError("unexpected survey fields")
    for k, v in params.items():
        if k in ("x", "y"):
            if type(v) not in (int, float) or not abs(v) <= 1000000:
                raise ValueError("invalid map coordinates")
        elif not isinstance(v, str) or not re.fullmatch("[A-Za-z0-9_-]{1,90}", v):
            raise ValueError("expected a prototype ID")
    if action == "find":
        if params["name"] == "tree":
            params = {"type": "tree"}
        params.update(radius=128, limit=6, force="any")
        method = "find_entities"
    elif action == "fits":
        params["entity"] = params.pop("item")
        method = "can_place"
    elif action == "inspect":
        params["radius"] = 0.7
        method = "inspect_entity"
    else:
        method = {"tech": "get_technology", "recipe": "get_recipe", "shore": "shore"}[
            action
        ]
    data = game.call("query", name=method, params=params)
    if "error" in data:
        raise ValueError(data["error"])
    return data
