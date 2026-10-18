/* dag.yml
dag: the_close
schedule: nightly
tasks:
  payments_history:
    materialized: incremental
    depends_on: [raw_payments]
  fx_rates_history:
    materialized: incremental
    depends_on: [raw_fx_rates]
  merchants_history:
    materialized: incremental
    depends_on: [raw_merchants]
  fct_payments:
    materialized: table
    depends_on: [payments_history, fx_rates_history, merchants_history]
    tests:
      - unique: payment_id
*/

-- task: payments_history
-- settled / _correction_for are not in every landing's schema: the natural join
-- resolves them to raw_payments' columns when present, else to d's NULLs.
SELECT payment_id, merchant_id, amount, currency, status, settled,
       created_at, captured_at, updated_at, metadata, _batch_id,
       _correction_for, _loaded_at
FROM raw_payments
NATURAL LEFT JOIN (SELECT NULL AS settled, NULL AS _correction_for) d
{% if is_incremental() %}
WHERE _loaded_at > (SELECT COALESCE(max(_loaded_at), '1900-01-01') FROM {{ this }})
{% endif %}
;

-- task: fx_rates_history
SELECT rate_date, currency, usd_rate, _batch_id, _loaded_at
FROM raw_fx_rates
{% if is_incremental() %}
WHERE _loaded_at > (SELECT COALESCE(max(_loaded_at), '1900-01-01') FROM {{ this }})
{% endif %}
;

-- task: merchants_history
SELECT merchant_id, name, country, is_test, _batch_id, _loaded_at
FROM raw_merchants
{% if is_incremental() %}
WHERE _loaded_at > (SELECT COALESCE(max(_loaded_at), '1900-01-01') FROM {{ this }})
{% endif %}
;

-- task: fct_payments
WITH p AS (
  -- normalise NULL tokens, whitespace and time zones once
  SELECT payment_id,
         TRIM(merchant_id) AS merchant_id,
         CASE WHEN TRIM(amount) IN ('', '\N', 'NULL', 'null', 'None', 'nan') THEN NULL ELSE TRIM(amount) END AS amount,
         UPPER(TRIM(currency)) AS currency,
         LOWER(TRIM(status)) AS status,
         CASE WHEN TRIM(settled) IN ('', '\N', 'NULL', 'null', 'None', 'nan') THEN NULL ELSE TRIM(settled) END AS settled,
         CASE WHEN TRIM(created_at) IN ('', '\N', 'NULL', 'null', 'None') THEN NULL
              ELSE datetime(substr(TRIM(created_at), 1, 19) || substr(TRIM(created_at), 20)
                            || CASE WHEN length(substr(TRIM(created_at), 20)) = 3 THEN ':00' ELSE '' END) END AS created_utc,
         CASE WHEN TRIM(captured_at) IN ('', '\N', 'NULL', 'null', 'None') THEN NULL
              ELSE datetime(substr(TRIM(captured_at), 1, 19) || substr(TRIM(captured_at), 20)
                            || CASE WHEN length(substr(TRIM(captured_at), 20)) = 3 THEN ':00' ELSE '' END) END AS captured_utc,
         metadata,
         COALESCE(NULLIF(NULLIF(TRIM(_correction_for), ''), '\N'), _batch_id) AS eff_day,
         _loaded_at
  FROM payments_history
),

payments_latest AS (
  -- the last state: latest business day wins, a restatement of a day replaces the original
  SELECT *
  FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY payment_id ORDER BY eff_day DESC, _loaded_at DESC) AS rn
    FROM p
  )
  WHERE rn = 1
),

order_refs AS (
  SELECT payment_id, order_ref
  FROM (
    SELECT payment_id,
           CAST(json_extract(metadata, '$.order_ref') AS TEXT) AS order_ref,
           ROW_NUMBER() OVER (PARTITION BY payment_id ORDER BY eff_day DESC, _loaded_at DESC) AS rn
    FROM p
    WHERE json_valid(metadata) AND json_extract(metadata, '$.order_ref') IS NOT NULL
  )
  WHERE rn = 1
),

