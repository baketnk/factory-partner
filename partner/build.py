"""Repeatable, placement-only templates over the existing agent actions."""

import re
from collections import Counter
from dataclasses import dataclass, replace

from .client import AgentError, OutcomeUnknown

Point = tuple[float, float]
DIRECTIONS = ("north", "east", "south", "west")


def _point(point):
    x, y = point
    if any(type(n) not in (int, float) or not abs(n) <= 1_000_000 or n * 2 % 1
           for n in (x, y)):
        raise ValueError("expected finite half-tile coordinates within map bounds")
    return x, y


@dataclass(frozen=True)
class Placement:
    item: str
    x: float
    y: float
    direction: str = "north"
    size: tuple[int, int] = (1, 1)  # Unrotated prototype footprint in tiles.

    @property
    def at(self) -> Point:
        return self.x, self.y

    def _box(self):
        x, y = _point(self.at)
        if not isinstance(self.item, str) or not re.fullmatch("[A-Za-z0-9_-]{1,90}", self.item):
            raise ValueError("expected a placeable item ID")
        if self.direction not in DIRECTIONS:
            raise ValueError("expected a cardinal direction")
        w, h = self.size
        if any(type(n) is not int or not 1 <= n <= 256 for n in (w, h)):
            raise ValueError("invalid footprint dimensions")
        if self.direction in ("east", "west"):
            w, h = h, w
        box = x - w / 2, y - h / 2, x + w / 2, y + h / 2
        if box[0] % 1 or box[1] % 1:
            raise ValueError(f"unaligned footprint at {self.at}")
        return box

    def _fields(self):
        return dict(item=self.item, x=self.x, y=self.y, direction=self.direction)


def feeder(x, y, flow, *, item="inserter"):
    """Template placement matching the `feed` convention (direction of item flow)."""
    if flow not in DIRECTIONS or item not in ("inserter", "long-handed-inserter"):
        raise ValueError("expected a cardinal flow and a supported inserter")
    return Placement(item, x, y, DIRECTIONS[(DIRECTIONS.index(flow) + 2) % 4])


@dataclass(frozen=True)
class Plan:
    surface: str
    placements: tuple[Placement, ...]

    def __post_init__(self):
        object.__setattr__(self, "placements", tuple(self.placements))
        if not self.surface or not 1 <= len(self.placements) <= 256:
            raise ValueError("expected a surface and 1–256 placements")
        boxes = []
        for placement in self.placements:
            x, y, right, bottom = box = placement._box()
            if any(x < r and a < right and y < b and c < bottom for a, c, r, b in boxes):
                raise ValueError(f"overlapping planned footprint at {placement.at}")
            boxes.append(box)


@dataclass(frozen=True)
class Template:
    placements: tuple[Placement, ...]

    def __post_init__(self):
        object.__setattr__(self, "placements", tuple(self.placements))

    def plan(self, anchor, *, surface, count=1, stride=(0, 0)):
        """Expand relative centres in copy-major order. No game calls."""
        x, y = _point(anchor)
        dx, dy = _point(stride)
        if type(count) is not int or not 1 <= count * len(self.placements) <= 256:
            raise ValueError("expected a positive repeat count and 1–256 total placements")
        return Plan(surface, tuple(
            replace(p, x=x + i * dx + p.x, y=y + i * dy + p.y)
            for i in range(count) for p in self.placements
        ))


@dataclass(frozen=True)
class Site:
    placement: Placement
    state: str  # clear, possible_existing, blocked
    reason: str = ""


@dataclass(frozen=True)
class Preflight:
    sites: tuple[Site, ...]
    required: dict[str, int]
    missing: dict[str, int]

    @property
    def ready(self):
        return not self.missing and all(s.state != "blocked" for s in self.sites)


@dataclass(frozen=True)
class Progress:
    status: str  # completed, blocked, stopped, uncertain
    receipts: tuple[tuple[Point, dict], ...] = ()
    at: Point | None = None
    detail: str = ""
    preflight: Preflight | None = None


def _scene(client, surface):
    state = client.look()
    if state.get("surface") != surface or not state.get("position"):
        raise AgentError("Partner is absent or on a different surface")
    return state


def _inspect(client, at):
    try:
        entity = client.survey("inspect", x=at[0], y=at[1])
    except AgentError as exc:
        if str(exc).startswith("no matching entity within "):
            return None
        raise
    if entity.get("position") == dict(x=at[0], y=at[1]):
        return entity
    return None


def _site(client, p):
    fit = client.survey("fits", **p._fields())
    if fit["can_place"]:
        return Site(p, "clear")
    entity = _inspect(client, p.at)
    if (entity and entity["name"] == p.item and entity.get("is_enemy") is False
            and entity.get("direction") == 4 * DIRECTIONS.index(p.direction)):
        # Inspect cannot establish normal quality or shared force. Never skip this
        # site: the engine's exact, non-replacing construction match is authoritative.
        return Site(p, "possible_existing")
    return Site(p, "blocked", fit.get("reason", "cannot place"))


def preflight(client, plan):
    """Read-only, best-effort inventory/site check; does not reserve anything."""
    state = _scene(client, plan.surface)
    sites = tuple(_site(client, p) for p in plan.placements)
    required = dict(Counter(s.placement.item for s in sites if s.state == "clear"))
    return Preflight(sites, required, _missing(required, state))


def _missing(required, state):
    inventory = state.get("inventory") or {}
    return {item: count - inventory.get(item, 0)
            for item, count in required.items() if count > inventory.get(item, 0)}


def _in_range(state, at):
    return all(abs(state["position"][k] - n) <= 64 for k, n in zip("xy", at))


def _placed(receipt):
    job = receipt.get("construction") or {}
    return (receipt.get("status") == "completed" and job.get("completed") == 1
            and job.get("total") == 1 and job.get("remaining") == 0)


def build(client, plan):
    """Preflight, then build in order. Re-run the same plan to reconcile partial work."""
    report = None
    receipts = []
    at = None
    issuing = False
    try:
        report = preflight(client, plan)
        if not report.ready:
            return Progress("blocked", detail="preflight found obstructions or missing items",
                            preflight=report)
        for p in plan.placements:
            at = p.at
            if not _in_range(_scene(client, plan.surface), at):
                return Progress("stopped", tuple(receipts), at, "outside action range; reposition", report)
            site = _site(client, p)
            if site.state == "blocked":
                return Progress("blocked", tuple(receipts), at, site.reason, report)
            issuing = True
            receipt = client.act("place", **p._fields())
            issuing = False
            receipts.append((at, receipt))
            if not _placed(receipt):
                return Progress("stopped", tuple(receipts), at, "placement not confirmed", report)
    except (AgentError, OutcomeUnknown, OSError) as exc:
        return Progress("uncertain" if issuing and isinstance(exc, OutcomeUnknown) else "stopped",
                        tuple(receipts), at, str(exc), report)
    return Progress("completed", tuple(receipts), preflight=report)
