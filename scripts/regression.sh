#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# A release check never inherits live service, migration, or authentication opt-ins.
for key in $(compgen -e); do
    case "$key" in PLAINTHINGS_*) unset "$key";; esac
done
python3 -B scripts/test_migrate_heynote.py
PLAINTHINGS_PERFORMANCE=1 ./scripts/test.sh
