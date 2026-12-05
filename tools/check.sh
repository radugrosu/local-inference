#!/usr/bin/env bash
# Stack checks: inventory/budget validation + unit tests. Plain Python, no provisioning tool needed.
# Requires Python 3.11+ (or 3.9+ with `pip install tomli`). Override the interpreter with PYTHON=...
set -euo pipefail
cd "$(dirname "$0")/.."
PY="${PYTHON:-python3}"

"$PY" tools/check_inventory.py
"$PY" -m unittest discover -s tools -p 'test_*.py'
"$PY" -m unittest discover -s services/policy-service -p 'test_*.py'
"$PY" -m unittest discover -s services/gateway-adapter -p 'test_*.py'
"$PY" -m unittest discover -s services/model-fetch -p 'test_*.py'
