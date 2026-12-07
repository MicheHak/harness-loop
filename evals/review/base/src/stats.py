"""Small statistics helpers."""


def mean(values):
    """Arithmetic mean of a list of numbers."""
    if not values:
        raise ValueError("mean() of an empty list")
    return sum(values) / len(values)
