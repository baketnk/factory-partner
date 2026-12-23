import unittest
from unittest.mock import Mock
from partner.survey import survey
from partner.policy import validate, select
from partner.routines import Book


class SurveyTests(unittest.TestCase):
    def test_fixed_filters(self):
        game = Mock()
        game.call.return_value = {}
        survey(game, "find", name="tree")
        self.assertEqual(
            game.call.call_args.kwargs["params"],
            dict(type="tree", radius=128, limit=6, force="any"),
        )
        for op, params in [
            ("find", dict(name="coal", force="enemy")),
            ("inspect", dict(x=float("nan"), y=0)),
            ("raw", {}),
        ]:
            with self.assertRaises(ValueError):
                survey(game, op, **params)
        game.call.assert_called_once()

    def test_mining_refresh(self):
        state = dict(position=dict(x=0, y=0), targets=[])
        action = dict(action="mine", name="coal", x=1, y=2, count=1)
        for kind in ("resource", "container"):
            game = Mock()
            game.call.side_effect = [
                dict(entities=[dict(name="coal", type=kind, position=dict(x=1, y=2))]),
                dict(
                    checks=[dict(id="o0", eligible=True)] if kind == "resource" else []
                ),
            ]
            if kind == "resource":
                self.assertEqual(select(game, state, dict(options=[action])), action)
            else:
                with self.assertRaises(ValueError):
                    select(game, state, dict(options=[action]))

    def test_partial_transfer_stops(self):
        game = Mock()
        state = dict(position=dict(x=0, y=0), chat_id=0)
        a = dict(
            action="insert",
            name="lab",
            item="automation-science-pack",
            slot="lab",
            count=50,
            x=0,
            y=0,
        )
        for changes in [
            dict(name="chest"),
            dict(slot="output"),
            dict(count=101),
            dict(action="take"),
        ]:
            self.assertFalse(validate(dict(a, **changes), state))
        game.call.side_effect = [state, dict(checks=[dict(id="o0", eligible=True)])]
        game.act.return_value = dict(status="completed", count=2)
        b = Book()
        b.define("feed", [a, a])
        self.assertEqual(
            b.run(game, state, "feed", 1, 1, headless=True)["status"], "incomplete"
        )
        game.act.assert_called_once()

class WarningTests(unittest.TestCase):
    def test_warnings_first_without_goals(self):
        from partner.__main__ import with_warnings
        from unittest.mock import Mock
        game = Mock()
        game.call.return_value = {'counts': {'no_power': 1}}
        state = with_warnings(game, {'position': {'x': 2, 'y': 3}})
        self.assertEqual(next(iter(state)), 'factory_warnings')
        game.call.assert_called_once_with('query', name='get_factory_warnings', params={'x':2, 'y':3})

    def test_unavailable_is_not_healthy(self):
        from partner.__main__ import with_warnings
        from unittest.mock import Mock
        game = Mock()
        game.call.return_value = {'error': 'unknown query'}
        self.assertIn('unavailable',with_warnings(game, {'position': {'x':0,'y':0}})['factory_warnings'])
