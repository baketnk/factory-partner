import unittest
from unittest.mock import Mock
from partner.agent import handle
from partner.routines import Book


class Agent(unittest.TestCase):
    def test_research_never_replaces_active_queue(self):
        game = Mock()
        handle(game, Book(), {"op": "research", "name": "automation"}, None)
        self.assertEqual(
            game.call.call_args_list[0].kwargs,
            dict(technology="automation", if_idle=True),
        )

    def test_no_raw_commands(self):
        game = Mock()
        with self.assertRaises(ValueError):
            handle(game, Book(), {"op": "rpc"}, None)
        game.call.assert_not_called()

    def test_catalog(self):
        b = Book()
        action = {"action": "wait", "seconds": 1}
        handle(None, b, {"op": "learn", "name": "pause", "steps": [action]}, None)
        self.assertEqual(handle(None, b, {"op": "tools"}, None), {"pause": [action]})
