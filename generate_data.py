#!/usr/bin/env python3
"""
Synthetic core-banking data generator with *labelled* injected anomalies.

Everything here is fictional. Nothing comes from a real bank.

Outputs CSV files in ./data :
  branches, customers, accounts, transactions, atm_cash_ledger
  injected_anomalies  -> ground truth used by sql/07_validation.sql
                         to measure recall / precision of the SQL rules.
"""
import argparse
import warnings
from pathlib import Path

import numpy as np
import pandas as pd

warnings.filterwarnings("ignore", category=DeprecationWarning)

YEAR_START = np.datetime64("2025-01-01")
YEAR_END = np.datetime64("2026-01-01")          # exclusive
REPORT_DATE = np.datetime64("2026-01-05")       # must match sql/01_schema.sql

FIRST = ["Mohamed", "Ahmed", "Sami", "Yassine", "Amine", "Walid", "Karim", "Hichem", "Slim", "Nizar",
         "Fares", "Oussama", "Aymen", "Mehdi", "Rami", "Sarra", "Ines", "Mariem", "Rim", "Nour",
         "Salma", "Yosra", "Emna", "Hajer", "Amel", "Khaoula", "Dorra", "Cyrine", "Wafa", "Meriem"]
LAST = ["Ben Salah", "Trabelsi", "Gharbi", "Jebali", "Mejri", "Bouazizi", "Chaabane", "Ben Ammar",
        "Khemiri", "Hamdi", "Sassi", "Mansouri", "Dridi", "Zouari", "Kacem", "Ayari", "Maaloul",
        "Belhaj", "Ferchichi", "Karray", "Hammami", "Bouzid", "Slimani", "Rekik", "Thabet", "Nasri",
        "Ouertani", "Bahri", "Lahmar", "Chebbi"]
CITIES = ["Tunis", "Ariana", "Ben Arous", "Manouba", "Sousse", "Sfax", "Monastir", "Nabeul",
          "Bizerte", "Gabes", "Kairouan", "Gafsa"]

TYPES = ["CASH_DEPOSIT", "ATM_WITHDRAWAL", "COUNTER_WITHDRAWAL", "TRANSFER_IN", "TRANSFER_OUT", "CARD_PAYMENT"]
TYPE_P = [0.12, 0.27, 0.05, 0.14, 0.14, 0.28]
MU = {"RETAIL": 4.2, "PREMIUM": 5.0, "SME": 5.4}
ATM_AMOUNTS = np.array([20, 30, 40, 50, 60, 80, 100, 120, 150, 200, 250, 300, 400, 500])
ATM_P = np.array([8, 6, 8, 14, 6, 8, 14, 5, 8, 10, 4, 5, 3, 1], dtype=float)
ATM_P /= ATM_P.sum()
HOUR_P = np.array([1, 1, 1, 1, 1, 2, 3, 5, 8, 10, 10, 9, 8, 8, 9, 10, 10, 9, 7, 5, 3, 2, 1, 1], dtype=float)
HOUR_P /= HOUR_P.sum()


def sec_of_day(rng, n, business_only=False):
    if business_only:
        return rng.integers(9 * 3600, 17 * 3600, n)
    hour = rng.choice(24, n, p=HOUR_P)
    return hour * 3600 + rng.integers(0, 3600, n)


def to_ts(days, secs):
    days = np.atleast_1d(np.asarray(days)).astype("datetime64[D]").astype("datetime64[s]")
    return days + np.atleast_1d(np.asarray(secs)).astype("timedelta64[s]")


def rand_days(rng, n, start=YEAR_START, end=YEAR_END):
    span = int((end - start).astype(int))
    return start + rng.integers(0, span, n).astype("timedelta64[D]")


