# Build from Python

Use `partner.client.Client` from the Factory Partner checkout with an already-running `server.py agent`. The client uses the same user-only Unix socket and policy as `bot.py`; it does not launch anything, read credentials, or use RCON directly. Coordinate with the human and other controllers before editing a shared factory. The socket serializes individual requests, not whole builds.

```python
from partner.client import Client

agent = Client()  # Or Client(path_to_partner_sock, timeout=1000).
state = agent.look(after=0)
print(agent.survey("recipe", name="inserter"))
print(agent.survey("fits", item="iron-chest", x=8.5, y=0.5, direction="north"))
# Once agreed, with ingredients on hand:
receipt = agent.act("craft", recipe="inserter", count=1)
```

`act(action, **fields)` accepts the existing policy action names and fields, including `walk_to`, `feed`, `assemble`, `insert`, and `take`. It returns the actual receipt, not a success flag. `survey(action, **fields)` accepts the read-only commands supported by `bot.py`. `research`, `say`, `targets`, `tools`, `learn`, `run`, and `shutdown` map to the corresponding agent operations. An `AgentError` is an error reply; an `OSError` when connecting means nothing was sent. `OutcomeUnknown` means a send may have happened without a valid reply. Do not automatically replay a craft, transfer, or other non-idempotent operation; inspect the world and inventory first.

## Repeat a layout

```python
from partner.build import Placement, Template, build, feeder, preflight

cell = Template((
    Placement("iron-chest", 0.5, 0.5),
    feeder(1.5, 0.5, "east"),
    Placement("iron-chest", 2.5, 0.5),
))
plan = cell.plan((8, 0), surface=state["surface"], count=2, stride=(4, 0))
check = preflight(agent, plan)
print(check.required, check.missing, check.sites)
if check.ready:
    result = build(agent, plan)
    print(result.status, result.at, result.detail, result.receipts)
```

Coordinates in a template are offsets from its anchor. Each copy adds `stride`; execution follows declaration order within each copy. Construct the tuple in Python to parameterize item choices and geometry. Provide the correct **unrotated** `size=(width, height)` for any non-1×1 prototype, e.g. `size=(2, 2)` for a stone furnace. The planner swaps dimensions for east/west and rejects overlapping or misaligned footprints before requesting game actions. Use stationary items whose item and entity IDs match. Use north for non-directional entities and `feeder` for the direction of inserter item flow. Templates place entities only; crafting, configuring recipes and loading machines are separate, explicitly supervised calls.

Preflight is read-only: it checks all planned sites against the current surface and estimates stock needed for clear sites. The agent's brief inventory is capped and conflates qualities, so bring normal-quality items and treat the count as an estimate. Use the correct prototype footprints; the socket does not expose batch preview or a prototype footprint table. Preflight cannot prove path reachability, exact ownership/quality of an existing site, or that terrain and inventory will stay unchanged. The engine rechecks exact placement, normal quality, and inventory when accepting each action. A same-name/direction occupant is only `possible_existing` until the engine confirms it; the build never removes or replaces an occupant. The character may walk automatically for each placement, which must start within 64 tiles per axis of its current position. Use smaller plans or reposition if needed.

`build` always preflights again. It stops at the first blocked, failed, or unconfirmed operation, keeping ordered receipts and the affected coordinate; it never rolls back. After fixing the issue, rerun the **same plan in the same world**. Matching existing placements are revalidated by the engine without spending another item, and missing placements are built. For `uncertain`, first confirm the controller is idle and inspect the site. The socket exposes the surface name but not world identity or an active-action handle; do not apply a saved Python plan blindly after a restart or to another world with the same surface name.

## Route small electric poles

```python
from partner.power_route import PowerRoute, preflight_power, route_power

route = PowerRoute(state["surface"], (0.5, 0.5), (28.5, 4.5), margin=6)
preview = preflight_power(agent, route)
print(preview.path, preview.new_poles, preview.probes, preview.missing, preview.reason)
if preview.ready:
    result = route_power(agent, route)
    print(result.status, result.at, result.detail, result.receipts)
```

Start at the exact centre of an existing shared-force pole. The goal is an exact tile centre, either buildable or occupied by a shared-force pole. The search looks ahead through a box around the endpoints expanded by `margin`, checks candidate tiles with `fits`, and limits new hops to the normal small pole's 7.5-tile copper reach. Search is bounded by `max_probes` across planning/replanning (execution rechecks sites separately). Increase the margin or split the route into shorter legs if no route is found. An already-connected goal needs no construction; its preview endpoints need not be within one wire span.

The route replans if terrain changes before an upcoming placement. It checks each hop against the start pole's current electrical subnetwork and stops if connectivity cannot be confirmed, even if the pole was built. It never lays or changes copper wires directly: Factorio auto-wires, can join other nearby grids, and may decline a connection. A confirmed shared subnetwork is not proof of a specific wire, available generation, or walking access. Routing isn't a guarantee of the cheapest whole-factory network. After a partial run, inspect the site and rerun the same route; reachable existing poles can be reused. If needed, use the last verified pole as the new start after checking its connection to the original source.

Offline checks: `python3 -m unittest discover -s tests -p 'test_build.py'`.
