"""Shopping cart arithmetic. Amounts are integer cents."""


def total_cents(items):
    """Total of (unit_price_cents, quantity) pairs."""
    return sum(price * quantity for price, quantity in items)


def legacy_total(prices):
    """Deprecated: sum of unit prices, quantity ignored. Use total_cents()."""
    return sum(prices)
