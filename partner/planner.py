"""Choose one full planner per turn; keep heavy usage local to this launch."""

import time
from collections import deque
from math import ceil


def constant_model(cfg):
    return cfg["constant"] if "constant" in cfg else cfg["primary"]


def _integer(table, key, low, high, *, default=None):
    value = table.get(key, default)
    if type(value) is not int or not low <= value <= high:
        raise ValueError(f"{key} must be an integer in {low}..{high}")
    return value


def _chat_model(table, label):
    if (
        not isinstance(table, dict)
        or table.get("kind", "openai") != "openai"
        or any(
            not isinstance(table.get(k), str) or not table[k].strip()
            for k in ("model", "url")
        )
    ):
        raise ValueError(
            f"[{label}] needs a chat model and URL; D3 is only for [decision]"
        )


class CallBudget:
    """Per-launch call counts, independent of provider and model identity."""

    def __init__(self, cfg, clock=time.monotonic):
        limit = _integer(cfg, "limit", 1, 100000)
        self.clock = clock
        self.caps = {"total": limit, "heavy": 0}
        self.hourly = {}
        self.recent = {}
        for role, table in [
            ("constant", constant_model(cfg)),
            ("heavy", cfg.get("heavy")),
        ]:
            if table is None and role == "heavy":
                continue
            if "calls_per_hour" in table:
                self.hourly[role] = _integer(table, "calls_per_hour", 1, 100000)
                self.recent[role] = deque()
            elif role == "heavy" and "max_calls" not in table:
                raise ValueError("[heavy] requires max_calls or calls_per_hour")
            self.caps[role] = _integer(table, "max_calls", 1, limit, default=limit)
        self.used = dict.fromkeys(self.caps, 0)

    def _status(self, role, now):
        left = min(
            self.caps[role] - self.used[role], self.caps["total"] - self.used["total"]
        )
        state = dict(limit=self.caps[role], used=self.used[role], remaining=left)
        if role in self.hourly:
            q = self.recent[role]
            while q and q[0] <= now - 3600:
                q.popleft()
            available = self.hourly[role] - len(q)
            state.update(
                calls_per_hour=self.hourly[role],
                used_last_hour=len(q),
                remaining=min(left, available),
                retry_seconds=ceil(3600 - (now - q[0]))
                if left and not available
                else 0,
            )
        return state

    def left(self, role):
        return self._status(role, self.clock())["remaining"]

    def charge(self, role):
        if role not in ("constant", "heavy"):
            raise ValueError("Unknown planner role")
        now = self.clock()
        status = self._status(role, now)
        if not status["remaining"]:
            wait = status.get("retry_seconds")
            if wait:
                raise ValueError(f"{role} hourly limit reached. Retry in {wait}s.")
            raise ValueError(f"{role} planner budget reached")
        if role in self.hourly:
            self.recent[role].append(now)
        self.used[role] += 1
        self.used["total"] += 1

    def snapshot(self):
        now = self.clock()
        return {k: self._status(k, now) for k in self.caps}

    def summary(self):
        def describe(k, v):
            if "calls_per_hour" not in v:
                return f"{k} {v['remaining']}/{v['limit']}"
            delay = v["retry_seconds"]
            return f"{k} {v['remaining']} ({v['calls_per_hour']}/h)" + (
                f" retry {delay}s" if delay else ""
            )

        return "Calls left: " + ", ".join(
            describe(k, v) for k, v in self.snapshot().items()
        )


class Schedule:
    def __init__(self, cfg):
        _integer(cfg, "steps", 1, 20)
        if ("constant" in cfg) == ("primary" in cfg):
            raise ValueError("Configure exactly one of [constant] or legacy [primary]")
        self.constant = constant_model(cfg)
        _chat_model(self.constant, "constant" if "constant" in cfg else "primary")
        self.heavy = cfg.get("heavy")
        self.every = self.escalate_after = 0
        if "heavy" in cfg:
            _chat_model(self.heavy, "heavy")
            if "every" in self.heavy:
                self.every = _integer(self.heavy, "every", 2, 20)
            if "escalate_after" in self.heavy:
                self.escalate_after = _integer(self.heavy, "escalate_after", 1, 19)
        self.budget = CallBudget(cfg)
        self.reset()

    @property
    def remaining(self):
        return self.budget.left("heavy")

    def reset(self):
        self.attempts = self.stalls = 0

    def take(self, explicit):
        scheduled = (self.every and (self.attempts + 1) % self.every == 0) or (
            self.escalate_after and self.stalls >= self.escalate_after
        )
        if self.remaining and (explicit or scheduled):
            self.budget.charge("heavy")
            self.attempts += 1
            self.stalls = 0
            return self.heavy, True
        if explicit:
            raise ValueError("Heavy planner unavailable or out of turns.")
        self.budget.charge("constant")
        self.attempts += 1
        return self.constant, False

    def record(self, heavy, result):
        if not heavy:
            stalled = "error" in result or result.get("receipt", {}).get("status") in {
                "failed",
                "rejected",
            }
            self.stalls = self.stalls + 1 if stalled else 0