def build_customers(rng, n=5000, n_dup=60):
    ids = np.arange(10001, 10001 + n)
    national = rng.choice(np.arange(10_000_000, 99_999_999), size=n, replace=False)
    first, last = rng.choice(FIRST, n), rng.choice(LAST, n)
    created = np.datetime64("2018-01-01") + rng.integers(0, 2557, n).astype("timedelta64[D]")
    cust = pd.DataFrame({
        "customer_id": ids, "national_id": national.astype(str),
        "full_name": [f"{f} {l}" for f, l in zip(first, last)],
        "email": [f"{f.lower()}.{l.lower().replace(' ', '')}{i}@example.com" for f, l, i in zip(first, last, ids)],
        "segment": rng.choice(["RETAIL", "PREMIUM", "SME"], n, p=[0.75, 0.10, 0.15]),
        "branch_id": rng.integers(1, 13, n), "created_at": created,
    })
    # --- injected duplicate customers: same national_id, name written differently, created later
    eligible = cust[cust.created_at < np.datetime64("2024-06-01")]
    src = eligible.sample(n_dup, random_state=int(rng.integers(1_000_000)))
    dups = src.copy()
    dups["customer_id"] = np.arange(15001, 15001 + n_dup)
    dups["created_at"] = src.created_at.values + rng.integers(30, 400, n_dup).astype("timedelta64[D]")
    names = []
    for i, nm in enumerate(src.full_name):
        f, l = nm.split(" ", 1)
        names.append([nm.upper(), f"{l} {f}", f"{f} {l[:-1]}", f"{f} {l}"][i % 4])
    dups["full_name"] = names
    dups["email"] = [f"{n_.lower().replace(' ', '.')}.{k}@example.org" for k, n_ in enumerate(names)]
    cust = pd.concat([cust, dups], ignore_index=True)
    # --- injected missing e-mails
    cust.loc[rng.choice(len(cust), 150, replace=False), "email"] = np.nan
    truth = [("DUPLICATE_CUSTOMER", "customer", i) for i in dups.customer_id]
    truth += [("MISSING_EMAIL", "customer", i) for i in cust.loc[cust.email.isna(), "customer_id"]]
    return cust, truth


def build_accounts(rng, cust):
    n_acc = 1 + (rng.random(len(cust)) < 0.4)
    acc = cust.loc[cust.index.repeat(n_acc), ["customer_id", "segment", "branch_id", "created_at"]].reset_index(drop=True)
    acc.insert(0, "account_id", np.arange(200001, 200001 + len(acc)))
    other = rng.integers(1, 13, len(acc))
    acc["branch_id"] = np.where(rng.random(len(acc)) < 0.9, acc.branch_id, other)
    acc["account_type"] = rng.choice(["CURRENT", "SAVINGS"], len(acc), p=[0.7, 0.3])
    opened = acc.created_at.values + rng.integers(0, 31, len(acc)).astype("timedelta64[D]")
    acc["opened_at"] = np.minimum(opened, np.datetime64("2024-12-31"))
    closed_mask = rng.random(len(acc)) < 0.03
    closed = np.datetime64("2025-03-01") + rng.integers(0, 245, len(acc)).astype("timedelta64[D]")
    acc["closed_at"] = pd.to_datetime(np.where(closed_mask, closed, np.datetime64("NaT")))
    acc["status"] = np.where(closed_mask, "CLOSED", "ACTIVE")
    acc["weight"] = rng.exponential(1.0, len(acc))
    return acc.drop(columns=["created_at"])


def normal_transactions(rng, acc, n):
    w = acc.weight.values.copy()
    w[acc.get("special_zero", pd.Series(False, index=acc.index)).values] = 0
    idx = rng.choice(len(acc), n, p=w / w.sum())
    types = rng.choice(TYPES, n, p=TYPE_P)
    days = rand_days(rng, n)
    secs = sec_of_day(rng, n)
    # no activity after an account is closed
    closed = acc.closed_at.values.astype("datetime64[D]")[idx]
    m = ~np.isnat(closed) & (days >= closed)
    span = (closed[m] - YEAR_START).astype(int)
    days[m] = YEAR_START + (rng.random(m.sum()) * span).astype(int).astype("timedelta64[D]")
    mu = acc.segment.map(MU).values[idx]
    amt = np.exp(rng.normal(mu, 1.6))
    amt = np.where(types == "ATM_WITHDRAWAL", rng.choice(ATM_AMOUNTS, n, p=ATM_P), amt)
    amt = np.where(types == "COUNTER_WITHDRAWAL", np.round(np.exp(rng.normal(mu + 0.7, 1.2)), -1).clip(10), amt)
    amt = np.where(types == "CASH_DEPOSIT", np.round(np.exp(rng.normal(mu + 0.5, 1.2))).clip(5), amt)
    tx = pd.DataFrame({"account_id": acc.account_id.values[idx], "txn_ts": to_ts(days, secs),
                       "txn_type": types, "amount": np.round(np.clip(amt, 0.5, None), 3), "gt": None, "src": "normal"})
    return tx


