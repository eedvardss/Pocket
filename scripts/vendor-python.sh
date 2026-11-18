#!/bin/bash
# Installs the pinned Python packages from requirements.txt into vendor/python,
# which build.sh copies into Pocket.app. Needs network access.
#
# Every compiled module in these packages is optional (each has a pure-Python
# fallback), so the bundle works with any Python 3.10+, not just the one used here.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf vendor/python
python3 -m pip install --no-deps --no-compile --target vendor/python -r requirements.txt
rm -rf vendor/python/bin
echo "Vendored Python packages into vendor/python"
