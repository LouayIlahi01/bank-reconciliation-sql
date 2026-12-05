-- =====================================================================
-- 06_reporting_views.sql | Key Risk Indicators (KRIs) ready for Power BI / Dash
-- =====================================================================
SET search_path = bank, public;

-- Branch scorecard: reconciliation break rate, aged exposure and flagged accounts
CREATE OR REPLACE VIEW v_kri_branch_scorecard AS
WITH atm AS (
    SELECT a.branch_id, COUNT(*) AS atm_txns
    FROM transactions t JOIN accounts a USING (account_id)
    WHERE t.txn_type = 'ATM_WITHDRAWAL'
    GROUP BY a.branch_id
),
brk AS (
    SELECT a.branch_id,
           COUNT(*)                                                       AS breaks,
           SUM(b.gross_amount)                                            AS break_value_tnd,
           COALESCE(SUM(b.gross_amount) FILTER (WHERE b.aging_bucket = '30+ days'), 0) AS aged_30plus_tnd
    FROM v_recon_breaks b JOIN accounts a USING (account_id)
    GROUP BY a.branch_id
),
risk AS (
    SELECT branch_id,
           COUNT(*)                                  AS flagged_accounts,
           COUNT(*) FILTER (WHERE risk_score >= 40)  AS high_risk_accounts
    FROM v_account_risk_score GROUP BY branch_id
)
SELECT br.branch_id, br.branch_name,
       atm.atm_txns,
       COALESCE(brk.breaks, 0)                                         AS breaks,
       ROUND(100.0 * COALESCE(brk.breaks, 0) / atm.atm_txns, 2)        AS break_rate_pct,
       COALESCE(brk.break_value_tnd, 0)                                AS break_value_tnd,
       COALESCE(brk.aged_30plus_tnd, 0)                                AS aged_30plus_tnd,
       COALESCE(risk.flagged_accounts, 0)                              AS flagged_accounts,
       COALESCE(risk.high_risk_accounts, 0)                            AS high_risk_accounts,
       RANK() OVER (ORDER BY COALESCE(brk.breaks, 0)::numeric / atm.atm_txns DESC) AS break_rate_rank
FROM branches br
JOIN atm USING (branch_id)
LEFT JOIN brk  USING (branch_id)
LEFT JOIN risk USING (branch_id);

-- Alerts per week and rule (time series for a trend chart)
CREATE OR REPLACE VIEW v_kri_alerts_weekly AS
SELECT DATE_TRUNC('week', first_event_ts)::date AS week_start,
       rule_code,
       COUNT(*)                                  AS alerts
FROM v_risk_alerts
WHERE first_event_ts IS NOT NULL                 -- Benford alerts are account-level, not dated
GROUP BY 1, 2;

-- One-row executive summary
CREATE OR REPLACE VIEW v_kri_summary AS
SELECT
    (SELECT COUNT(*) FROM transactions)                                                    AS total_transactions,
    (SELECT COUNT(*) FROM v_recon_breaks)                                                  AS recon_breaks,
    ROUND(100.0 * (SELECT COUNT(*) FROM v_recon_breaks)
                / (SELECT COUNT(*) FROM transactions WHERE txn_type = 'ATM_WITHDRAWAL'), 2) AS recon_break_rate_pct,
    (SELECT COALESCE(SUM(gross_amount), 0) FROM v_recon_breaks WHERE aging_bucket = '30+ days') AS aged_30plus_tnd,
    (SELECT COALESCE(SUM(exceptions), 0) FROM v_data_quality_report WHERE severity = 'HIGH')   AS dq_high_severity_issues,
    (SELECT COUNT(*) FROM v_account_risk_score)                                            AS accounts_flagged,
    (SELECT COUNT(*) FROM v_account_risk_score WHERE risk_score >= 40)                     AS high_risk_accounts;

\echo '--- Executive summary'
SELECT * FROM v_kri_summary;

\echo '--- Branch scorecard (worst break rate first)'
SELECT branch_name, atm_txns, breaks, break_rate_pct, aged_30plus_tnd, flagged_accounts, high_risk_accounts
FROM v_kri_branch_scorecard ORDER BY break_rate_rank LIMIT 6;
