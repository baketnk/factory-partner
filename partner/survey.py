"""Read-only actions; no user-chosen RPC, surface, force, or arbitrary filters."""

import re

FIELDS = {
    "find": ("name",),
    "inspect": ("x", "y"),
    "recipe": ("name",),
    "tech": ("name",),
    "shore": (),
    "production": ("name",),
    "power": ("x", "y"),
    "grid": ("x", "y"),
    "warnings": ("x", "y"),
    "cell": ("x", "y"),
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
    if action == "production":
        params["window"] = "1m"
        method = "get_production_statistics"
    elif action in ("power", "grid"):
        method = "get_power_network"
        params["radius"] = 16 if action == "grid" else 0.5
        if action == "grid":
            params["type"] = "electric-pole"
    elif action == "warnings":
        method = "get_factory_warnings"
    elif action == "cell":
        method = "get_production_cell"
        params.update(radius=24, limit=16)
    elif action == "find":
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
    if action == "cell":
        data["machines"] = [
            dict(
                at=[m["position"]["x"], m["position"]["y"]],
                name=m["name"],
                recipe=m.get("recipe", {}).get("name"),
                status=m.get("status"),
                inbound=m["feed_count"],
                outbound=m["output_count"],
                direct_output=bool(m.get("direct_output", {}).get("has_target")),
            )
            for m in data.get("machines") or []
        ]
        data["links"] = [
            dict(
                at=i["position"],
                pickup=i["pickup"]["position"],
                drop=i["drop"]["position"],
                status=i.get("status"),
            )
            for i in data.get("inserters") or []
        ]
        data.pop("inserters", None)
        data.pop("belt_components", None)
    return data
