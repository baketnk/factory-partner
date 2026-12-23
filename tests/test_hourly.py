import unittest
from partner.planner import CallBudget, Schedule


class Hourly(unittest.TestCase):
    def setUp(self):
        self.now = 0
        entry = dict(model="demo", url="http://localhost:8080/v1/chat/completions")
        self.cfg = dict(
            steps=6,
            limit=540,
            constant=dict(entry, calls_per_hour=2),
            heavy=dict(entry, calls_per_hour=40, every=2),
        )
        self.b = CallBudget(self.cfg, lambda: self.now)

    def test_rolling(self):
        for i in range(40):
            self.now = 3590 + i
            self.b.charge("heavy")
        self.now = 7189.5
        with self.assertRaisesRegex(ValueError, "Retry in 1s"):
            self.b.charge("heavy")
        self.assertIn("retry 1s", self.b.summary())
        self.now = 7190
        self.assertEqual(self.b.left("heavy"), 1)
        self.b.charge("heavy")
        self.assertEqual(self.b.left("heavy"), 0)
        self.assertEqual(self.b.used["heavy"], 41)
        self.assertEqual(self.b.left("constant"), 2)

    def test_cadence(self):
        s = Schedule(self.cfg)
        s.budget = self.b
        for _ in range(40):
            self.b.charge("heavy")
        self.assertFalse(s.take(False)[1])
        self.assertFalse(s.take(False)[1])
        s.reset()
        with self.assertRaises(ValueError):
            s.take(True)
        with self.assertRaises(ValueError):
            s.take(False)
        self.now = 3600
        self.assertTrue(s.take(True)[1])

    def test_mixed(self):
        self.cfg["constant"]["max_calls"] = 1
        b = CallBudget(self.cfg, lambda: self.now)
        b.charge("constant")
        self.now = 4000
        self.assertEqual(b.left("constant"), 0)
        for bad in (False, 0, 1.5, -1):
            self.cfg["heavy"]["calls_per_hour"] = bad
            with self.assertRaises(ValueError):
                Schedule(self.cfg)
