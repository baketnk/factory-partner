from pathlib import Path
import tempfile, unittest
from unittest.mock import Mock, patch
from partner.routines import Book
from partner.__main__ import turn

state = {
    "players": [{}],
    "position": {"x": 1, "y": 1},
    "chat_id": 1,
    "surface": "nauvis",
}
step = {"action": "walk_to", "x": 1, "y": 2}


class Tools(unittest.TestCase):
    @patch("partner.models.complete", return_value={"define": "move", "steps": [step]})
    def test_learn_and_reuse(self, model):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "tools.json"
            book = Book(p)
            g = Mock()
            g.call.return_value = state
            self.assertEqual(
                turn(g, {"primary": {}}, dict(state), book), {"defined": "move"}
            )
            g.call.side_effect = [state, {"checks": [{"eligible": True, "id": "o0"}]}]
            g.act.return_value = {"status": "completed"}
            Book(p).run(g, state, "move", 3, 5)
            g.act.assert_called_once_with(dict(step, x=4, y=7))
            model.assert_called_once()

    def test_interrupt(self):
        g = Mock()
        g.call.side_effect = [
            state,
            {"checks": [{"eligible": True, "id": "o0"}]},
            dict(state, chat_id=2),
        ]
        g.act.return_value = {"status": "completed"}
        book = Book()
        book.define("twice", [step, step])
        self.assertEqual(book.run(g, state, "twice", 1, 1)["status"], "interrupted")
        g.act.assert_called_once()

    def test_no_code(self):
        for name, steps in [
            ("path/one", [step]),
            ("abc", [{"use": "abc"}]),
            ("a", [step] * 6),
            ("a", [dict(step, lua="x")]),
        ]:
            with self.assertRaises(ValueError):
                Book().define(name, steps)
