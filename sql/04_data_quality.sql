-- =====================================================================
-- 04_data_quality.sql | Reusable data-quality framework
-- v_dq_exceptions : one row per defective record (drill-down)
-- v_data_quality_report : one row per check (dashboard)
-- =====================================================================
SET search_path = bank, public;

CREATE OR REPLACE VIEW v_dq_exceptions AS
SELECT 'MISSING_EMAIL'::text AS check_name, 'customer'::text AS entity_type, customer_id::bigint AS entity_id
FROM customers WHERE email IS NULL
UNION ALL
SELECT 'DUPLICATE_CUSTOMER', 'customer', customer_id::bigint        -- same national_id, keep the oldest record
FROM (SELECT customer_id,
             ROW_NUMBER() OVER (PARTITION BY national_id ORDER BY created_at, customer_id) AS rn
      FROM customers) x
WHERE rn > 1
UNION ALL
SELECT 'TXN_BEFORE_ACCOUNT_OPEN', 'txn', t.txn_id
FROM transactions t JOIN accounts a USING (account_id)
WHERE t.txn_ts::date < a.opened_at
UNION ALL
SELECT 'TXN_AFTER_ACCOUNT_CLOSE', 'txn', t.txn_id
FROM transactions t JOIN accounts a USING (account_id)
WHERE a.closed_at IS NOT NULL AND t.txn_ts::date > a.closed_at
UNION ALL
SELECT 'NON_POSITIVE_AMOUNT', 'txn', txn_id FROM transactions WHERE amount <= 0
UNION ALL
SELECT 'FUTURE_DATED_TXN', 'txn', t.txn_id
FROM transactions t CROSS JOIN config c
WHERE t.txn_ts::date > c.report_date
UNION ALL
SELECT 'DUPLICATE_TXN', 'txn', txn_id                                -- identical business content, different id
FROM (SELECT txn_id,
             ROW_NUMBER() OVER (PARTITION BY account_id, txn_ts, txn_type, amount ORDER BY txn_id) AS rn
      FROM transactions) x
WHERE rn > 1;

CREATE OR REPLACE VIEW v_data_quality_report AS
WITH checks (check_name, entity_type, severity, description) AS (
    VALUES ('MISSING_EMAIL',           'customer', 'LOW',    'Customer without e-mail address'),
           ('DUPLICATE_CUSTOMER',      'customer', 'MEDIUM', 'Same national ID recorded more than once'),
           ('TXN_BEFORE_ACCOUNT_OPEN', 'txn',      'HIGH',   'Transaction dated before the account was opened'),
           ('TXN_AFTER_ACCOUNT_CLOSE', 'txn',      'HIGH',   'Transaction dated after the account was closed'),
           ('NON_POSITIVE_AMOUNT',     'txn',      'HIGH',   'Zero or negative transaction amount'),
           ('FUTURE_DATED_TXN',        'txn',      'HIGH',   'Transaction dated after the reporting date'),
           ('DUPLICATE_TXN',           'txn',      'MEDIUM', 'Same account, time, type and amount booked twice')
),
population AS (
    SELECT 'customer' AS entity_type, COUNT(*) AS n FROM customers
    UNION ALL
    SELECT 'txn', COUNT(*) FROM transactions
),
found AS (SELECT check_name, COUNT(*) AS exceptions FROM v_dq_exceptions GROUP BY check_name)
SELECT c.check_name, c.severity, c.description,
       COALESCE(f.exceptions, 0)                                        AS exceptions,
       p.n                                                              AS population,
       ROUND(100.0 * COALESCE(f.exceptions, 0) / p.n, 3)                AS pct_of_population
FROM checks c
JOIN population p USING (entity_type)
LEFT JOIN found f USING (check_name)
ORDER BY CASE c.severity WHEN 'HIGH' THEN 1 WHEN 'MEDIUM' THEN 2 ELSE 3 END, exceptions DESC;

\echo '--- Data quality report'
SELECT * FROM v_data_quality_report;
