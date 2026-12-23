# Model adapters

`partner.models` uses the Python 3.11 standard library. It sends JSON over HTTP, asks for JSON in chat responses, and returns data without executing tool calls or actions.

## Full planner scheduling in `play`

Configure `[constant]` for ordinary `!bot <goal>` turns. Existing `[primary]`
configurations still work unchanged; use one section or the other. Both
`[constant]` and `[heavy]` use the chat completion API below. No heavy model or
cloud endpoint is selected automatically; the example uses loopback.

- Without `[heavy]`, all planner turns use the constant model. With `[heavy]`,
  `!bot heavy <goal>` requests it for the first turn only. Later turns follow
  normal scheduling. If heavy is unavailable or its cap is spent, the explicit
  request is refused, not sent to another model.
- Automatic heavy turns are off unless you set `every` (2–20: each Nth turn of
  the current goal) or `escalate_after` (1–19: after that many consecutive
  constant turns with planning/action errors or failed/rejected action receipts).
  Escalation uses the next available turn, not an extra call. A successful
  constant turn or a heavy turn clears the stall streak; a new goal resets
  cadence and streak. Finished errands and model API errors don't escalate.
- `[heavy]` requires `max_calls`, `calls_per_hour`, or both. Count every heavy
  attempt, including errors and results discarded after a stop or disconnect.
  It is shared across goals and does not reset on reconnect. After it runs out,
  automatic scheduling uses only constant turns. Each heavy attempt also
  consumes one of the normal `steps` and `limit` turns.
- Both planners see the same observation, toolbook, goal and up to four recent
  results, including action receipts. They use the same validation and control
  the same character, one turn at a time. `[decision]` remains optional (and
  can use D3); it only ranks surviving alternatives from either planner.
- `!bot stop` or an observed disconnect stops the current goal. Reconnect and
  issue a new goal to resume. An in-flight request or already issued action
  cannot be recalled, but a stale plan is not applied. `!bot tools` and
  `!bot run ...` don't call a model or spend planner turns.

## Call counters

`limit` (1–100000) caps the combined planner calls per launch. In `partner.toml`
set `max_calls` under each model, not at the root. For example, for a longer
session edit the existing fields as follows (keep the model names and URLs):

```toml
limit = 540
steps = 8
[constant]
max_calls = 500
[heavy]
calls_per_hour = 40
every = 4
```

`calls_per_hour` (1–100000) works independently on either planner. It counts
attempts in the trailing 3600 seconds of real time, not game ticks or fixed
clock hours. Bursts are allowed. Each slot returns exactly one hour after
its call. There is no reset at the top of the hour. If the heavy window is
full, ordinary turns use constant until capacity returns. A blocked explicit
heavy request is refused. A capped constant turn stops the goal; retry it
later rather than silently spending heavy calls. `!bot budget` reports time
to retry. In `call_budget` the rate-limited roles also include `calls_per_hour`,
`used_last_hour`, and `retry_seconds` (0 if not temporarily blocked).
Windows are in memory per role per launch, not account-wide. Restarting
clears them. A matching `max_calls` remains a separate per-launch ceiling.

The first cap reached wins. Constant defaults to the shared limit. Exhausting
constant does **not** buy extra heavy calls: that goal pauses, and a player can
still use `!bot heavy <goal>` if both heavy and total have capacity. Requests
are counted before dispatch, even on failure. Each launch starts at zero.
`!bot budget` shows calls left for free. This counts full planner attempts,
not tokens, dollars, optional ranker calls or external `agent` clients.

Each planner receives `call_budget` in its observation after reserving this
turn. In Python use `Schedule(cfg).budget` or `partner.planner.CallBudget(cfg)`
for custom loops. `budget.snapshot()` gives `total`, `constant` and `heavy`,
each with `limit`, `used`, and `remaining` (clipped to total headroom).
`budget.charge("constant")` counts one attempt or raises `ValueError` at the
cap. `Schedule.take()` already charges; don't count the same request twice.

