import unittest
from unittest.mock import Mock
from partner.policy import select, validate


class Transfers(unittest.TestCase):
    state = dict(position=dict(x=0, y=0))

    def try_action(self, name, action="insert", item="iron-ore", **kw):
        machine = dict(position=dict(x=1, y=2), name=name, recipe="iron-gear-wheel")
        machine.update(kw)
        game = Mock()
        game.call.side_effect = [machine, dict(checks=[dict(id="o0", eligible=True)])]
        p = dict(action=action, x=1, y=2, item=item, count=1)
        return select(game, self.state, dict(options=[p]))["slot"]

    def test_point_and_transfer(self):
        for target, item, slot in [
            ("stone-furnace", "coal", "fuel"),
            ("steel-furnace", "iron-ore", "input"),
            ("burner-mining-drill", "coal", "fuel"),
            ("boiler", "coal", "fuel"),
            ("lab", "automation-science-pack", "lab"),
            ("assembling-machine-1", "inserter", "input"),
            ("assembling-machine-2", "coal", "input"),
        ]:
            self.assertEqual(self.try_action(target, item=item), slot)
        self.assertEqual(
            self.try_action("assembling-machine-1", "take", "iron-gear-wheel"), "output"
        )

    def test_take_coal_from_burner_drill(self):
        self.assertEqual(self.try_action("burner-mining-drill", "take", "coal"), "fuel")
        with self.assertRaises(ValueError):
            self.try_action("boiler", "take", "coal")

    def test_no_guessing(self):
        for changes in [
            dict(position=dict(x=1.5, y=2)),
            dict(is_enemy=True),
            dict(recipe=None),
        ]:
            with self.assertRaises(ValueError):
                self.try_action("assembling-machine-1", **changes)
        with self.assertRaises(ValueError):
            self.try_action("lab", "take")
        with self.assertRaises(ValueError):
            self.try_action("rocket-silo")

    def test_legacy_exact_failure_and_limits(self):
        p = dict(
            action="insert",
            name="assembling-machine-1",
            slot="input",
            item="inserter",
            x=-12.5,
            y=9.5,
            count=1,
        )
        self.assertTrue(validate(p, self.state))
        self.assertFalse(validate(dict(p, slot="fuel"), self.state))
        del p["name"], p["slot"]
        for count in [True, 0, 101, 1.1]:
            self.assertFalse(validate(dict(p, count=count), self.state))
