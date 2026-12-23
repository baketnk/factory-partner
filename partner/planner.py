"""Choose one full planner per turn; keep heavy usage local to this launch."""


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


class Schedule:
    def __init__(self, cfg):
        _integer(cfg, "steps", 1, 20)
        limit = _integer(cfg, "limit", 1, 200)
        if ("constant" in cfg) == ("primary" in cfg):
            raise ValueError("Configure exactly one of [constant] or legacy [primary]")
        self.constant = constant_model(cfg)
        _chat_model(self.constant, "constant" if "constant" in cfg else "primary")
        self.heavy = cfg.get("heavy")
        self.remaining = self.every = self.escalate_after = 0
        if "heavy" in cfg:
            _chat_model(self.heavy, "heavy")
            self.remaining = _integer(self.heavy, "max_calls", 1, limit)
            if "every" in self.heavy:
                self.every = _integer(self.heavy, "every", 2, 20)
            if "escalate_after" in self.heavy:
                self.escalate_after = _integer(self.heavy, "escalate_after", 1, 19)
        self.reset()

    def reset(self):
        self.attempts = self.stalls = 0

    def take(self, explicit):
        self.attempts += 1
        scheduled = (self.every and self.attempts % self.every == 0) or (
            self.escalate_after and self.stalls >= self.escalate_after
        )
        if self.remaining and (explicit or scheduled):
            self.remaining -= 1
            self.stalls = 0
            return self.heavy, True
        return self.constant, False

    def record(self, heavy, result):
        if not heavy:
            stalled = "error" in result or result.get("receipt", {}).get("status") in {
                "failed",
                "rejected",
            }
            self.stalls = self.stalls + 1 if stalled else 0
