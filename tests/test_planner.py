import io
from contextlib import redirect_stdout
from pathlib import Path
import tempfile
import tomllib
import unittest
from unittest.mock import patch

from partner.__main__ import play
from partner.models import ModelError
from partner.planner import Schedule

MODEL = {"url": "http://127.0.0.1:1/chat"}
WAIT = {"action": "wait", "seconds": 1}
GEAR = {"action": "craft", "recipe": "iron-gear-wheel", "count": 1}
PLAN = {"options": [WAIT]}
DONE = {"done": True}


def config(steps=4, limit=24, **heavy):
    cfg = {"steps": steps, "limit": limit, "constant": dict(MODEL, model="small")}
    if heavy:
        cfg["heavy"] = dict(MODEL, model="large", **heavy)
    return cfg


class Game:
    world = "test"

    def __init__(self):
        self.players = [{"x": 1, "y": 0}]
        self.messages = []
        self.speech = []
        self.actions = []
        self.statuses = iter(())
        self.inventory = {"iron-plate": 10}

    def chat(self, message):
        self.messages.append(message)

    def call(self, method, **kwargs):
        if method == "brief":
            return dict(
                players=self.players,
                chat_id=len(self.messages),
                messages=self.messages[kwargs.get("after", 0) :],
                position={"x": 0, "y": 0},
                surface="nauvis",
                inventory=self.inventory.copy(),
            )
        if method == "science":
            return {"available": []}
        if method == "query":
            if kwargs["name"] == "get_factory_warnings":
                return {"total": 0}
            return (
                {"entities": [{"name": "iron-ore"}]}
                if kwargs["params"]["type"] == "resource"
                else {}
            )
        if method == "check_actions":
            return {
                "checks": [
                    dict(id=c["id"], eligible=True) for c in kwargs["candidates"]
                ]
            }
        if method == "say":
            self.speech.append(kwargs["message"])
            return {}
        raise AssertionError(method)

    def act(self, action):
        self.actions.append(action)
        if action == GEAR:
            self.inventory["iron-plate"] -= 2
        return {"status": next(self.statuses, "completed"), "id": len(self.actions)}


class EndPolls(Exception):
    pass


