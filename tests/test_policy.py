import unittest
from unittest.mock import Mock, patch
from partner.policy import select, validate
from partner.__main__ import turn
from partner.game import Game, Rejected

WAIT = {"action": "wait", "seconds": 1}
GEAR = {"action": "craft", "recipe": "iron-gear-wheel", "count": 1}
STATE = {"position": {"x": 0, "y": 0}, "targets": [], "chat_id": 3}


class Checks:
    def call(self, method, **p):
        assert method == "check_actions"
        return {"checks": [{"id": c["id"], "eligible": True} for c in p["candidates"]]}


class PolicyTests(unittest.TestCase):
    def test_single_or_duplicate(self):
        for opts in [[WAIT], [WAIT, WAIT], [WAIT, {"action": "bogus"}]]:
            self.assertEqual(
                select(Checks(), STATE, dict(options=opts), self.fail), WAIT
            )

    def test_decisions(self):
        plan = {"options": [WAIT, GEAR]}
        self.assertEqual(select(Checks(), STATE, plan, lambda p, c: c[1]), GEAR)
        for response in ["decline", "arbitrary"]:
            with self.assertRaises(ValueError):
                select(Checks(), STATE, plan, lambda p, c: response)

    def test_limits(self):
        for a in [
            dict(GEAR, count=True),
            dict(GEAR, count=8),
            dict(GEAR, command="x"),
            {"action": "stop"},
            dict(action="mine", name="lab", x=1, y=0, count=1),
            dict(action="walk_to", x=float("nan"), y=0),
        ]:
            self.assertFalse(validate(a, STATE))

    @patch("partner.models.complete", return_value={"options": [GEAR], "say": "abc"})
    def test_stop_race(self, primary):
        game = Mock()
        game.call.side_effect = [
            dict(STATE, players=[{}]),
            {"checks": [{"id": "o0", "eligible": True}]},
            dict(STATE, players=[{}], chat_id=4),
        ]
        self.assertEqual(turn(game, {"primary": {}}, STATE)["status"], "skipped")
        game.act.assert_not_called()
        self.assertEqual(game.call.call_count, 3)

    def test_rejected_once(self):
        rpc = Mock()
        rpc.command.return_value = '{"ok":false,"error":"stale"}'
        with self.assertRaises(Rejected):
            Game(rpc).act(GEAR)
        rpc.command.assert_called_once()


class Belts(unittest.TestCase):
    def test_one_order_one_preview(self):
        game = Mock()
        game.call.side_effect = [
            {"checks": {}},
            {"job_id": "job", "cost": [{"missing": 0}]},
        ]
        line = dict(
            action="line",
            item="transport-belt",
            count=4,
            x=18.5,
            y=0.5,
            direction="east",
        )
        self.assertEqual(
            select(game, STATE, {"options": [line]}, self.fail),
            {"action": "construct", "job_id": "job"},
        )
        self.assertEqual(
            [x["x"] for x in game.call.call_args.kwargs["placements"]],
            [18.5, 19.5, 20.5, 21.5],
        )