def special_transactions(rng, acc):
    """Risk scenarios with known answers. Returns (rows, truth)."""
    rows, truth = [], []
    active = acc[(acc.status == "ACTIVE") & (acc.segment != "PREMIUM")].account_id.values
    pick = rng.permutation(active)
    structuring, decoy, velocity, vel_decoy, dormant, benford = (pick[0:25], pick[25:40], pick[40:60],
                                                                  pick[60:70], pick[70:85], pick[85:93])

    def add(account, ts, typ, amount):
        rows.append((int(account), ts, typ, float(amount), None, "special"))

    for a in structuring:                                    # 5-9 cash deposits just under threshold in ~8 days
        start = np.datetime64("2025-02-01") + int(rng.integers(0, 320))
        k = int(rng.integers(5, 10))
        for off in np.sort(rng.integers(0, 9, k)):
            add(a, to_ts(start + int(off), sec_of_day(rng, 1, True))[0], "CASH_DEPOSIT", rng.integers(4500, 4991))
    for a in decoy:                                          # innocent: only 2 deposits near threshold
        start = np.datetime64("2025-02-01") + int(rng.integers(0, 320))
        for off in (0, 3):
            add(a, to_ts(start + off, sec_of_day(rng, 1, True))[0], "CASH_DEPOSIT", rng.integers(4600, 4951))
    for a in velocity:                                       # 14-30 payments in 20 minutes
        day = np.datetime64("2025-01-10") + int(rng.integers(0, 340))
        s0 = int(sec_of_day(rng, 1, True)[0])
        for off in rng.integers(0, 1200, int(rng.integers(14, 31))):
            add(a, to_ts(day, s0 + off)[0], rng.choice(["CARD_PAYMENT", "TRANSFER_OUT"]), np.round(np.exp(rng.normal(5, 0.8)), 3))
    for a in vel_decoy:                                      # innocent: 7 payments in 30 minutes
        day = np.datetime64("2025-01-10") + int(rng.integers(0, 340))
        s0 = int(sec_of_day(rng, 1, True)[0])
        for off in rng.integers(0, 1800, 7):
            add(a, to_ts(day, s0 + off)[0], "CARD_PAYMENT", np.round(np.exp(rng.normal(4.5, 0.8)), 3))
    for a in dormant:                                        # quiet for 8+ months, then a burst of large transfers
        for d in rng.integers(0, 45, 3):
            add(a, to_ts(np.datetime64("2025-01-05") + int(d), sec_of_day(rng, 1)[0])[0],
                rng.choice(["TRANSFER_IN", "CARD_PAYMENT"]), np.round(np.exp(rng.normal(4.5, 0.7)), 3))
        day = np.datetime64("2025-10-25") + int(rng.integers(0, 46))
        for off in np.sort(rng.integers(0, 2 * 86400, 4)):
            add(a, to_ts(day, int(off))[0], "TRANSFER_OUT", rng.integers(6000, 30001))
    for a in benford:                                        # fabricated amounts: first digit skewed to 5-9
        p = np.array([2, 3, 5, 8, 20, 20, 17, 15, 10], dtype=float)
        p /= p.sum()
        digits = rng.choice(np.arange(1, 10), 120, p=p)
        mag = rng.choice([100, 1000], 120)
        amts = np.round(digits * mag + rng.random(120) * mag, 3)
        for amt, d in zip(amts, rand_days(rng, 120)):
            add(a, to_ts(d, sec_of_day(rng, 1)[0])[0], "TRANSFER_OUT", amt)
    for name, accounts in [("STRUCTURING", structuring), ("VELOCITY", velocity),
                           ("DORMANT_REACTIVATION", dormant), ("BENFORD_FABRICATION", benford)]:
        truth += [(name, "account", int(a)) for a in accounts]
    df = pd.DataFrame(rows, columns=["account_id", "txn_ts", "txn_type", "amount", "gt", "src"])
    df["txn_ts"] = pd.to_datetime(df.txn_ts)
    return df, truth, set(map(int, dormant))


