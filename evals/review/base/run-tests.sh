#!/usr/bin/env bash
# The whole test suite in one command: stdlib unittest, python3 or python.
cd "$(dirname "$0")" || exit 1
PY=python3
python3 -c '' >/dev/null 2>&1 || PY=python
PYTHONPATH=src "$PY" -m unittest discover -s tests -q
