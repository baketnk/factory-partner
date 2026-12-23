# Test notes · 0.2.0

- Headless 2.1.28 demo: genuine craft, item debit, elapsed ticks and live routine. Offline tests cover model scheduling with simulated chat, including shared receipts, stale plans, limits, and optional ranking. No real hosted planner or human multiplayer session was needed for those tests.
- Separate disposable engine fixture: staged plates, prerequisite production events and furnace supplies, accelerated ticks. Verified crafting a lab unlocks red science, furnace fuel/input/output transfers, partial quantity receipts and walking. No fixture code or accelerated clock in the mod.
- A development run reached the first logistic pack with no human connected, at 16× speed and with one manually restored lab production event. The isolated lab test above checks its replacement. The entire progression was not replayed autonomously on the release.

## Previous checks · 0.1.0

Linux x86-64, Python 3.14, Factorio Space Age 2.1.28. Python 3.11 is the intended minimum, not a second runtime test.

- Ran the demo against a fresh world. Observed a terminal crafting receipt and the expected inventory change. Separately verified save/reload and loopback listeners on a disposable server.
- Separate deterministic construction check: craft one gear, then craft the transport-belt recipe twice. Submit `{"action":"line","item":"transport-belt","x":18.5,"y":0.5,"direction":"east","count":4}` as a single planner option on clear terrain. The character started at (0,0), approached once, placed four belts and ended with two iron plates, no belts. No inference for movement. A different map can obstruct the site.
- Offline tests use local fixtures for HTTP and selection, including rejection and stale-turn behavior. In a separate native decision spot check, a ranker recognized simple direct goals but sometimes declined a useful intermediate walk. Don't expect general planning from the ranker.
- No complete human multiplayer session, third-party hosted service, or unattended progression benchmark was tested for this release. Other engine versions and platforms may require changes. A successful demo is not evidence that your chosen model will follow the JSON schema.
- Live routine registration and execution tested with a timed wait in the real demo; definition from a mock model, persistence and anchored reuse tested offline. The real belt job above was tested directly, without a graphical player.
- The official pinned headless distribution passed setup. On a new dedicated world `bot.py learn` and `run` executed the combined four-belt recipe at (18.5, 0.5) in a single invocation, moving into range and placing four. Research inspection reported two trigger technologies; manual selection of a trigger was correctly refused. Full lab progression not tested.
