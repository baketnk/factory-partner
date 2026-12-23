import unittest
from unittest.mock import Mock
from partner.production import targets, capacity, report
from partner.policy import select


class Production(unittest.TestCase):
    def test_goals_optional(self):
        self.assertEqual(targets({}), {})
        for v in [0, True, -2, float('inf')]:
            with self.assertRaises(ValueError):
                targets({'science': {'logistic-science-pack': v}})

    def test_ratio(self):
        for name, seconds, count in [('automation',5,6), ('logistic',6,8)]:
            pack = name+'-science-pack'
            recipe = dict(name=pack,energy=seconds,products=[dict(name=pack,amount=1)],ingredients=[])
            self.assertEqual(capacity(recipe,36)['minimum_am1'], count)

    def test_batches(self):
        pack = 'chemical-science-pack'
        recipe = dict(name=pack,energy=24,products=[dict(name=pack,amount=2)],ingredients=[dict(name='sulfur',amount=1)])
        self.assertEqual(capacity(recipe,36)['inputs_per_minute']['sulfur'],18)

    def test_feed(self):
        game = Mock()
        game.call.side_effect = [dict(checks=[]),dict(cost=[],job_id='job')]
        select(game,dict(position=dict(x=0,y=0)),dict(options=[dict(action='feed',direction='east',x=1.5,y=0.5)]))
        self.assertEqual(game.call.call_args.kwargs['placements'][0]['direction'],'west')

    def test_protect_existing_recipe(self):
        game = Mock()
        game.call.return_value = dict(recipe='inserter')
        with self.assertRaisesRegex(ValueError, 'unconfigured'):
            select(game,dict(position=dict(x=0,y=0)),dict(options=[dict(action='assemble',recipe='pipe',x=1.5,y=0.5)]))
