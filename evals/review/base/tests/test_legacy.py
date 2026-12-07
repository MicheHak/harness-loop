import unittest

from cart import legacy_total


class LegacyTotalTest(unittest.TestCase):
    def test_legacy_total_sums_prices(self):
        self.assertEqual(legacy_total([250, 100]), 350)
