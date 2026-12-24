import json
import math
import socketserver
import tempfile
import threading
import unittest
from collections import Counter
from pathlib import Path

from partner.build import DIRECTIONS, Placement, Template, build, feeder, preflight
from partner.client import AgentError, Client, OutcomeUnknown
from partner.power_route import ITEM, PowerRoute, preflight_power, route_power


class SocketAPI(unittest.TestCase):
    def test_wire_contract_and_uncertain_reply(self):
        requests = []
        replies = iter([
            b'{"result":{"position":{"x":0,"y":0}}}\n',
            b'{"result":{"status":"failed","count":2}}\n',
            b'{"error":"no permitted options"}\n',
            b'{"result":{"status":"completed"}}',  # No newline: not a confirmed frame.
        ])

        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                requests.append(json.loads(self.rfile.readline()))
                self.wfile.write(next(replies))

        with tempfile.TemporaryDirectory() as tmp:
            with socketserver.UnixStreamServer(str(Path(tmp) / "agent.sock"), Handler) as server:
                worker = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .01})
                worker.start()
                try:
                    client = Client(server.server_address, timeout=2)
                    self.assertEqual(client.look(after=4)["position"], {"x": 0, "y": 0})
                    self.assertEqual(client.act("craft", recipe="gear", count=4)["count"], 2)
                    with self.assertRaisesRegex(AgentError, "no permitted options"):
                        client.survey("fits", item="belt", x=2.5, y=.5, direction="east")
                    with self.assertRaises(OutcomeUnknown):
                        client.act("wait", seconds=1)
                    with self.assertRaisesRegex(ValueError, "8192"):
                        client.say("x" * 8192)
                finally:
                    server.shutdown()
                    worker.join()
        self.assertEqual(requests, [
            {"op": "look", "after": 4},
            {"op": "act", "option": {"action": "craft", "recipe": "gear", "count": 4}},
            {"op": "fits", "item": "belt", "x": 2.5, "y": .5, "direction": "east"},
            {"op": "act", "option": {"action": "wait", "seconds": 1}},
        ])
        with self.assertRaises(OSError):
            client.look()


class OfflineWorld:
    """Scripted terrain and receipts, not an emulator for the Factorio engine."""

    surface = "nauvis"

    def __init__(self, **inventory):
        self.inventory = Counter(inventory)
        self.entities = {}
        self.blocked = set()
        self.actions = []
        self.fail = self.lose = None
        self.on_place = None
        self.wire = True
        self.position = (0, 0)

    def look(self):
        return dict(position=dict(zip("xy", self.position)), surface=self.surface,
                    inventory=dict(self.inventory))

    def survey(self, action, x, y, **fields):
        at = (x, y)
        entity = self.entities.get(at)
        if action == "fits":
            return {"can_place": at not in self.blocked and entity is None, "reason": "occupied"}
        if action == "inspect":
            if not entity:
                raise AgentError("no matching entity within 0.70 tiles of point")
            item, direction, _ = entity
            return dict(position=dict(x=x, y=y), name=item, is_enemy=False,
                        type="electric-pole" if item == ITEM else "inserter",
                        direction=DIRECTIONS.index(direction) * 4)
        if action == "power":
            if not entity or entity[0] != ITEM:
                raise AgentError("no matching shared-force entity")
            return dict(electric_network_id=entity[2], entity=dict(
                type="electric-pole", position=dict(x=x, y=y), surface=self.surface))
        raise AssertionError(action)

    def act(self, action, *, item, x, y, direction):
        assert action == "place"
        at = (x, y)
        self.actions.append(at)
        if at == self.fail:
            return {"status": "failed", "detail": "no reachable work stand"}
        existing = at in self.entities
        if existing:
            assert self.entities[at][:2] == (item, direction)
        else:
            assert self.inventory[item] > 0 and at not in self.blocked
            self.inventory[item] -= 1
            network = None
            if item == ITEM:
                network = next((e[2] for p, e in self.entities.items()
                                if e[0] == ITEM and math.dist(p, at) <= 7.5 and self.wire), 2)
            self.entities[at] = (item, direction, network)
            if self.on_place:
                self.on_place(at)
        if at == self.lose:
            raise OutcomeUnknown("lost reply after placement")
        return dict(status="completed", construction=dict(total=1, completed=1, remaining=0,
                                                           placed=int(not existing), existing=int(existing)))


