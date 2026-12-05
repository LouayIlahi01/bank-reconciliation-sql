-- =====================================================================
-- 05_risk_detection.sql | Rule-based AML / fraud / audit analytics
-- Techniques: window functions (RANGE with INTERVAL frames, LAG), CTEs,
--             percentile_cont, chi-square test (Benford's law)
-- Every rule view returns the same shape so they can be UNIONed.
-- =====================================================================
SET search_path = bank, public;

-- RULE 1 | STRUCTURING ("smurfing"): repeated cash deposits just below the reporting threshold
CREATE OR REPLACE VIEW v_alert_structuring AS
WITH near_threshold AS (
    SELECT t.account_id, t.txn_ts, t.amount
    FROM transactions t CROSS JOIN config c
    WHERE t.txn_type = 'CASH_DEPOSIT'
      AND t.amount >= c.reporting_threshold * c.structuring_band
      AND t.amount <  c.reporting_threshold
),
windowed AS (
    SELECT account_id, txn_ts, amount,
           COUNT(*)    OVER w AS n_in_10d,
           SUM(amount) OVER w AS sum_in_10d
    FROM near_threshold
    WINDOW w AS (PARTITION BY account_id ORDER BY txn_ts
                 RANGE BETWEEN INTERVAL '10 days' PRECEDING AND CURRENT ROW)
)
SELECT 'STRUCTURING'::text AS rule_code, account_id,
       MIN(txn_ts) AS first_event_ts, MAX(txn_ts) AS last_event_ts,
       MAX(n_in_10d)::numeric AS metric,
       'up to ' || MAX(n_in_10d) || ' deposits just under threshold within 10 days, total '
           || MAX(sum_in_10d) || ' TND' AS detail
FROM windowed CROSS JOIN config c
WHERE n_in_10d >= c.structuring_min_count
GROUP BY account_id;

-- RULE 2 | VELOCITY: burst of transactions inside a rolling 30-minute window
CREATE OR REPLACE VIEW v_alert_velocity AS
WITH windowed AS (
    SELECT t.account_id, t.txn_ts, t.amount,
           COUNT(*)      OVER w AS n_30min,
           SUM(t.amount) OVER w AS sum_30min
    FROM transactions t CROSS JOIN config c
    WHERE t.amount > 0 AND t.txn_ts::date <= c.report_date
    WINDOW w AS (PARTITION BY t.account_id ORDER BY t.txn_ts
                 RANGE BETWEEN INTERVAL '30 minutes' PRECEDING AND CURRENT ROW)
)
SELECT 'VELOCITY'::text AS rule_code, account_id,
       MIN(txn_ts) AS first_event_ts, MAX(txn_ts) AS last_event_ts,
       MAX(n_30min)::numeric AS metric,
       'up to ' || MAX(n_30min) || ' transactions in 30 minutes (' || ROUND(MAX(sum_30min)) || ' TND)' AS detail
FROM windowed CROSS JOIN config c
WHERE n_30min >= c.velocity_min_count
GROUP BY account_id;

-- RULE 3 | DORMANT ACCOUNT REACTIVATION: long silence, then large movements
CREATE OR REPLACE VIEW v_alert_dormant AS
WITH seq AS (
    SELECT t.account_id, t.txn_ts,
           t.txn_ts - LAG(t.txn_ts) OVER a                  AS gap,
           SUM(t.amount)            OVER f                  AS amount_next_7d
    FROM transactions t CROSS JOIN config c
    WHERE t.amount > 0 AND t.txn_ts::date <= c.report_date
    WINDOW a AS (PARTITION BY t.account_id ORDER BY t.txn_ts),
           f AS (a RANGE BETWEEN CURRENT ROW AND INTERVAL '7 days' FOLLOWING)
)
SELECT 'DORMANT_REACTIVATION'::text AS rule_code, account_id,
       MIN(txn_ts) AS first_event_ts, MAX(txn_ts) AS last_event_ts,
       MAX(amount_next_7d) AS metric,
       'reactivated after ' || MAX(EXTRACT(DAY FROM gap))::int || ' days of inactivity, '
           || ROUND(MAX(amount_next_7d)) || ' TND moved within 7 days' AS detail
FROM seq CROSS JOIN config c
WHERE gap >= c.dormant_gap_days * INTERVAL '1 day'
  AND amount_next_7d >= c.dormant_min_amount
GROUP BY account_id;

-- RULE 4 | BENFORD'S LAW: first-digit distribution of "naturally occurring" amounts.
-- Only card payments and transfers are tested: ATM and counter amounts are round numbers by design.
CREATE OR REPLACE VIEW v_benford_digits AS
SELECT t.account_id, LEFT(t.amount::text, 1)::int AS digit
FROM transactions t
WHERE t.txn_type IN ('CARD_PAYMENT','TRANSFER_IN','TRANSFER_OUT') AND t.amount >= 10;

CREATE OR REPLACE VIEW v_benford_expected AS
SELECT d AS digit, LOG(1 + 1.0 / d) AS expected_share FROM generate_series(1, 9) d;

CREATE OR REPLACE VIEW v_benford_account_test AS
WITH tested AS (
    SELECT account_id, COUNT(*) AS n
    FROM v_benford_digits GROUP BY account_id
    HAVING COUNT(*) >= (SELECT benford_min_n FROM config)
),
grid AS (                                    -- every account x every digit, even if count = 0
    SELECT t.account_id, t.n, e.digit, e.expected_share FROM tested t CROSS JOIN v_benford_expected e
),
observed AS (
    SELECT g.account_id, g.n, g.digit, g.expected_share,
           COUNT(d.digit) AS obs
    FROM grid g
    LEFT JOIN v_benford_digits d ON d.account_id = g.account_id AND d.digit = g.digit
    GROUP BY g.account_id, g.n, g.digit, g.expected_share
)
SELECT account_id, n,
       ROUND(SUM(POWER(obs - n * expected_share, 2) / (n * expected_share)), 2)  AS chi_sq,
       ROUND(AVG(ABS(obs::numeric / n - expected_share)), 4)                    AS mad
FROM observed GROUP BY account_id, n;

CREATE OR REPLACE VIEW v_alert_benford AS
SELECT 'BENFORD_FABRICATION'::text AS rule_code, b.account_id,
       NULL::timestamp AS first_event_ts, NULL::timestamp AS last_event_ts,
       b.chi_sq AS metric,
       'first-digit chi-square ' || b.chi_sq || ' (critical ' || c.benford_chi_sq_crit || ') on ' || b.n || ' amounts' AS detail
FROM v_benford_account_test b CROSS JOIN config c
WHERE b.chi_sq > c.benford_chi_sq_crit;

-- Consolidated alerts + per-account risk score
CREATE OR REPLACE VIEW v_risk_alerts AS
SELECT * FROM v_alert_structuring
UNION ALL SELECT * FROM v_alert_velocity
UNION ALL SELECT * FROM v_alert_dormant
UNION ALL SELECT * FROM v_alert_benford;

CREATE OR REPLACE VIEW v_account_risk_score AS
SELECT a.account_id, ac.branch_id, cu.segment,
       COUNT(*)                                          AS rules_triggered,
       SUM(CASE a.rule_code WHEN 'STRUCTURING' THEN 40 WHEN 'DORMANT_REACTIVATION' THEN 30
                            WHEN 'VELOCITY' THEN 25 ELSE 20 END) AS risk_score,
       STRING_AGG(a.rule_code, ', ' ORDER BY a.rule_code) AS rules
FROM v_risk_alerts a
JOIN accounts ac USING (account_id)
JOIN customers cu USING (customer_id)
GROUP BY a.account_id, ac.branch_id, cu.segment;

-- OUTLIERS per segment and transaction type: amounts above the 99.9th percentile
CREATE OR REPLACE VIEW v_outliers_by_segment AS
WITH base AS (
    SELECT t.txn_id, t.account_id, cu.segment, t.txn_type, t.amount, t.txn_ts
    FROM transactions t
    JOIN accounts ac USING (account_id)
    JOIN customers cu USING (customer_id)
    WHERE t.amount > 0 AND t.txn_type IN ('CARD_PAYMENT','TRANSFER_IN','TRANSFER_OUT')
),
stats AS (
    SELECT segment, txn_type,
           percentile_cont(0.5)   WITHIN GROUP (ORDER BY amount) AS median_amount,
           percentile_cont(0.999) WITHIN GROUP (ORDER BY amount) AS p999
    FROM base GROUP BY segment, txn_type
)
SELECT b.txn_id, b.account_id, b.segment, b.txn_type, b.amount, b.txn_ts,
       ROUND(s.median_amount::numeric, 2) AS segment_median,
       ROUND(b.amount / s.median_amount::numeric, 1) AS x_median
FROM base b JOIN stats s USING (segment, txn_type)
WHERE b.amount > s.p999;

\echo '--- Alerts by rule'
SELECT rule_code, COUNT(*) AS accounts_flagged FROM v_risk_alerts GROUP BY rule_code ORDER BY 2 DESC;

\echo '--- Top 10 accounts by risk score'
SELECT account_id, segment, rules_triggered, risk_score, rules FROM v_account_risk_score
ORDER BY risk_score DESC, account_id LIMIT 10;

\echo '--- Benford: overall first-digit distribution of natural amounts vs expected'
SELECT e.digit,
       ROUND(100.0 * COUNT(d.digit) / SUM(COUNT(d.digit)) OVER (), 2) AS observed_pct,
       ROUND(100 * e.expected_share, 2)                              AS benford_pct
FROM v_benford_expected e LEFT JOIN v_benford_digits d USING (digit)
GROUP BY e.digit, e.expected_share ORDER BY e.digit;
