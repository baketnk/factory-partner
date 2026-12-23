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

### Shared-buffer regression (2.1.28, isolated fixture)

Use two powered AM1s at offsets (-3,0) and (3,0) from a wooden chest on a half-tile centre. Set gears and red science respectively. Put a lab at (3,4), with relevant research and demand for red packs. Have Partner place `feed` arms at (-1,0) west, (1,0) east, (0,-1) long east and (2,2) south. Deposit 80 iron plates and 40 copper plates into the chest. Start a `watch` there, walk 29 tiles away, do a separate craft and read back `cell_watch` after five game minutes. Check for red crafts and active lab samples while away and zero Partner transfers during the watch. In a dedicated, accelerated test world with supplied resources, the single line made and consumed 30 red packs in total, including 29 completed while away. This tests physical execution, not planner behavior.