class Templates(unittest.TestCase):
    def setUp(self):
        self.plan = Template((feeder(.5, .5, "east"), Placement("iron-chest", 1.5, .5))).plan(
            (0, 0), surface="nauvis", count=2, stride=(3, 0))
        self.world = OfflineWorld(inserter=2, **{"iron-chest": 2})

    def test_geometry_order_alignment_and_overlap(self):
        self.assertEqual([(p.at, p.direction) for p in self.plan.placements], [
            ((.5, .5), "west"), ((1.5, .5), "north"), ((3.5, .5), "west"), ((4.5, .5), "north"),
        ])
        rotated = Placement("boiler", 0, .5, "east", (3, 2))
        with self.assertRaisesRegex(ValueError, "overlapping"):
            Template((rotated, Placement("inserter", .5, 1.5))).plan((0, 0), surface="nauvis")
        with self.assertRaisesRegex(ValueError, "unaligned"):
            Template((rotated,)).plan((.5, 0), surface="nauvis")

    def test_preflight_never_builds_when_a_later_site_is_blocked_or_stock_is_short(self):
        self.world.blocked.add((4.5, .5))
        self.world.inventory["inserter"] = 1
        report = preflight(self.world, self.plan)
        self.assertEqual(report.sites[-1].state, "blocked")
        self.assertEqual(report.missing, {"inserter": 1})
        self.assertEqual(build(self.world, self.plan).status, "blocked")
        self.assertEqual(self.world.actions, [])

    def test_partial_and_lost_reply_resume_without_paying_twice(self):
        self.world.fail = (1.5, .5)
        result = build(self.world, self.plan)
        self.assertEqual((result.status, result.at), ("stopped", self.world.fail))
        self.assertEqual([at for at, _ in result.receipts], [(.5, .5), (1.5, .5)])
        self.world.fail = None
        self.world.lose = (3.5, .5)
        result = build(self.world, self.plan)
        self.assertEqual((result.status, result.at), ("uncertain", self.world.lose))
        self.assertNotIn((4.5, .5), self.world.actions)
        self.world.lose = None
        result = build(self.world, self.plan)
        self.assertEqual(result.status, "completed")
        self.assertEqual([r["construction"]["placed"] for _, r in result.receipts], [0, 0, 0, 1])
        self.assertFalse(+self.world.inventory)
        self.assertEqual(set(self.world.entities), {p.at for p in self.plan.placements})

    def test_changed_surface_and_out_of_range_do_not_issue_a_placement(self):
        self.world.surface = "vulcanus"
        self.assertEqual(build(self.world, self.plan).status, "stopped")
        self.world.surface = "nauvis"
        self.world.position = (-64, 0)
        self.assertEqual(build(self.world, self.plan).at, (.5, .5))
        self.assertEqual(self.world.actions, [])


class Power(unittest.TestCase):
    def setUp(self):
        self.world = OfflineWorld(**{ITEM: 20})
        self.route = PowerRoute("nauvis", (.5, .5), (17.5, .5), margin=6)
        self.world.entities[self.route.start] = (ITEM, "north", 1)

    def test_detours_around_wall_and_verifies_connection(self):
        self.world.blocked = {(x + .5, y + .5) for x in range(5, 13) for y in range(-2, 3)}
        preview = preflight_power(self.world, self.route)
        self.assertTrue(preview.ready, preview.reason)
        self.assertFalse(self.world.actions)
        self.assertTrue(any(y != .5 for _, y in preview.new_poles))
        self.assertTrue(all(math.dist(a, b) <= 7.5 for a, b in zip(preview.path, preview.path[1:])))
        self.assertTrue(self.world.blocked.isdisjoint(preview.path))
        result = route_power(self.world, self.route)
        self.assertEqual(result.status, "completed", result.detail)
        self.assertEqual(self.world.entities[self.route.goal][2], 1)
        self.assertEqual(tuple(self.world.actions), preview.new_poles)
        self.assertFalse(route_power(self.world, self.route).receipts)

    def test_replans_before_act_when_next_site_becomes_blocked(self):
        first, second, *_ = preflight_power(self.world, self.route).new_poles
        self.world.on_place = lambda at: self.world.blocked.add(second) if at == first else None
        result = route_power(self.world, self.route)
        self.assertEqual(result.status, "completed", result.detail)
        self.assertNotIn(second, self.world.actions)
        self.assertEqual(self.world.actions.count(first), 1)

    def test_unwired_hop_stops_and_stock_or_budget_fail_before_building(self):
        self.world.inventory[ITEM] = 0
        self.assertGreater(preflight_power(self.world, self.route).missing, 0)
        self.assertEqual(route_power(self.world, self.route).status, "blocked")
        self.world.inventory[ITEM] = 20
        tiny = PowerRoute("nauvis", self.route.start, self.route.goal, max_probes=1)
        self.assertIn("budget", route_power(self.world, tiny).detail)
        self.assertEqual(self.world.actions, [])
        self.world.wire = False
        result = route_power(self.world, self.route)
        self.assertEqual(result.status, "stopped")
        self.assertIn("connection", result.detail)
        self.assertEqual(self.world.actions, [result.at])
        self.assertIn(result.at, self.world.entities)
        self.assertNotIn(self.route.goal, self.world.entities)

    def test_no_route_in_corridor_does_not_spend_inventory(self):
        self.world.blocked = {(x + .5, .5) for x in range(3, 15)}
        narrow = PowerRoute("nauvis", self.route.start, self.route.goal, margin=0)
        self.assertIn("no route", route_power(self.world, narrow).detail)
        self.assertEqual(self.world.actions, [])
