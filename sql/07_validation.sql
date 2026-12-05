-- =====================================================================
-- 07_validation.sql | Does the SQL find what was planted?
-- Compares every detection against audit_test.injected_anomalies
-- and reports recall (found / planted) and precision (real / flagged).
-- =====================================================================
SET search_path = bank, public;

CREATE OR REPLACE VIEW v_detections AS
SELECT break_type AS anomaly_type,
       CASE WHEN break_type = 'MISSING_IN_TXN_LOG' THEN 'ledger' ELSE 'txn' END AS entity_type,
       CASE WHEN break_type = 'MISSING_IN_TXN_LOG' THEN ledger_id ELSE txn_id END AS entity_id
FROM v_recon_breaks
UNION ALL SELECT check_name, entity_type, entity_id FROM v_dq_exceptions
UNION ALL SELECT rule_code, 'account', account_id::bigint FROM v_risk_alerts;

CREATE OR REPLACE VIEW v_detection_scorecard AS
WITH truth AS (SELECT DISTINCT * FROM audit_test.injected_anomalies),
     det   AS (SELECT DISTINCT * FROM v_detections)
SELECT COALESCE(t.anomaly_type, d.anomaly_type)                                   AS anomaly_type,
       COUNT(t.entity_id)                                                         AS planted,
       COUNT(d.entity_id)                                                         AS flagged,
       COUNT(*) FILTER (WHERE t.entity_id IS NOT NULL AND d.entity_id IS NOT NULL) AS true_positives,
       COUNT(d.entity_id) - COUNT(*) FILTER (WHERE t.entity_id IS NOT NULL AND d.entity_id IS NOT NULL) AS false_positives,
       COUNT(t.entity_id) - COUNT(*) FILTER (WHERE t.entity_id IS NOT NULL AND d.entity_id IS NOT NULL) AS missed,
       ROUND(100.0 * COUNT(*) FILTER (WHERE t.entity_id IS NOT NULL AND d.entity_id IS NOT NULL)
             / NULLIF(COUNT(t.entity_id), 0), 1)                                  AS recall_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE t.entity_id IS NOT NULL AND d.entity_id IS NOT NULL)
             / NULLIF(COUNT(d.entity_id), 0), 1)                                  AS precision_pct
FROM truth t
FULL JOIN det d ON  t.anomaly_type = d.anomaly_type
                AND t.entity_type  = d.entity_type
                AND t.entity_id    = d.entity_id
GROUP BY 1;

\echo '--- Detection scorecard (recall = found / planted, precision = real / flagged)'
SELECT * FROM v_detection_scorecard ORDER BY anomaly_type;

\echo '--- Flagged but not planted (inspect each: are they true positives the generator did not label?)'
SELECT d.anomaly_type, d.entity_type, d.entity_id
FROM (SELECT DISTINCT * FROM v_detections) d
WHERE NOT EXISTS (SELECT 1 FROM audit_test.injected_anomalies t
                  WHERE t.anomaly_type = d.anomaly_type AND t.entity_type = d.entity_type AND t.entity_id = d.entity_id)
ORDER BY 1, 3;
