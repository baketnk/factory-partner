"""Optional per-pack goals. Measure delivered work separately from nameplate capacity."""

import math
import re
from .game import Rejected
from .survey import survey


def targets(cfg):
    goals = cfg.get("science", {})
    if (
        not isinstance(goals, dict)
        or len(goals) > 16
        or not all(
            re.fullmatch(r"[a-z0-9-]+-science-pack", name)
            and type(rate) in (int, float)
            and 0 < rate <= 1e6
            for name, rate in goals.items()
        )
    ):
        raise ValueError(
            "[science] requires up to 16 pack IDs and positive packs/minute"
        )
    return goals


def capacity(recipe, target):
    name = recipe["name"]
    amount = next((p["amount"] for p in recipe["products"] if p["name"] == name), None)
    if not amount or not recipe["energy"]:
        raise ValueError("Expected fixed-output science recipe")
    speed = target * recipe["energy"] / (60 * amount)
    result = dict(
        required_crafting_speed=round(speed, 3),
        inputs_per_minute={
            i["name"]: round(target * i["amount"] / amount, 3)
            for i in recipe["ingredients"]
        },
    )
    if name in ("automation-science-pack", "logistic-science-pack"):
        result["minimum_am1"] = math.ceil(speed / 0.5)
    return result


def report(game, goals, position):
    out = {"scope": "force/surface, normal quality, includes handcrafts", "packs": {}}
    for name, target in goals.items():
        try:
            spec = survey(game, "recipe", name=name)
            stats = survey(game, "production", name=name)
            if not stats.get("entries"):
                raise ValueError("No statistics returned")
            row = stats["entries"][0]
            made = row["produced_per_minute"]
            out["packs"][name] = dict(
                target_per_minute=target,
                made_per_minute=round(made, 2),
                consumed_per_minute=round(row["consumed_per_minute"], 2),
                gap_per_minute=round(target - made, 2),
                **capacity(spec, target),
            )
        except (Rejected, ValueError) as e:
            out["packs"][name] = {"unavailable": str(e)[:130]}
    if position:
        try:
            cell = survey(game, "cell", **position)
            out["nearby_machines"] = cell["machines"]
            out["grid"] = survey(game, "grid", **position)
        except (Rejected, ValueError) as e:
            out["local_unavailable"] = str(e)[:130]
    return out