def inject_txn_quality_issues(rng, tx, acc):
    """Row-level data-quality defects on ordinary (non-ATM) rows."""
    opened = acc.set_index("account_id").opened_at
    closed = acc.set_index("account_id").closed_at
    base = tx[(tx.src == "normal") & (tx.txn_type != "ATM_WITHDRAWAL")]
    on_closed = base[base.account_id.map(closed).notna()]
    after_close = rng.choice(on_closed.index, 30, replace=False)
    open_acct = base[base.account_id.map(closed).isna()].index          # keep injections disjoint
    rest = rng.permutation(open_acct.difference(after_close))
    before_open, non_pos, future, dup_src = rest[:40], rest[40:65], rest[65:85], rest[85:120]

    c = tx.loc[after_close, "account_id"].map(closed).values
    tx.loc[after_close, "txn_ts"] = to_ts(c + rng.integers(1, 45, 30).astype("timedelta64[D]"), sec_of_day(rng, 30))
    tx.loc[after_close, "gt"] = "TXN_AFTER_ACCOUNT_CLOSE"
    o = tx.loc[before_open, "account_id"].map(opened).values
    tx.loc[before_open, "txn_ts"] = to_ts(o - rng.integers(1, 60, 40).astype("timedelta64[D]"), sec_of_day(rng, 40))
    tx.loc[before_open, "gt"] = "TXN_BEFORE_ACCOUNT_OPEN"
    tx.loc[non_pos, "amount"] = np.where(rng.random(25) < 0.4, 0.0, -tx.loc[non_pos, "amount"].values)
    tx.loc[non_pos, "gt"] = "NON_POSITIVE_AMOUNT"
    tx.loc[future, "txn_ts"] = to_ts(np.datetime64("2026-01-10") + rng.integers(0, 50, 20).astype("timedelta64[D]"), sec_of_day(rng, 20))
    tx.loc[future, "gt"] = "FUTURE_DATED_TXN"
    dups = tx.loc[dup_src].copy()
    dups["gt"] = "DUPLICATE_TXN"
    return pd.concat([tx, dups], ignore_index=True)


