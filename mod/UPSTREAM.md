# AI Player v3 fork

Upstream: https://github.com/thedemon117/ai-player-v3

Pinned revision: `2806aed808a1966db21f4edebc8060dd30cc332b` (upstream mod 0.4.2).

The upstream README declares MIT licensing. This fork retains/adapts its character,
registry, perception, and query modules. The external router, provider bridge,
secret-bearing map settings, teleporting skills, and upstream control entry point
are not included. Local `control.lua` and `scripts/executor.lua` implement the
partner RPC interface, action lifecycle, and timed character movement/mining.

Local compatibility changes: Factorio 2.1 metadata; conditional entity-status
mapping; inventory quality in summaries; character spawn reuses the existing actor
and grants a standard starter kit only once. Chat and controller restarts do not
create new characters or replenish items.

Factory Partner changes the mod identifier, settings, RPC command and display
identity. This is an independent fork, not an upgrade for existing worlds.
The mod retains the previous MIT notice in LICENSE. New modifications are
covered by the repository MIT license. No game data or model weights included.
