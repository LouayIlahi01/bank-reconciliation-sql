-- =====================================================================
-- 03_reconciliation.sql | ATM cash ledger  vs  core transaction log
-- Techniques: FULL OUTER JOIN, window functions, CTEs, fuzzy matching, ageing
-- =====================================================================
SET search_path = bank, public;

-- 1) Row-level match of both sources. One row per ATM transaction / ledger reference.
--    Duplicate ledger rows are collapsed (rn = 1) and counted in n_entries.
CREATE OR REPLACE VIEW v_recon_full AS
WITH ledger_ranked AS (
    SELECT l.*,
           ROW_NUMBER() OVER (PARTITION BY txn_ref ORDER BY ledger_id) AS rn,
           COUNT(*)     OVER (PARTITION BY txn_ref)                    AS n_entries
    FROM atm_cash_ledger l
),
ledger_first AS (SELECT * FROM ledger_ranked WHERE rn = 1),
atm_txn AS (
    SELECT txn_id, account_id, txn_ts, amount
    FROM transactions
    WHERE txn_type = 'ATM_WITHDRAWAL'
)
SELECT t.txn_id,
       l.ledger_id,
       COALESCE(t.account_id, l.account_id) AS account_id,
       t.account_id     AS txn_account_id,
       l.account_id     AS ledger_account_id,
       t.txn_ts,
       l.withdrawn_at   AS ledger_ts,
       t.amount         AS txn_amount,
       l.amount         AS ledger_amount,
       l.n_entries,
       CASE
           WHEN t.txn_id    IS NULL           THEN 'MISSING_IN_TXN_LOG'
           WHEN l.ledger_id IS NULL           THEN 'MISSING_IN_LEDGER'
           WHEN t.account_id <> l.account_id  THEN 'ACCOUNT_MISMATCH'
           WHEN t.amount     <> l.amount      THEN 'AMOUNT_MISMATCH'
           WHEN l.n_entries   > 1             THEN 'DUPLICATE_LEDGER'
           ELSE 'MATCHED'
       END AS status
FROM atm_txn t
FULL OUTER JOIN ledger_first l ON l.txn_ref = t.txn_id;

-- 2) Second pass: a missing transaction and an orphan ledger line that agree on
--    account + amount within 10 minutes are probably the same event with a wrong reference.
CREATE OR REPLACE VIEW v_recon_reference_errors AS
WITH candidates AS (
    SELECT m.txn_id, o.ledger_id,
           ABS(EXTRACT(EPOCH FROM (o.ledger_ts - m.txn_ts))) AS sec_diff
    FROM v_recon_full m
    JOIN v_recon_full o
      ON  m.status = 'MISSING_IN_LEDGER'
      AND o.status = 'MISSING_IN_TXN_LOG'
      AND o.account_id    = m.account_id
      AND o.ledger_amount = m.txn_amount
      AND o.ledger_ts BETWEEN m.txn_ts - INTERVAL '10 minutes' AND m.txn_ts + INTERVAL '10 minutes'
),
ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (PARTITION BY txn_id    ORDER BY sec_diff) AS rn_txn,
           ROW_NUMBER() OVER (PARTITION BY ledger_id ORDER BY sec_diff) AS rn_ledger
    FROM candidates
)
SELECT txn_id, ledger_id, sec_diff FROM ranked WHERE rn_txn = 1 AND rn_ledger = 1;

-- 3) Final break register: classified, valued and aged.
CREATE OR REPLACE VIEW v_recon_breaks AS
WITH raw_breaks AS (
    SELECT 'REFERENCE_ERROR' AS break_type, re.txn_id, re.ledger_id, m.account_id,
           m.txn_ts AS event_ts, m.txn_amount, o.ledger_amount, 1 AS n_entries
    FROM v_recon_reference_errors re
    JOIN v_recon_full m ON m.txn_id    = re.txn_id
    JOIN v_recon_full o ON o.ledger_id = re.ledger_id
    UNION ALL
    SELECT f.status, f.txn_id, f.ledger_id, f.account_id,
           COALESCE(f.txn_ts, f.ledger_ts), f.txn_amount, f.ledger_amount, f.n_entries
    FROM v_recon_full f
    WHERE f.status <> 'MATCHED'
      AND NOT EXISTS (SELECT 1 FROM v_recon_reference_errors re
                      WHERE (f.status = 'MISSING_IN_LEDGER'  AND re.txn_id    = f.txn_id)
                         OR (f.status = 'MISSING_IN_TXN_LOG' AND re.ledger_id = f.ledger_id))
)
SELECT b.*,
       (c.report_date - b.event_ts::date)                       AS age_days,
       CASE WHEN c.report_date - b.event_ts::date <=  7 THEN '0-7 days'
            WHEN c.report_date - b.event_ts::date <= 30 THEN '8-30 days'
            ELSE '30+ days' END                                  AS aging_bucket,
       CASE b.break_type                                         -- ledger minus core system
            WHEN 'MISSING_IN_LEDGER'  THEN -b.txn_amount
            WHEN 'MISSING_IN_TXN_LOG' THEN  b.ledger_amount
            WHEN 'AMOUNT_MISMATCH'    THEN  b.ledger_amount - b.txn_amount
            WHEN 'DUPLICATE_LEDGER'   THEN  b.ledger_amount * (b.n_entries - 1)
            ELSE 0 END                                           AS net_difference,
       COALESCE(b.txn_amount, b.ledger_amount)                   AS gross_amount
FROM raw_breaks b CROSS JOIN config c;

-- ---------------------------------------------------------------------
-- Analysis queries
-- ---------------------------------------------------------------------
\echo '--- Reconciliation status counts'
SELECT status, COUNT(*) AS n FROM v_recon_full GROUP BY status ORDER BY n DESC;

\echo '--- Breaks by type x ageing bucket (count and gross amount, TND)'
SELECT break_type,
       COUNT(*)                                         AS breaks,
       COUNT(*) FILTER (WHERE aging_bucket = '0-7 days')  AS d0_7,
       COUNT(*) FILTER (WHERE aging_bucket = '8-30 days') AS d8_30,
       COUNT(*) FILTER (WHERE aging_bucket = '30+ days')  AS d30_plus,
       SUM(gross_amount)                                AS gross_tnd,
       SUM(net_difference)                              AS net_diff_tnd
FROM v_recon_breaks
GROUP BY break_type
ORDER BY breaks DESC;