class PlannerTests(unittest.TestCase):
    def run_play(self, cfg, ticks, replies, *, statuses=(), choose=None):
        game = Game()
        game.statuses = iter(statuses)
        ticks, replies = iter(ticks), iter(replies)
        calls = []

        def poll(_):
            event = next(ticks, None)
            if event is None:
                raise EndPolls
            if isinstance(event, str):
                if event:
                    game.chat(event)
            else:
                event(game)

        def complete(model, prompt, state):
            calls.append((model["model"], prompt, state))
            reply = next(replies)
            if isinstance(reply, Exception):
                raise reply
            return reply(game) if callable(reply) else reply

        with (
            tempfile.TemporaryDirectory() as tmp,
            patch("partner.__main__.Path", return_value=Path(tmp)),
            patch("partner.__main__.time.sleep", side_effect=poll),
            patch("partner.models.complete", side_effect=complete),
            patch("partner.models.choose", side_effect=choose) as ranker,
            redirect_stdout(io.StringIO()),
        ):
            try:
                play(game, cfg)
            except EndPolls:
                pass
        return game, calls, ranker

    def models(self, calls):
        return [name for name, _, _ in calls]

    def test_legacy_and_no_implicit_heavy(self):
        for key in ("constant", "primary"):
            with self.subTest(section=key):
                cfg = config()
                cfg[key] = cfg.pop("constant")
                game, calls, ranker = self.run_play(
                    cfg, ["heavy inspect", "tools", "inspect", ""], [PLAN, DONE]
                )
                self.assertEqual(self.models(calls), ["small", "small"])
                self.assertEqual(game.actions, [WAIT])
                self.assertIn("Heavy planner unavailable or out of turns.", game.speech)
                self.assertIn("Tools: none yet", game.speech)
                ranker.assert_not_called()

    def test_explicit_one_shot_and_shared_receipts_and_d3(self):
        cfg = config(max_calls=2)
        cfg["decision"] = dict(MODEL, kind="d3", model="ranker")
        game, calls, ranker = self.run_play(
            cfg,
            ["heavy inspect", "", "", "craft", ""],
            [{"options": [WAIT, GEAR]}, PLAN, DONE, PLAN, DONE],
            choose=lambda cfg, state, options: "o1",
        )
        self.assertEqual(
            self.models(calls), ["large", "small", "small", "small", "small"]
        )
        self.assertEqual(game.actions, [GEAR, WAIT, WAIT])
        self.assertEqual(calls[0][1], calls[1][1])
        first, second = calls[0][2], calls[1][2]
        self.assertEqual(first["goal"], "inspect")
        self.assertEqual(second["targets"], first["targets"])
        self.assertEqual(second["inventory"]["iron-plate"], 8)
        self.assertEqual(
            second["recent"],
            [
                {
                    "planner": "heavy",
                    "selected": GEAR,
                    "receipt": {"status": "completed", "id": 1},
                }
            ],
        )
        self.assertEqual(calls[3][2]["recent"], [])
        ranker.assert_called_once()
        self.assertEqual(ranker.call_args.args[0]["kind"], "d3")

    def test_cadence_counts_against_both_budgets_and_resets_per_goal(self):
        game, calls, _ = self.run_play(
            config(steps=3, limit=6, max_calls=2, every=2),
            ["first", "", "", "", "second", "", "", "third"],
            [PLAN] * 6,
        )
        self.assertEqual(self.models(calls), ["small", "large", "small"] * 2)
        self.assertEqual([s["steps_left"] for _, _, s in calls], [3, 2, 1] * 2)
        self.assertEqual(
            [s["goal"] for _, _, s in calls], ["first"] * 3 + ["second"] * 3
        )
        self.assertIn(
            "Turn budget reached. Restart the server to continue.", game.speech
        )

    def test_escalation_uses_next_turn_and_cap_falls_back_to_constant(self):
        _, calls, _ = self.run_play(
            config(steps=6, max_calls=1, every=6, escalate_after=2),
            ["inspect", "", "", "", "", ""],
            [{"options": []}, PLAN, PLAN, PLAN, PLAN, DONE],
            statuses=["completed", "failed", "rejected", "completed"],
        )
        self.assertEqual(self.models(calls), ["small"] * 4 + ["large", "small"])
        recent = calls[4][2]["recent"]
        self.assertIn("error", recent[0])
        self.assertEqual(
            [r["receipt"]["status"] for r in recent[1:]],
            ["completed", "failed", "rejected"],
        )

    def test_failed_heavy_attempt_spends_cap_and_stops_goal(self):
        game, calls, _ = self.run_play(
            config(max_calls=1),
            ["heavy inspect", "", "heavy retry", "normal"],
            [ModelError("timed out"), DONE],
        )
        self.assertEqual(self.models(calls), ["large", "small"])
        self.assertEqual(calls[-1][2]["goal"], "normal")
        self.assertEqual(game.actions, [])
        self.assertIn("Heavy planner unavailable or out of turns.", game.speech)

    def test_stop_or_disconnect_during_heavy_prevents_action_and_ranking(self):
        for disconnect in (False, True):
            with self.subTest(disconnect=disconnect):

                def interrupt(game):
                    if disconnect:
                        game.players = []
                    else:
                        game.chat("stop")
                    return {"options": [WAIT, GEAR], "say": "discard this"}

                def rejoin(game):
                    game.players = [{"x": 1, "y": 0}]

                cfg = config(max_calls=1, every=2)
                cfg["decision"] = dict(MODEL, kind="d3", model="ranker")
                game, calls, ranker = self.run_play(
                    cfg,
                    ["heavy inspect", "", rejoin, "", "heavy retry", "normal"],
                    [interrupt, DONE],
                )
                self.assertEqual(self.models(calls), ["large", "small"])
                self.assertEqual(calls[-1][2]["goal"], "normal")
                self.assertEqual(game.actions, [])
                self.assertNotIn("discard this", game.speech)
                ranker.assert_not_called()

    def test_stop_during_ranker_discards_its_choice(self):
        cfg = config(max_calls=1)
        cfg["decision"] = dict(MODEL, kind="d3", model="ranker")
        game_in_ranker = []

        def capture(game):
            game_in_ranker.append(game)
            return {"options": [WAIT, GEAR], "say": "discard this"}

        def choose(*_):
            game_in_ranker[0].chat("stop")
            return "o1"

        game, calls, ranker = self.run_play(
            cfg, ["heavy inspect", "", ""], [capture], choose=choose
        )
        self.assertEqual(self.models(calls), ["large"])
        ranker.assert_called_once()
        self.assertEqual(game.actions, [])
        self.assertNotIn("discard this", game.speech)

    def test_stop_before_cadence_and_disconnected_chat_is_not_replayed(self):
        def absent(game):
            game.players = []
            game.chat("heavy stale goal")

        def rejoin(game):
            game.players = [{"x": 1, "y": 0}]

        _, calls, _ = self.run_play(
            config(max_calls=2, every=2),
            ["first", "stop", "", absent, rejoin, "", "fresh", ""],
            [PLAN, PLAN, DONE],
        )
        self.assertEqual(self.models(calls), ["small", "small", "large"])
        self.assertEqual([s["goal"] for _, _, s in calls], ["first", "fresh", "fresh"])

    def test_budget_is_shared_without_implicit_upgrade(self):
        cfg = config(limit=3, max_calls=2)
        cfg['constant']['max_calls'] = 1
        game, calls, _ = self.run_play(cfg, ['a','b','budget','heavy c','heavy d','budget'], [DONE]*3)
        self.assertEqual(self.models(calls), ['small','large','large'])
        self.assertEqual(calls[0][2]['call_budget']['constant']['remaining'], 0)
        self.assertEqual(calls[0][2]['call_budget']['heavy']['remaining'], 2)
        self.assertTrue(any('total 0/3' in x for x in game.speech))
        cfg['constant']['max_calls'] = False
        with self.assertRaises(ValueError):
            Schedule(cfg)

    def test_example_and_invalid_configuration(self):
        with (Path(__file__).resolve().parents[1] / "partner.example.toml").open(
            "rb"
        ) as file:
            example = tomllib.load(file)
        Schedule(example)
        self.assertNotIn("heavy", example)
        for cfg in (
            dict(config(), primary=MODEL),
            config(every=2),
            config(limit=1, max_calls=2),
            config(max_calls=True),
            config(max_calls=0),
            config(max_calls=1, every=1),
            config(max_calls=1, escalate_after=0),
            config(max_calls=1, kind="d3"),
        ):
            with self.subTest(cfg=cfg), self.assertRaises(ValueError):
                Schedule(cfg)
