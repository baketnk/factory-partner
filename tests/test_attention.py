import unittest
from unittest.mock import Mock

from partner.game import Game
from partner.policy import select, validate
from partner.routines import check


class Attention(unittest.TestCase):
    state = {'position': {'x': 1, 'y': 1}}

    def test_point_at_buffer(self):
        for name in ('wooden-chest', 'iron-chest', 'steel-chest'):
            for op in ('insert', 'take'):
                game = Mock()
                game.call.side_effect = [dict(name=name, position=self.state['position']),
                                         dict(checks=[dict(id='o0', eligible=True)])]
                a = dict(action=op, x=1, y=1, item='iron-plate', count=8)
                chosen = select(game, self.state, dict(options=[a]))
                self.assertEqual(chosen, dict(a, name=name, slot='chest'))

    def test_feed_two_tile_arm(self):
        game = Mock()
        game.call.side_effect = [dict(checks=[]), dict(cost=[], job_id='job')]
        a = dict(action='feed', x=1.5, y=1.5, direction='east', item='long-handed-inserter')
        select(game, self.state, dict(options=[a]))
        self.assertEqual(game.call.call_args.kwargs['placements'],
                         [dict(item=a['item'], x=1.5, y=1.5, direction='west')])
        self.assertFalse(validate(dict(a, item='pipe'), self.state))

    def test_watch_is_not_an_executor_order(self):
        game = Game(Mock())
        game.call = Mock(side_effect=[dict(checks=[]), dict(seconds=0)])
        a = dict(action='watch', x=1, y=1)
        selected = select(game, self.state, dict(options=[a]))
        self.assertEqual(game.act(selected)['data']['seconds'], 0)
        game.call.assert_called_with('watch', x=1, y=1)
        with self.assertRaises(ValueError):
            check('routine', [a])
        self.assertFalse(validate(dict(a, x=float('nan')), self.state))