def build_ledger(rng, tx, acc):
    """ATM cash ledger = separate system. Injects 5 kinds of reconciliation break."""
    atm = tx[tx.txn_type == "ATM_WITHDRAWAL"].copy()
    n = len(atm)
    w = np.where(atm.txn_ts >= np.datetime64("2025-11-20"), 6.0, 1.0)          # more recent breaks -> aging buckets
    pick = rng.choice(n, 150 + 120 + 80 + 30, replace=False, p=w / w.sum())
    miss, mism, dup, acct = pick[:150], pick[150:270], pick[270:350], pick[350:]
    ref_err = miss[:60]                                                        # in ledger under a wrong reference
    pure_miss = miss[60:]

    branch = acc.set_index("account_id").branch_id
    led = pd.DataFrame({
        "txn_ref": atm.txn_id.values, "account_id": atm.account_id.values,
        "withdrawn_at": atm.txn_ts.values + rng.integers(0, 120, n).astype("timedelta64[s]"),
        "amount": atm.amount.values, "gt": None})
    led["atm_id"] = [f"ATM{branch[a]:02d}-{1 + a % 3}" for a in led.account_id]
    truth = []

    d = rng.choice([-1, 1], len(mism)) * rng.integers(1, 51, len(mism)) * 10
    base = led.amount.values[mism]
    led.loc[mism, "amount"] = np.where(base + d > 0, base + d, base + np.abs(d))
    truth += [("AMOUNT_MISMATCH", "txn", int(i)) for i in atm.txn_id.values[mism]]

    others = acc.account_id.values
    led.loc[acct, "account_id"] = [int(rng.choice(others[others != a])) for a in led.account_id.values[acct]]
    truth += [("ACCOUNT_MISMATCH", "txn", int(i)) for i in atm.txn_id.values[acct]]

    dup_rows = led.iloc[dup].copy()
    dup_rows["withdrawn_at"] += np.timedelta64(1, "s")
    truth += [("DUPLICATE_LEDGER", "txn", int(i)) for i in atm.txn_id.values[dup]]

    led.loc[ref_err, "txn_ref"] = atm.txn_id.values[ref_err] + 5_000_000
    truth += [("REFERENCE_ERROR", "txn", int(i)) for i in atm.txn_id.values[ref_err]]

    keep = np.ones(n, bool)
    keep[pure_miss] = False
    truth += [("MISSING_IN_LEDGER", "txn", int(i)) for i in atm.txn_id.values[pure_miss]]
    led = led[keep]

    orph = pd.DataFrame({
        "txn_ref": 9_000_000 + np.arange(40), "account_id": rng.choice(others, 40),
        "withdrawn_at": to_ts(rand_days(rng, 40), sec_of_day(rng, 40)),
        "amount": rng.choice(ATM_AMOUNTS, 40, p=ATM_P).astype(float), "gt": "MISSING_IN_TXN_LOG"})
    orph["atm_id"] = [f"ATM{branch[a]:02d}-{1 + a % 3}" for a in orph.account_id]

    led = pd.concat([led, dup_rows, orph], ignore_index=True).sort_values("withdrawn_at", kind="stable")
    led.insert(0, "ledger_id", np.arange(5_000_001, 5_000_001 + len(led)))
    truth += [("MISSING_IN_TXN_LOG", "ledger", int(i)) for i in led.loc[led["gt"] == "MISSING_IN_TXN_LOG", "ledger_id"]]
    return led[["ledger_id", "txn_ref", "account_id", "atm_id", "withdrawn_at", "amount"]], truth


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--n-txn", type=int, default=200_000, help="ordinary transactions (anomalies come on top)")
    ap.add_argument("--out", default="data")
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)
    out = Path(args.out)
    out.mkdir(exist_ok=True)

    cust, truth = build_customers(rng)
    acc = build_accounts(rng, cust)
    spec, t_risk, dormant = special_transactions(rng, acc)
    acc["special_zero"] = acc.account_id.isin(dormant)         # dormant accounts only get their scripted activity
    tx = normal_transactions(rng, acc, args.n_txn)
    tx = pd.concat([tx, spec], ignore_index=True)
    tx = inject_txn_quality_issues(rng, tx, acc)
    tx = tx.sort_values("txn_ts", kind="stable").reset_index(drop=True)
    tx.insert(0, "txn_id", np.arange(1_000_001, 1_000_001 + len(tx)))
    tx["atm_id"] = None
    br = acc.set_index("account_id").branch_id
    m = tx.txn_type == "ATM_WITHDRAWAL"
    tx.loc[m, "atm_id"] = [f"ATM{br[a]:02d}-{1 + a % 3}" for a in tx.loc[m, "account_id"]]

    ledger, t_recon = build_ledger(rng, tx, acc)
    truth += t_risk + t_recon
    truth += [(g, "txn", int(i)) for g, i in zip(tx["gt"], tx.txn_id) if g]

    pd.DataFrame({"branch_id": range(1, 13), "branch_name": [f"Agence {c}" for c in CITIES], "city": CITIES}).to_csv(out / "branches.csv", index=False)
    cust.drop(columns=[]).to_csv(out / "customers.csv", index=False, date_format="%Y-%m-%d")
    acc.drop(columns=["segment", "weight", "special_zero"]).to_csv(out / "accounts.csv", index=False, date_format="%Y-%m-%d")
    tx[["txn_id", "account_id", "txn_ts", "txn_type", "amount", "atm_id"]].to_csv(out / "transactions.csv", index=False)
    ledger.to_csv(out / "atm_cash_ledger.csv", index=False)
    pd.DataFrame(truth, columns=["anomaly_type", "entity_type", "entity_id"]).to_csv(out / "injected_anomalies.csv", index=False)

    print(f"customers={len(cust):,} accounts={len(acc):,} transactions={len(tx):,} ledger={len(ledger):,} injected={len(truth):,}")


if __name__ == "__main__":
    main()
