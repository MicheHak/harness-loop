"""Text helpers."""
import re


def slugify(title):
    """URL slug: lower-case ASCII words joined by single dashes."""
    words = re.findall(r"[a-z0-9]+", title.lower())
    return "-".join(words)
