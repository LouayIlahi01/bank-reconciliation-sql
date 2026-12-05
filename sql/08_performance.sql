-- =====================================================================
-- 08_performance.sql | Why the indexes exist: EXPLAIN ANALYZE before / after
-- =====================================================================
SET search_path = bank, public;
SET max_parallel_workers_per_gather = 0;      -- keep plans simple to read

\echo '=== 1. Account drill-down WITHOUT the composite index'
DROP INDEX IF EXISTS ix_txn_account_ts;
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF)
SELECT * FROM transactions WHERE account_id = 203620 AND txn_ts >= '2025-06-01' ORDER BY txn_ts;

\echo '=== 2. Same query WITH index (account_id, txn_ts)'
CREATE INDEX ix_txn_account_ts ON transactions (account_id, txn_ts);
ANALYZE transactions;
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF)
SELECT * FROM transactions WHERE account_id = 203620 AND txn_ts >= '2025-06-01' ORDER BY txn_ts;

\echo '=== 3. Ledger lookup by reference WITHOUT index'
DROP INDEX IF EXISTS ix_ledger_ref;
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF) SELECT * FROM atm_cash_ledger WHERE txn_ref = 1100000;

\echo '=== 4. Ledger lookup WITH index'
CREATE INDEX ix_ledger_ref ON atm_cash_ledger (txn_ref);
ANALYZE atm_cash_ledger;
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF) SELECT * FROM atm_cash_ledger WHERE txn_ref = 1100000;
