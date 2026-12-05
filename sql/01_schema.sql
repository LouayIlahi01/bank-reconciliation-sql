-- =====================================================================
-- 01_schema.sql  |  Simulated core-banking schema (100% synthetic data)
-- =====================================================================
DROP SCHEMA IF EXISTS bank CASCADE;
DROP SCHEMA IF EXISTS audit_test CASCADE;
CREATE SCHEMA bank;
CREATE SCHEMA audit_test;          -- ground truth, deliberately kept outside the "bank"
SET search_path = bank, public;

-- Single-row parameter table: thresholds live in data, not hard-coded in queries.
-- (Window frame widths such as '10 days' / '30 minutes' must stay literals in SQL.)
CREATE TABLE config (
    id                     boolean PRIMARY KEY DEFAULT true CHECK (id),
    report_date            date          NOT NULL,   -- "today" for ageing, so results are reproducible
    reporting_threshold    numeric(14,3) NOT NULL,   -- cash reporting threshold (TND)
    structuring_band       numeric(4,2)  NOT NULL,   -- deposits in [band*threshold, threshold) are suspicious
    structuring_min_count  int           NOT NULL,   -- ... if this many fall in a 10-day window
    velocity_min_count     int           NOT NULL,   -- transactions in a rolling 30 minutes
    dormant_gap_days       int           NOT NULL,   -- inactivity before "reactivation"
    dormant_min_amount     numeric(14,3) NOT NULL,   -- value moved in the 7 days after reactivation
    benford_min_n          int           NOT NULL,   -- min. observations to test an account
    benford_chi_sq_crit    numeric(6,3)  NOT NULL    -- chi-square, 8 d.f., 1% level
);
INSERT INTO config VALUES (true, DATE '2026-01-05', 5000, 0.90, 3, 10, 150, 20000, 50, 20.090);

CREATE TABLE branches (
    branch_id   int  PRIMARY KEY,
    branch_name text NOT NULL,
    city        text NOT NULL
);

CREATE TABLE customers (
    customer_id int  PRIMARY KEY,
    national_id char(8)  NOT NULL,                       -- intentionally NOT unique: duplicates must be detectable
    full_name   text NOT NULL,
    email       text,
    segment     text NOT NULL CHECK (segment IN ('RETAIL','PREMIUM','SME')),
    branch_id   int  NOT NULL REFERENCES branches,
    created_at  date NOT NULL
);

CREATE TABLE accounts (
    account_id   int  PRIMARY KEY,
    customer_id  int  NOT NULL REFERENCES customers,
    branch_id    int  NOT NULL REFERENCES branches,
    account_type text NOT NULL CHECK (account_type IN ('CURRENT','SAVINGS')),
    opened_at    date NOT NULL,
    closed_at    date,
    status       text NOT NULL CHECK (status IN ('ACTIVE','CLOSED')),
    CHECK ((status = 'CLOSED') = (closed_at IS NOT NULL))
);

-- Core banking system: the book of record
CREATE TABLE transactions (
    txn_id     bigint PRIMARY KEY,
    account_id int  NOT NULL REFERENCES accounts,
    txn_ts     timestamp NOT NULL,
    txn_type   text NOT NULL CHECK (txn_type IN
               ('CASH_DEPOSIT','ATM_WITHDRAWAL','COUNTER_WITHDRAWAL','TRANSFER_IN','TRANSFER_OUT','CARD_PAYMENT')),
    amount     numeric(14,3) NOT NULL,                   -- no sign check on purpose: the DQ layer must catch bad values
    atm_id     text
);

-- ATM switch / cash-management system: a *separate* source, no FK to the core system
CREATE TABLE atm_cash_ledger (
    ledger_id    bigint PRIMARY KEY,
    txn_ref      bigint NOT NULL,                        -- reference to transactions.txn_id (not enforced)
    account_id   int    NOT NULL,
    atm_id       text   NOT NULL,
    withdrawn_at timestamp NOT NULL,
    amount       numeric(14,3) NOT NULL
);

-- Ground truth of injected anomalies (used only by 07_validation.sql)
CREATE TABLE audit_test.injected_anomalies (
    anomaly_type text   NOT NULL,
    entity_type  text   NOT NULL,   -- txn | ledger | customer | account
    entity_id    bigint NOT NULL
);

-- Indexes chosen for the access patterns of the detection queries
CREATE INDEX ix_txn_account_ts ON transactions (account_id, txn_ts);   -- per-account windows, LAG
CREATE INDEX ix_txn_type_ts    ON transactions (txn_type, txn_ts);     -- type filters
CREATE INDEX ix_ledger_ref     ON atm_cash_ledger (txn_ref);           -- reconciliation join key
CREATE INDEX ix_ledger_acct_ts ON atm_cash_ledger (account_id, withdrawn_at);
CREATE INDEX ix_accounts_cust  ON accounts (customer_id);
CREATE INDEX ix_customers_nid  ON customers (national_id);             -- duplicate detection