## OpenAI-compatible chat

```python
from partner.models import choose, complete

config = {
    "model": "your-chat-model",
    "url": "https://provider.example/v1/chat/completions",
    "key_env": "FACTORY_MODEL_TOKEN",
    "timeout": 20,
}

summary = complete(config, "Summarize the inventory as a JSON object.", {"ore": 4})
next_step = choose(config, {"ore": 4}, ["wait", "smelt"])
```

- `model` and `url` are required. Use the full endpoint URL; the adapter does not append a path.
- Omit `key_env` for a server that needs no authentication. Otherwise set the named environment variable to the bearer token. A missing or empty variable is an error. Do not put secrets in the URL, model name, or payload.
- `timeout` is a socket timeout in seconds (default `30`, greater than `0` and at most `300`), not an overall deadline. Requests are not retried.
- HTTPS uses normal certificate verification. Plain HTTP is allowed only on loopback addresses, such as `127.0.0.1` or `[::1]`; `localhost` connects to `127.0.0.1`. The adapter does not follow redirects or use environment proxies.
- `complete` expects a chat completion with a JSON object in `choices[0].message.content`, without Markdown fences. It adds a JSON instruction to the system message rather than requiring provider-specific JSON mode. `choose` sends the context and menu as data and accepts only `{"choice":"<offered name>"}` with an exact, case-sensitive match. Menus must contain distinct non-blank names.

## Optional native D3-Flash

Only `choose` switches backends. Set `kind` to `d3` and provide the full URL of a separately hosted D3-Flash native endpoint. No D3 client package is required. Replace the hostname and path below with those of your server:

```python
next_step = choose({
    "kind": "d3",
    "model": "vllm-sr/d3-flash",
    "url": "http://127.0.0.1:8000/decide",
    "timeout": 5,
}, {"ore": 4}, ["wait", "smelt"])
```

The adapter POSTs a native request shaped like this (`instructions` abbreviated):

```json
{
  "model": "vllm-sr/d3-flash",
  "state": {"ore": 4},
  "questions": {
    "next_action": {
      "type": "choice",
      "instructions": "Select exactly one of the offered choices using the supplied context.",
      "criteria": {"wait": "wait", "smelt": "smelt"}
    }
  }
}
```

The server returns, for example:

```json
{
  "answers": {
    "next_action": {
      "choice": "smelt",
      "probabilities": {"wait": 0.1, "smelt": 0.9}
    }
  }
}
```

The probabilities must cover exactly the offered names, lie in `[0, 1]`, and sum to one within rounding tolerance. The returned name must be tied for or have the highest probability (within `0.000001`). The adapter does not invent a fallback choice.

Configuration, transport, and invalid-response errors raise `partner.models.ModelError`. Provider HTTP errors report the status without forwarding the body or redirect target. Response bodies are limited to 1 MiB. Only send context you are willing to disclose to the configured server.

Run the fake-localhost tests without provider credentials:

```sh
python3 -B -m unittest discover -s tests -p test_models.py
```

### Example: two local chat servers

Use the real model IDs advertised by your endpoints. Replace the example sections rather than appending duplicate TOML tables. Top-level settings go before any `[section]`.

```toml
steps = 6
limit = 24
[constant]
model = "small-local"
url = "http://127.0.0.1:8080/v1/chat/completions"
[heavy]
model = "large-local"
url = "http://127.0.0.1:8082/v1/chat/completions"
max_calls = 3
every = 4
escalate_after = 2
```

With no stalls a six-turn goal uses constant, constant, constant, heavy, constant, constant. Two consecutive failed constant turns can move a heavy turn earlier. The periodic counter still counts every attempted planner turn. `max_calls` counts requests, not tokens or money. Restarting resets the counters. The `planner` field in logged results identifies the role. If using a remote endpoint, both planners can see recent game results (including surveys, research, coordinates and the other planner's choices); configure only endpoints you trust.
