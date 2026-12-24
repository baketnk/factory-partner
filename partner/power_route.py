"""Bounded obstacle-aware routing for normal small electric poles."""

from dataclasses import dataclass
from heapq import heappop, heappush
from math import ceil, dist

from .build import Placement, Point, Progress, _in_range, _inspect, _missing, _placed, _point, _scene
from .client import AgentError, OutcomeUnknown

ITEM = "small-electric-pole"
REACH = 7.5
HOPS = tuple((x, y) for x in range(-7, 8) for y in range(-7, 8)
             if 0 < x*x + y*y <= REACH**2)


@dataclass(frozen=True)
class PowerRoute:
    surface: str
    start: Point
    goal: Point
    margin: int = 6
    max_probes: int = 512

    def __post_init__(self):
        for name in ("start", "goal"):
            point = _point(getattr(self, name))
            if any(n % 1 != .5 for n in point):
                raise ValueError("route endpoints must be half-integer tile centres")
            object.__setattr__(self, name, point)
        if not self.surface or dist(self.start, self.goal) > 256:
            raise ValueError("expected a surface and endpoints within 256 tiles")
        if type(self.margin) is not int or not 0 <= self.margin <= 32:
            raise ValueError("margin must be 0–32 tiles")
        if type(self.max_probes) is not int or not 1 <= self.max_probes <= 4096:
            raise ValueError("max_probes must be 1–4096")


@dataclass(frozen=True)
class PowerPreview:
    path: tuple[Point, ...]  # Includes the starting pole; an already-connected goal needs no hops.
    new_poles: tuple[Point, ...]
    probes: int
    missing: int = 0
    reason: str = ""

    @property
    def ready(self):
        return bool(self.path) and not self.missing


def _pole(client, at, surface):
    result = client.survey("power", x=at[0], y=at[1])
    entity = result.get("entity") or {}
    if (entity.get("type") != "electric-pole" or entity.get("surface") != surface
            or entity.get("position") != dict(x=at[0], y=at[1])):
        raise AgentError(f"expected a shared-force pole at {at}")
    return result


def _connected(a, b):
    key = a.get("electric_network_id")
    return key is not None and key == b.get("electric_network_id")


def _classify(client, route, at, source):
    if client.survey("fits", **Placement(ITEM, *at)._fields())["can_place"]:
        return "new"
    entity = _inspect(client, at)
    if not entity or entity.get("type") != "electric-pole" or entity.get("is_enemy"):
        return "blocked"
    try:
        pole = _pole(client, at, route.surface)
    except AgentError as exc:
        if str(exc).startswith("expected a shared-force pole") or str(exc).endswith("no matching shared-force entity"):
            return "blocked"
        raise
    if _connected(source, pole):
        return "connected"
    return "goal" if at == route.goal else "blocked"


def _search(client, route, start, budget):
    state = _scene(client, route.surface)
    source = _pole(client, route.start, route.surface)
    if start != route.start and not _connected(source, _pole(client, start, route.surface)):
        return PowerPreview((), (), 0, reason="last pole is no longer connected to the start")
    goal = route.goal
    if start == goal:
        return PowerPreview((start,), (), 0)
    probes = 0
    sites = {start: "connected"}

    def site(at):
        nonlocal probes
        if at not in sites:
            probes += 1
            sites[at] = _classify(client, route, at, source)
        return sites[at]

    if budget == 0:
        return PowerPreview((), (), 0, reason="pole-site probe budget exhausted")
    destination = site(goal)
    if destination == "connected":
        return PowerPreview((start, goal), (), probes)
    if destination == "blocked":
        return PowerPreview((), (), probes, reason="goal tile blocked")

    minx, maxx = sorted((route.start[0], goal[0]))
    miny, maxy = sorted((route.start[1], goal[1]))
    minx, maxx = max(-999999.5, minx - route.margin), min(999999.5, maxx + route.margin)
    miny, maxy = max(-999999.5, miny - route.margin), min(999999.5, maxy + route.margin)
    dx, dy = goal[0] - start[0], goal[1] - start[1]
    queue = [(0, 0, 0, 0, start)]
    steps = {start: 0}
    parents = {}
    while queue:
        _, _, _, hops, at = heappop(queue)
        if steps[at] != hops:
            continue
        if at not in sites and probes >= budget:
            return PowerPreview((), (), probes, reason="pole-site probe budget exhausted")
        kind = site(at)
        if kind == "blocked":
            continue
        if at == goal:
            path = [at]
            while at != start:
                at = parents[at]
                path.append(at)
            ordered = tuple(reversed(path))
            new = tuple(p for p in ordered if sites[p] == "new")
            return PowerPreview(ordered, new, probes, _missing({ITEM: len(new)}, state).get(ITEM, 0))
        x, y = at
        for ox, oy in HOPS:
            nxt = (x + ox, y + oy)
            nx, ny = nxt
            if (not (minx <= nx <= maxx and miny <= ny <= maxy)
                    or (nxt in steps and steps[nxt] <= hops + 1)
                    or sites.get(nxt) == "blocked"
                    or (nxt == goal and destination == "goal" and kind != "new")):
                continue
            steps[nxt] = hops + 1
            parents[nxt] = at
            remaining = dist(nxt, goal)
            deviation = abs((nx - start[0])*dy - (ny - start[1])*dx)
            heappush(queue, (hops + 1 + ceil(remaining / REACH), deviation, remaining, hops + 1, nxt))
    return PowerPreview((), (), probes, reason="no route within the search corridor")


def preflight_power(client, route):
    """Read-only search and material estimate. Does not test walking or actual wiring."""
    return _search(client, route, route.start, route.max_probes)


def route_power(client, route):
    """Build and verify each hop; replan only on a newly blocked site before submit."""
    last = route.start
    at = None
    receipts = []
    issuing = False
    budget = route.max_probes
    try:
        while True:
            preview = _search(client, route, last, budget)
            budget -= preview.probes
            if not preview.ready:
                return Progress("blocked", tuple(receipts), last,
                                preview.reason or f"missing {preview.missing} {ITEM}")
            new = set(preview.new_poles)
            for at in preview.path[1:]:
                state = _scene(client, route.surface)
                source = _pole(client, route.start, route.surface)
                if last != route.start and not _connected(source, _pole(client, last, route.surface)):
                    return Progress("stopped", tuple(receipts), last, "last pole lost its connection")
                kind = _classify(client, route, at, source)
                if kind == "blocked" or (kind == "new" and at not in new):
                    break  # World changed before any placement at this site.
                if kind == "new":
                    if not _in_range(state, at):
                        return Progress("stopped", tuple(receipts), at, "outside action range; reposition")
                    issuing = True
                    receipt = client.act("place", **Placement(ITEM, *at)._fields())
                    issuing = False
                    receipts.append((at, receipt))
                    if not _placed(receipt):
                        return Progress("stopped", tuple(receipts), at, "placement not confirmed")
                    source = _pole(client, route.start, route.surface)
                if not _connected(source, _pole(client, at, route.surface)):
                    return Progress("stopped", tuple(receipts), at, "pole connection not confirmed")
                last = at
            else:
                return Progress("completed", tuple(receipts), last)
    except (AgentError, OutcomeUnknown, OSError) as exc:
        return Progress("uncertain" if issuing and isinstance(exc, OutcomeUnknown) else "stopped",
                        tuple(receipts), at, str(exc))
