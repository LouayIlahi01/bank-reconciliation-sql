-- 02_load.sql | run from the project root (paths are relative)
SET search_path = bank, public;
\copy branches            FROM 'data/branches.csv'          WITH (FORMAT csv, HEADER true)
\copy customers           FROM 'data/customers.csv'         WITH (FORMAT csv, HEADER true)
\copy accounts            FROM 'data/accounts.csv'          WITH (FORMAT csv, HEADER true)
\copy transactions        FROM 'data/transactions.csv'      WITH (FORMAT csv, HEADER true)
\copy atm_cash_ledger     FROM 'data/atm_cash_ledger.csv'   WITH (FORMAT csv, HEADER true)
\copy audit_test.injected_anomalies FROM 'data/injected_anomalies.csv' WITH (FORMAT csv, HEADER true)
ANALYZE;

SELECT 'customers' AS tbl, COUNT(*) FROM customers
UNION ALL SELECT 'accounts', COUNT(*) FROM accounts
UNION ALL SELECT 'transactions', COUNT(*) FROM transactions
UNION ALL SELECT 'atm_cash_ledger', COUNT(*) FROM atm_cash_ledger;
