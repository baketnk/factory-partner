# Factory Partner

Give a model a character on your Factorio team. **It can define new tools while you play** by combining actions into reusable, parameterized routines. Try `!bot Craft one gear, then stop.` You can see the character move, share the same factory and watch inventory change. There's no bundled personality, trained policy, game, or inference service.

**Experimental Linux launcher.** Python 3.11+ (standard library), a licensed Factorio **2.1 with Space Age** installation (2.1.22 minimum; tested on 2.1.28), and a matching graphical client for play. Use the standalone Linux executable if your Steam setup won't allow two instances. Not for 2.0, remote servers, or existing saves.

## Already have a coding agent?

Point it at [AGENTS.md](AGENTS.md). Try this prompt:

> Use AGENTS.md to set up Factory Partner in a fresh checkout. Download the official headless server, verify it with the demo, start agent mode locally and tell me how to join. Use bot.py yourself. Inspect the map and available research. After I join, let's decide what to build. Don't use existing saves, install client mods for me, expose ports or set up another model.

The fast path on Linux x86-64 (Python 3.11+, curl, tar, xz):

```sh
git clone https://github.com/baketnk/factory-partner.git
cd factory-partner
python3 server.py setup
python3 server.py agent
# second terminal, same checkout:
python3 bot.py look
python3 bot.py research
python3 bot.py tools
```

