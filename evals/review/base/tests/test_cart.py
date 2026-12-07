import unittest

from cart import total_cents


class TotalTest(unittest.TestCase):
    def test_total_multiplies_price_by_quantity(self):
        self.assertEqual(total_cents([(250, 2), (100, 3)]), 800)

    def test_empty_cart_is_zero(self):
        self.assertEqual(total_cents([]), 0)
