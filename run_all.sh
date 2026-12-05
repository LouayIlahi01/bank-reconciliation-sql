#!/usr/bin/env bash
# Usage: ./run_all.sh [database_name]     (PostgreSQL 13+, psql on PATH)
set -euo pipefail
DB="${1:-bankdb}"
createdb "$DB" 2>/dev/null || true
[ -f data/transactions.csv ] || python3 generate_data.py
for f in sql/0[1-7]_*.sql; do
  echo ">>> $f"
  psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" 2>&1 | grep -v NOTICE || true
done
echo ">>> optional: psql -d $DB -f sql/08_performance.sql"