`setup` downloads [Factorio headless 2.1.28](https://factorio.com/get-download/2.1.28/headless/linux64), checks the [published SHA-256](https://factorio.com/download/sha256sums/), extracts under `.local-game`, packages the mod and runs `demo`. The pinned install is reused and preferred over Steam. For a matching existing installation, specify `--factorio /absolute/path/to/bin/x64/factorio`. `agent` provides a user-only Unix socket for an external agent, not automatic inference. Use `bot.py learn` / `run` as in AGENTS.md, and `python3 bot.py shutdown` when done. A human still needs a matching licensed client with the mod installed (steps 2–3 below). No mod portal or public host required.

## Try it without downloading a server if you have the game

```sh
git clone https://github.com/baketnk/factory-partner.git
cd factory-partner
python3 server.py demo
```

This packs the mod, creates a disposable world, spawns a character, crafts one gear, verifies two plates spent and elapsed ticks, sends a chat message and shuts down. Look for `PASS`. No player, keys or model calls needed. Supply `--factorio /path/to/bin/x64/factorio` after `demo` or `play` if Steam detection fails.

## Alternative: automatic chat controller (`play` instead of `agent`)

Set [per-model call limits](docs-models.md#call-counters) in `partner.toml`; type `!bot budget` in game to check remaining calls.

1. `cp partner.example.toml partner.toml`. Edit the name, style, limits and **[constant]** model ID and full OpenAI-compatible chat URL. Start your inference service separately. If it needs a bearer token, set the environment variable you name in `key_env`. No provider SDK. Do not put secrets into prompts, URLs or chat.
2. `python3 server.py pack`. Copy `dist/factory-partner_0.3.0.zip` into your client's mods folder (usually `~/.factorio/mods/`). Enable it and Space Age with its dependencies. Disable unrelated mods. Match the host's game version. This is a local mod, not a portal download.
3. `python3 server.py play`. The launcher creates or resumes its **own** `.local-game/play/saves/world.zip`. It listens on loopback only. Multiplayer → Connect to address → `127.0.0.1:34197` (change via `--port`). Don't expose RCON; the generated admin password is process-local to this run but may be visible to local process inspectors. Use a trusted machine.
4. Once joined, type `!bot Craft a single iron gear wheel` in game chat. Try a small build with supplies in inventory: `!bot Craft two belts, then lay them east starting at 4.5, 0.5`. Terrain may get in the way. Check receipts in the terminal. `!verbose on` shows extra in-game narration. A blocked action is not proof the goal is impossible.
5. `!bot stop` cancels future decisions, **not** an already issued operation or billable request. Ctrl-C in the launcher saves and stops the local game. Back up your world before experimenting. The simulation runs even with no clients until stopped.

## Teach a tool while playing

Try this in game chat (the first line asks your model to **design** the routine):

```text
!bot Define four_belts: craft belts twice, lay 4 east from anchor. Don't run yet.
!bot tools
!bot run four_belts 18.5 0.5
```

Wait for `Learned tool: four_belts` before continuing. The name and actual steps depend on your model. Inspect `.local-game/play/tools-<world>.json` before using a new tool. The list and direct `run` commands need no inference. For another run bring more materials and use a new anchor. A belt recipe produces two belts. Construction can partially succeed; check inventory and the terminal before repeating it.

The model sees its toolbook on future turns and can also invoke a tool on its own during a request. A definition looks like this:

```json
{"define":"four_belts","steps":[{"action":"craft","recipe":"transport-belt","count":2},{"action":"line","item":"transport-belt","direction":"east","x":0,"y":0,"count":4}]}
```

`{"use":"four_belts","x":18.5,"y":0.5}` supplies the absolute anchor. Coordinates in steps are relative to that anchor. Up to 12 tools per world, 1–5 checked steps each. No recursion, mining in routines, or runtime code loading. In play mode a new message or disconnect interrupts between steps. In agent mode the calling agent manages the session. The JSON file lives next to the world, not inside the save. Move both if migrating; stop the server before manually editing. This is composition, not live Lua rewriting: adding an engine primitive requires updating the mod on host and client.

## Turn sharing (0.2.0)

In `play`, **constant** is the regular full planner, not a background polling loop. **Heavy** is an optional second full planner. Both take turns with the **same character**, toolbook, inventory, research snapshot and four recent results. No model calls between requests. `agent` mode remains a model-free bridge for an external agent.

Start with [partner.example.toml](partner.example.toml). A local chat endpoint can do normal work; uncomment `[heavy]` and set its URL, model ID and `max_calls` to add a stronger planner. Leave both automatic triggers commented for manual use only. For example, `!bot heavy Plan the next power expansion` starts with one heavy turn; ordinary turns then resume. Use `!bot stop` to cancel further turns. See [scheduling, budgets and data sent](docs-models.md). `[decision]` is a separate experimental ranker, not a prerequisite.

**Upgrade:** 0.1 `[primary]` still works instead of `[constant]`. Stop the old server, keep a copy of your save and toolbook, update the checkout and replace the client mod with the matching 0.3.0 ZIP. The launcher repacks its own server mod. The lab fix applies to new crafts, not previously missing events.

## Early factory controls

See the [agent field guide](AGENTS.md#working-a-production-line) for resource search, shore scouting, placement checks, moving goods and checking a machine's electrical network. The guide also explains the limited workaround for playerless lab crafts. [Test notes](TESTING.md) distinguish the manual green science run from release tests.

In agent mode, `python3 bot.py map --svg overview.svg` prints a bounded charted map as JSON and saves an optional offline SVG. See [charted map observation](docs-map.md) for layers, coordinates and fog rules.

For direct Python control, see [construction guide](docs-build.md): use the local socket, preview repeated layouts, resume interrupted builds and route small poles around obstacles.

## Build your own experience

- **Planner**: `partner/policy.py` contains the default prompt, field constraints and candidate filtering. `partner/__main__.py` builds the observation and passes recent results back to the planner. Replies are JSON, not shell commands. The optional `say` is public game chat. Keep it short. Return `{"done":true}` to end an errand.
- **Decision model (experimental, off by default)**: without `[decision]` the first surviving option wins. When enabled, a second model chooses between distinct alternatives or declines. It is not called for a single remaining option. It does **not** replace planner calls. [Adapter contract and D3 example](docs-models.md).
- **Movement**: `line` is one intent, not four instructions to move four times. The controller expands a straight belt segment into ordered placements and previews material costs. `mod/scripts/construction.lua` picks off-belt work stands, asks the engine for paths, tries alternate positions, and checks collisions and reach at placement time. Partial builds persist. Read the returned counts before retrying. `walk_to` retries up to three times and accepts arrival within one tile; mining requires an already reachable natural target.
- **Adding an action**: implement or inspect the game-side handler in `mod/scripts/executor.lua`. Add validation AND an explanation to `partner/policy.py`, then add tests. Never pass raw model responses to RCON. The lower-level mod supports many more operations than the set exposed here. Only reviewed, explicitly allowed commands should be given to a model.
- **Data and cost**: a connected player on the same surface issues `!bot` goals (keep under 85 bytes). Regular chat isn't sent to the models; the mod keeps recent chat inside the save. Configured endpoints receive goal, style, positions, nearby resources, inventory and recent outcomes. An optional ranker also sees candidates. Untrusted chat can steer gameplay. Use a new world. No inference while idle. At most one planner call and one optional decision call per turn. Set provider-side spending limits too. Only named routines persist, not a conversation or autonomous loop.

## Development

`python3 -m unittest discover -s tests` runs offline tests, including loopback model fixtures. `python3 server.py demo` tests a real engine. See [test notes](TESTING.md) for coverage and gaps.

MIT. Derived from [AI Player v3](mod/UPSTREAM.md); retain the [mod notice](mod/LICENSE) and [project license](LICENSE). Unofficial; not affiliated with Wube Software. No game assets distributed.

### Ordinary co-op and optional science goals

The player's current project comes first. No railway deadline or production quota is enabled by default. For a shared target, add this table to `partner.toml`:

```toml
[science]
automation-science-pack = 36
logistic-science-pack = 36
```

These are packs per game minute **under demand**, not machine counts or orders to discard surplus. Both planners in `play` get a report each turn. In `agent`, use `python3 bot.py targets`. Each entry needs a positive rate and a fixed-output recipe named after the pack. Rates are the force's one-minute statistics on this surface, normal quality, including handcrafts. A gap isn't proof of a bottleneck: check demand, machine status and power. Capacity estimates ignore productivity, downtime and modules. At crafting speed 0.5, six red assemblers can make 36/min and eight green can make 40/min. Five red and six green match at 30/min.

See [agent instructions](AGENTS.md) for wiring machines and checking throughput.

### Factory warning lights (0.2.1)

`python3 bot.py look` and both planner roles get `factory_warnings`, even without science goals. Use `python3 bot.py warnings -30 20` to center a read-only scan on a worksite. Counts include depleted drills, no/low or disconnected power, missing fuel and ammo as reported by the engine. Ordinary output backlogs and idle inputs aren't alarms. Inserters include resolved pickup/drop targets where available. An absent target isn't proof of a broken route.

This is a snapshot of selected production, power, logistics and defense machine types on the character's surface and force within 96 tiles. At most 2,048 entities are scanned; check `scan_truncated`. Up to three examples per status are shown; `omitted` counts other matches. No automatic repairs or changes to the research plan. Use matching 0.3.0 host and client mods on the next restart.

### Will the line run without you? (0.2.2)

`look` highlights repeated Partner transfers. Use basic chests as shared buffers and `feed` with optional long-handed inserters to remove steps from frequent delivery routes. Start a five-minute `watch` of a production cell, leave to do other work, then check recipe completions and lab utilization while away. [Commands and measurement limits](AGENTS.md#buy-back-attention-022). No additional model or configuration is required.
