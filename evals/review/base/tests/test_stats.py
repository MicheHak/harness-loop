import unittest

from stats import mean


class MeanTest(unittest.TestCase):
    def test_mean_of_integers(self):
        self.assertEqual(mean([1, 2, 3, 4]), 2.5)

    def test_mean_of_one_value(self):
        self.assertEqual(mean([7]), 7)

    def test_mean_of_empty_list_raises(self):
        with self.assertRaises(ValueError):
            mean([])