settled_days AS (
  -- 1 settlement per payment per day: a day sent again replaces the earlier copy
  SELECT payment_id, eff_day, settled
  FROM (
    SELECT payment_id, eff_day, settled,
           ROW_NUMBER() OVER (PARTITION BY payment_id, eff_day ORDER BY _loaded_at DESC) AS rn
    FROM p
  )
  WHERE rn = 1
),

settled_totals AS (
  SELECT payment_id,
         SUM(CAST(settled AS REAL)) AS total_settled,
         SUM(CASE WHEN eff_day <= '2026-10-12' THEN CAST(settled AS REAL) ELSE 0 END) AS period_settled
  FROM settled_days
  GROUP BY payment_id
),

fx AS (
  SELECT rate_date, currency, usd_rate
  FROM (
    SELECT TRIM(rate_date) AS rate_date, UPPER(TRIM(currency)) AS currency, CAST(usd_rate AS REAL) AS usd_rate,
           ROW_NUMBER() OVER (PARTITION BY TRIM(rate_date), UPPER(TRIM(currency)) ORDER BY _loaded_at DESC) AS rn
    FROM fx_rates_history
    WHERE TRIM(usd_rate) NOT IN ('', '\N', 'NULL', 'null', 'None', 'nan') AND usd_rate IS NOT NULL
  )
  WHERE rn = 1
),

merchants_snap AS (
  SELECT merchant_id, _batch_id,
         CASE WHEN TRIM(country) IN ('', '\N', 'NULL', 'null', 'None') THEN NULL ELSE UPPER(TRIM(country)) END AS country,
         LOWER(TRIM(is_test)) AS is_test
  FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY TRIM(merchant_id), _batch_id ORDER BY _loaded_at DESC) AS rn
    FROM merchants_history
  )
  WHERE rn = 1
),

base AS (
  SELECT pl.*,
         -- country as of the creation day, else the earliest copy we hold
         COALESCE(
           (SELECT m.country FROM merchants_snap m
             WHERE m.merchant_id = pl.merchant_id AND m._batch_id <= date(pl.created_utc)
             ORDER BY m._batch_id DESC LIMIT 1),
           (SELECT m.country FROM merchants_snap m
             WHERE m.merchant_id = pl.merchant_id
             ORDER BY m._batch_id ASC LIMIT 1)) AS merchant_country,
         (SELECT m.is_test FROM merchants_snap m
           WHERE m.merchant_id = pl.merchant_id
           ORDER BY m._batch_id DESC LIMIT 1) AS is_test,
         CASE WHEN pl.currency = 'USD' THEN 1.0
              ELSE (SELECT f.usd_rate FROM fx f
                     WHERE f.currency = pl.currency AND f.rate_date <= date(pl.created_utc)
                     ORDER BY f.rate_date DESC LIMIT 1) END AS usd_rate,
         POWER(10, CASE WHEN pl.currency IN ('JPY', 'KRW', 'VND', 'CLP', 'ISK', 'UGX', 'PYG', 'XAF', 'XOF') THEN 0
                        WHEN pl.currency IN ('KWD', 'BHD', 'OMR', 'JOD', 'TND', 'LYD', 'IQD') THEN 3
                        ELSE 2 END) AS minor
  FROM payments_latest pl
)

SELECT
  b.payment_id,
  CASE WHEN b.status IN ('authorized', 'captured', 'failed', 'voided', 'disputed') THEN b.status END AS status,
  ROUND(CAST(b.amount AS REAL) * b.usd_rate / b.minor, 2) AS amount_usd,
  ROUND(st.total_settled * b.usd_rate / b.minor, 2) AS settled_usd,
  ROUND(st.period_settled * b.usd_rate / b.minor, 2) AS settled_in_period_usd,
  strftime('%Y-%m-%dT%H:%M:%SZ', b.captured_utc) AS captured_at,
  o.order_ref,
  b.merchant_country
FROM base b
LEFT JOIN settled_totals st ON st.payment_id = b.payment_id
LEFT JOIN order_refs o ON o.payment_id = b.payment_id
WHERE COALESCE(b.is_test, 'f') NOT IN ('t', 'true', '1', 'y', 'yes');
