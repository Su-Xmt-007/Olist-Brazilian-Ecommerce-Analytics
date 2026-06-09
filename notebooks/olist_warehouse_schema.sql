-- =============================================================================
-- OLIST E-COMMERCE DATA WAREHOUSE — PRODUCTION-GRADE POSTGRESQL SCHEMA
-- Version: 2.0 | Redesigned from Project Audit
-- Architecture: Star Schema | SCD Type 2 on Customer & Product dims
-- =============================================================================

-- =============================================================================
-- EXTENSIONS & SETTINGS
-- =============================================================================
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS pg_trgm;  -- for fuzzy text search on categories

SET TIME ZONE 'America/Sao_Paulo';

-- =============================================================================
-- SCHEMA SETUP
-- =============================================================================
CREATE SCHEMA IF NOT EXISTS warehouse;
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS mart;
CREATE SCHEMA IF NOT EXISTS audit;

-- =============================================================================
-- AUDIT LOG TABLE (tracks ETL runs and data quality issues)
-- =============================================================================
CREATE TABLE audit.etl_run_log (
    run_id          SERIAL PRIMARY KEY,
    run_timestamp   TIMESTAMPTZ DEFAULT NOW(),
    pipeline_step   VARCHAR(100),
    records_in      INTEGER,
    records_out     INTEGER,
    records_dropped INTEGER,
    null_flags      JSONB,          -- column-level null counts as JSON
    status          VARCHAR(20) CHECK (status IN ('SUCCESS','WARNING','FAILED')),
    notes           TEXT
);

CREATE TABLE audit.data_quality_issues (
    issue_id        SERIAL PRIMARY KEY,
    detected_at     TIMESTAMPTZ DEFAULT NOW(),
    table_name      VARCHAR(100),
    column_name     VARCHAR(100),
    issue_type      VARCHAR(50),    -- NULL, DUPLICATE, INVALID_DATE, REF_INTEGRITY
    record_count    INTEGER,
    sample_values   TEXT,
    resolution      VARCHAR(50),    -- DROPPED, IMPUTED, FLAGGED, UNKNOWN_DIM
    resolved        BOOLEAN DEFAULT FALSE
);

-- =============================================================================
-- DIM DATE — Spine for all date-based reporting
-- Grain: One row per calendar day (2015-01-01 to 2025-12-31)
-- No FK to facts; facts reference this via date-type columns cast to DATE
-- =============================================================================
CREATE TABLE warehouse.dim_date (
    date_key            INTEGER PRIMARY KEY,    -- YYYYMMDD integer surrogate
    full_date           DATE NOT NULL UNIQUE,
    day_of_week         SMALLINT,               -- 1=Mon … 7=Sun (ISO)
    day_name            VARCHAR(10),
    day_of_month        SMALLINT,
    day_of_year         SMALLINT,
    week_of_year        SMALLINT,
    month_number        SMALLINT,
    month_name          VARCHAR(10),
    quarter             SMALLINT,
    year                SMALLINT,
    year_month          CHAR(7),                -- 'YYYY-MM'
    is_weekend          BOOLEAN,
    is_brazilian_holiday BOOLEAN DEFAULT FALSE,
    fiscal_year         SMALLINT,
    fiscal_quarter      SMALLINT
);

-- Populate dim_date 2015-01-01 to 2025-12-31
INSERT INTO warehouse.dim_date
SELECT
    TO_CHAR(d, 'YYYYMMDD')::INTEGER                     AS date_key,
    d::DATE                                             AS full_date,
    EXTRACT(ISODOW FROM d)::SMALLINT                    AS day_of_week,
    TO_CHAR(d, 'Day')                                   AS day_name,
    EXTRACT(DAY   FROM d)::SMALLINT                     AS day_of_month,
    EXTRACT(DOY   FROM d)::SMALLINT                     AS day_of_year,
    EXTRACT(WEEK  FROM d)::SMALLINT                     AS week_of_year,
    EXTRACT(MONTH FROM d)::SMALLINT                     AS month_number,
    TO_CHAR(d, 'Month')                                 AS month_name,
    EXTRACT(QUARTER FROM d)::SMALLINT                   AS quarter,
    EXTRACT(YEAR  FROM d)::SMALLINT                     AS year,
    TO_CHAR(d, 'YYYY-MM')                               AS year_month,
    EXTRACT(ISODOW FROM d) IN (6,7)                     AS is_weekend,
    FALSE                                               AS is_brazilian_holiday,
    EXTRACT(YEAR  FROM d)::SMALLINT                     AS fiscal_year,
    EXTRACT(QUARTER FROM d)::SMALLINT                   AS fiscal_quarter
FROM   generate_series('2015-01-01'::DATE, '2025-12-31'::DATE, '1 day') AS d;

-- Mark known Brazilian public holidays (major ones; extend as needed)
UPDATE warehouse.dim_date SET is_brazilian_holiday = TRUE
WHERE  full_date IN (
    '2017-01-01','2017-04-14','2017-04-21','2017-05-01',
    '2017-06-15','2017-09-07','2017-10-12','2017-11-02',
    '2017-11-15','2017-12-25',
    '2018-01-01','2018-03-30','2018-04-21','2018-05-01',
    '2018-05-31','2018-09-07','2018-10-12','2018-11-02',
    '2018-11-15','2018-12-25'
);

-- =============================================================================
-- DIM GEOGRAPHY — Normalised from customer + seller zip prefixes
-- Grain: One row per unique zip_code_prefix + city + state combination
-- SCD Type 1 (overwrite) — geography rarely needs history
-- =============================================================================
CREATE TABLE warehouse.dim_geography (
    geo_key             SERIAL PRIMARY KEY,
    zip_code_prefix     CHAR(5) NOT NULL,
    city                VARCHAR(100),
    state               CHAR(2) NOT NULL,
    region              VARCHAR(20),            -- derived: Norte/Sul/Sudeste/etc.
    latitude            NUMERIC(9,6),
    longitude           NUMERIC(9,6),
    -- Data quality flags
    city_standardised   BOOLEAN DEFAULT FALSE,  -- TRUE after fuzzy-match fix
    created_at          TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (zip_code_prefix, state)
);

-- Unknown/default geography record (for unmatched joins)
INSERT INTO warehouse.dim_geography
    (geo_key, zip_code_prefix, city, state, region)
VALUES (-1, '00000', 'Unknown', 'XX', 'Unknown');

-- =============================================================================
-- DIM CUSTOMER — SCD Type 2
-- Grain: One row per customer_unique_id version (tracks address changes)
-- customer_unique_id is the durable business key; customer_key is surrogate
-- =============================================================================
CREATE TABLE warehouse.dim_customer (
    customer_key        SERIAL PRIMARY KEY,     -- surrogate
    customer_unique_id  VARCHAR(64) NOT NULL,   -- business key (stable)
    customer_id         VARCHAR(64),            -- transactional ID (changes per order)
    geo_key             INTEGER REFERENCES warehouse.dim_geography(geo_key),
    zip_code_prefix     CHAR(5),
    city                VARCHAR(100),
    state               CHAR(2),
    -- RFM segment (updated on each ETL run — Type 1 within Type 2 row)
    rfm_segment         VARCHAR(30) DEFAULT 'Unknown',
    rfm_score           CHAR(3),                -- e.g. '555'
    recency_days        INTEGER,
    frequency           INTEGER,
    monetary            NUMERIC(12,2),
    -- SCD Type 2 tracking
    effective_from      DATE NOT NULL DEFAULT '2000-01-01',
    effective_to        DATE NOT NULL DEFAULT '9999-12-31',
    is_current          BOOLEAN NOT NULL DEFAULT TRUE,
    -- Audit
    created_at          TIMESTAMPTZ DEFAULT NOW(),
    updated_at          TIMESTAMPTZ DEFAULT NOW()
);

-- Unknown customer record
INSERT INTO warehouse.dim_customer
    (customer_key, customer_unique_id, customer_id, rfm_segment, state)
VALUES (-1, 'UNKNOWN', 'UNKNOWN', 'Unknown', 'XX');

CREATE INDEX idx_dim_customer_unique_id ON warehouse.dim_customer(customer_unique_id);
CREATE INDEX idx_dim_customer_current   ON warehouse.dim_customer(is_current) WHERE is_current;
CREATE INDEX idx_dim_customer_segment   ON warehouse.dim_customer(rfm_segment);
CREATE INDEX idx_dim_customer_state     ON warehouse.dim_customer(state);

-- =============================================================================
-- DIM SELLER — SCD Type 2
-- Grain: One row per seller version (tracks location changes)
-- =============================================================================
CREATE TABLE warehouse.dim_seller (
    seller_key          SERIAL PRIMARY KEY,
    seller_id           VARCHAR(64) NOT NULL,   -- business key
    geo_key             INTEGER REFERENCES warehouse.dim_geography(geo_key),
    zip_code_prefix     CHAR(5),
    city                VARCHAR(100),
    state               CHAR(2),
    -- SCD Type 2
    effective_from      DATE NOT NULL DEFAULT '2000-01-01',
    effective_to        DATE NOT NULL DEFAULT '9999-12-31',
    is_current          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at          TIMESTAMPTZ DEFAULT NOW()
);

INSERT INTO warehouse.dim_seller
    (seller_key, seller_id, state)
VALUES (-1, 'UNKNOWN', 'XX');

CREATE INDEX idx_dim_seller_id ON warehouse.dim_seller(seller_id);

-- =============================================================================
-- DIM CATEGORY — Static lookup
-- Grain: One row per unique category (Portuguese + English names)
-- =============================================================================
CREATE TABLE warehouse.dim_category (
    category_key            SERIAL PRIMARY KEY,
    category_name_pt        VARCHAR(100),       -- Portuguese original
    category_name_en        VARCHAR(100),       -- English translation
    category_group          VARCHAR(50),        -- derived: Home/Electronics/Fashion/etc.
    is_unknown              BOOLEAN DEFAULT FALSE
);

INSERT INTO warehouse.dim_category
    (category_key, category_name_pt, category_name_en, category_group, is_unknown)
VALUES (-1, 'desconhecido', 'unknown', 'Unknown', TRUE);

CREATE INDEX idx_dim_category_en ON warehouse.dim_category(category_name_en);

-- =============================================================================
-- DIM PRODUCT — SCD Type 2
-- Grain: One row per product version
-- =============================================================================
CREATE TABLE warehouse.dim_product (
    product_key             SERIAL PRIMARY KEY,
    product_id              VARCHAR(64) NOT NULL,   -- business key
    category_key            INTEGER REFERENCES warehouse.dim_category(category_key),
    product_name_length     INTEGER,
    product_description_length INTEGER,
    product_photos_qty      SMALLINT,
    product_weight_g        NUMERIC(10,2),
    product_length_cm       NUMERIC(8,2),
    product_height_cm       NUMERIC(8,2),
    product_width_cm        NUMERIC(8,2),
    -- Derived
    volume_cm3              NUMERIC(12,2) GENERATED ALWAYS AS
                                (product_length_cm * product_height_cm * product_width_cm) STORED,
    -- Data quality flags
    has_dimensions          BOOLEAN DEFAULT FALSE,
    has_category            BOOLEAN DEFAULT FALSE,
    -- SCD Type 2
    effective_from          DATE NOT NULL DEFAULT '2000-01-01',
    effective_to            DATE NOT NULL DEFAULT '9999-12-31',
    is_current              BOOLEAN NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ DEFAULT NOW()
);

INSERT INTO warehouse.dim_product
    (product_key, product_id, category_key)
VALUES (-1, 'UNKNOWN', -1);

CREATE INDEX idx_dim_product_id       ON warehouse.dim_product(product_id);
CREATE INDEX idx_dim_product_category ON warehouse.dim_product(category_key);

-- =============================================================================
-- FACT ORDERS — Central order-level fact
-- Grain: One row per order (not per item)
-- =============================================================================
CREATE TABLE warehouse.fact_orders (
    order_key               BIGSERIAL PRIMARY KEY,
    -- Dimension keys
    order_id                VARCHAR(64) NOT NULL,
    customer_key            INTEGER NOT NULL REFERENCES warehouse.dim_customer(customer_key),
    purchase_date_key       INTEGER NOT NULL REFERENCES warehouse.dim_date(date_key),
    approved_date_key       INTEGER REFERENCES warehouse.dim_date(date_key),
    carrier_date_key        INTEGER REFERENCES warehouse.dim_date(date_key),
    delivered_date_key      INTEGER REFERENCES warehouse.dim_date(date_key),
    estimated_date_key      INTEGER REFERENCES warehouse.dim_date(date_key),
    -- Raw timestamps (preserved for exact calculations)
    order_purchase_ts       TIMESTAMPTZ NOT NULL,
    order_approved_ts       TIMESTAMPTZ,
    order_carrier_ts        TIMESTAMPTZ,
    order_delivered_ts      TIMESTAMPTZ,
    order_estimated_ts      TIMESTAMPTZ,
    -- Status
    order_status            VARCHAR(20) NOT NULL,
    is_delivered            BOOLEAN NOT NULL DEFAULT FALSE,
    -- Delivery metrics (derived, pre-computed for performance)
    delivery_days           SMALLINT,       -- actual days from purchase to delivery
    estimated_days          SMALLINT,       -- estimated days from purchase
    delay_days              SMALLINT,       -- negative = early, positive = late
    is_late                 BOOLEAN,
    is_early                BOOLEAN,
    -- Payment aggregates (denormalised from FactPayments for BI convenience)
    total_payment_value     NUMERIC(12,2),
    installments_count      SMALLINT,
    primary_payment_type    VARCHAR(30),
    -- Item aggregates
    item_count              SMALLINT,
    distinct_product_count  SMALLINT,
    -- Data quality flags
    dq_approved_imputed     BOOLEAN DEFAULT FALSE,  -- TRUE if approved_ts was filled
    dq_delivery_date_flag   BOOLEAN DEFAULT FALSE,  -- TRUE if impossible row was patched
    -- Partition key
    purchase_year_month     CHAR(7) NOT NULL,       -- 'YYYY-MM' for partitioning
    -- Audit
    etl_run_id              INTEGER REFERENCES audit.etl_run_log(run_id),
    loaded_at               TIMESTAMPTZ DEFAULT NOW()
) PARTITION BY RANGE (purchase_year_month);

-- Monthly partitions (2016-09 to 2018-09 for Olist dataset)
CREATE TABLE warehouse.fact_orders_2016 PARTITION OF warehouse.fact_orders
    FOR VALUES FROM ('2016-01') TO ('2017-01');
CREATE TABLE warehouse.fact_orders_2017 PARTITION OF warehouse.fact_orders
    FOR VALUES FROM ('2017-01') TO ('2018-01');
CREATE TABLE warehouse.fact_orders_2018 PARTITION OF warehouse.fact_orders
    FOR VALUES FROM ('2018-01') TO ('2019-01');

CREATE INDEX idx_fo_customer_key    ON warehouse.fact_orders(customer_key);
CREATE INDEX idx_fo_purchase_date   ON warehouse.fact_orders(purchase_date_key);
CREATE INDEX idx_fo_order_status    ON warehouse.fact_orders(order_status);
CREATE INDEX idx_fo_is_late         ON warehouse.fact_orders(is_late) WHERE is_late;
CREATE INDEX idx_fo_year_month      ON warehouse.fact_orders(purchase_year_month);

-- =============================================================================
-- FACT ORDER ITEMS — Line-item level fact
-- Grain: One row per order_id + order_item_id (one line per product in order)
-- =============================================================================
CREATE TABLE warehouse.fact_order_items (
    item_key            BIGSERIAL PRIMARY KEY,
    order_id            VARCHAR(64) NOT NULL,
    order_item_id       SMALLINT NOT NULL,      -- 1,2,3… within an order
    -- Dimension keys
    order_key           BIGINT REFERENCES warehouse.fact_orders(order_key),
    product_key         INTEGER NOT NULL REFERENCES warehouse.dim_product(product_key),
    seller_key          INTEGER NOT NULL REFERENCES warehouse.dim_seller(seller_key),
    purchase_date_key   INTEGER REFERENCES warehouse.dim_date(date_key),
    -- Measures
    price               NUMERIC(12,2) NOT NULL,
    freight_value       NUMERIC(12,2) NOT NULL DEFAULT 0,
    total_item_value    NUMERIC(12,2) GENERATED ALWAYS AS (price + freight_value) STORED,
    -- Data quality
    dq_negative_price   BOOLEAN DEFAULT FALSE,
    dq_zero_price       BOOLEAN DEFAULT FALSE,
    -- Audit
    loaded_at           TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (order_id, order_item_id)
);

CREATE INDEX idx_foi_order_id     ON warehouse.fact_order_items(order_id);
CREATE INDEX idx_foi_product_key  ON warehouse.fact_order_items(product_key);
CREATE INDEX idx_foi_seller_key   ON warehouse.fact_order_items(seller_key);
CREATE INDEX idx_foi_date_key     ON warehouse.fact_order_items(purchase_date_key);

-- =============================================================================
-- FACT PAYMENTS — Payment-level fact (one order can have multiple payments)
-- Grain: One row per payment_sequential within an order
-- =============================================================================
CREATE TABLE warehouse.fact_payments (
    payment_key         BIGSERIAL PRIMARY KEY,
    order_id            VARCHAR(64) NOT NULL,
    payment_sequential  SMALLINT NOT NULL,
    -- Dimension key
    order_key           BIGINT REFERENCES warehouse.fact_orders(order_key),
    purchase_date_key   INTEGER REFERENCES warehouse.dim_date(date_key),
    -- Measures
    payment_type        VARCHAR(30) NOT NULL DEFAULT 'unknown',
    payment_installments SMALLINT DEFAULT 1,
    payment_value       NUMERIC(12,2) NOT NULL,
    -- Data quality
    dq_zero_payment     BOOLEAN DEFAULT FALSE,
    dq_voucher_flag     BOOLEAN DEFAULT FALSE,  -- voucher-only orders need attention
    -- Audit
    loaded_at           TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (order_id, payment_sequential)
);

CREATE INDEX idx_fp_order_id       ON warehouse.fact_payments(order_id);
CREATE INDEX idx_fp_payment_type   ON warehouse.fact_payments(payment_type);
CREATE INDEX idx_fp_date_key       ON warehouse.fact_payments(purchase_date_key);

-- =============================================================================
-- FACT REVIEWS — Review-level fact
-- Grain: One row per review_id (can have multiple reviews per order — deduped)
-- =============================================================================
CREATE TABLE warehouse.fact_reviews (
    review_key              BIGSERIAL PRIMARY KEY,
    review_id               VARCHAR(64) NOT NULL,
    order_id                VARCHAR(64) NOT NULL,
    -- Dimension keys
    order_key               BIGINT REFERENCES warehouse.fact_orders(order_key),
    customer_key            INTEGER REFERENCES warehouse.dim_customer(customer_key),
    review_date_key         INTEGER REFERENCES warehouse.dim_date(date_key),
    answer_date_key         INTEGER REFERENCES warehouse.dim_date(date_key),
    -- Measures
    review_score            SMALLINT NOT NULL CHECK (review_score BETWEEN 1 AND 5),
    has_comment_title       BOOLEAN DEFAULT FALSE,
    has_comment_message     BOOLEAN DEFAULT FALSE,
    -- Derived
    sentiment_band          VARCHAR(10),        -- 'Positive'(4-5),'Neutral'(3),'Negative'(1-2)
    -- Timestamps
    review_creation_ts      TIMESTAMPTZ,
    review_answer_ts        TIMESTAMPTZ,
    response_days           SMALLINT,           -- days to answer
    -- Data quality
    dq_duplicate_review     BOOLEAN DEFAULT FALSE,  -- TRUE for all but last review per order
    -- Audit
    loaded_at               TIMESTAMPTZ DEFAULT NOW()
);

-- Partial unique index: only one non-duplicate review per order
CREATE UNIQUE INDEX idx_fr_unique_active_review
    ON warehouse.fact_reviews(order_id) WHERE NOT dq_duplicate_review;
CREATE INDEX idx_fr_order_key      ON warehouse.fact_reviews(order_key);
CREATE INDEX idx_fr_customer_key   ON warehouse.fact_reviews(customer_key);
CREATE INDEX idx_fr_review_score   ON warehouse.fact_reviews(review_score);
CREATE INDEX idx_fr_sentiment      ON warehouse.fact_reviews(sentiment_band);

-- =============================================================================
-- MART LAYER — Pre-aggregated tables for Power BI performance
-- =============================================================================

-- Monthly Revenue Summary (replaces direct query on 110K-row master)
CREATE MATERIALIZED VIEW mart.monthly_revenue AS
SELECT
    dd.year_month,
    dd.year,
    dd.month_number,
    dd.month_name,
    COUNT(DISTINCT fo.order_id)             AS total_orders,
    COUNT(DISTINCT fo.customer_key)         AS unique_customers,
    SUM(fo.total_payment_value)             AS total_revenue,
    AVG(fo.total_payment_value)             AS avg_order_value,
    SUM(fo.item_count)                      AS total_items,
    SUM(fo.is_late::INT)                    AS late_orders,
    ROUND(100.0 * SUM(fo.is_late::INT) /
          NULLIF(COUNT(*),0), 2)            AS late_rate_pct,
    SUM(SUM(fo.total_payment_value)) OVER (
        ORDER BY dd.year_month ROWS UNBOUNDED PRECEDING
    )                                       AS running_revenue
FROM   warehouse.fact_orders fo
JOIN   warehouse.dim_date dd ON fo.purchase_date_key = dd.date_key
WHERE  fo.is_delivered = TRUE
GROUP  BY dd.year_month, dd.year, dd.month_number, dd.month_name
ORDER  BY dd.year_month;

CREATE UNIQUE INDEX ON mart.monthly_revenue(year_month);

-- Customer Segment Summary
CREATE MATERIALIZED VIEW mart.customer_segment_summary AS
SELECT
    dc.rfm_segment,
    COUNT(DISTINCT dc.customer_key)         AS customer_count,
    AVG(dc.recency_days)                    AS avg_recency_days,
    AVG(dc.frequency)                       AS avg_frequency,
    AVG(dc.monetary)                        AS avg_monetary,
    SUM(dc.monetary)                        AS total_monetary,
    ROUND(100.0 * COUNT(*) /
          SUM(COUNT(*)) OVER (), 2)         AS segment_pct
FROM   warehouse.dim_customer dc
WHERE  dc.is_current = TRUE
  AND  dc.customer_key <> -1
GROUP  BY dc.rfm_segment;

CREATE UNIQUE INDEX ON mart.customer_segment_summary(rfm_segment);

-- State Performance
CREATE MATERIALIZED VIEW mart.state_performance AS
SELECT
    dg.state,
    dg.region,
    COUNT(DISTINCT fo.order_id)             AS total_orders,
    COUNT(DISTINCT fo.customer_key)         AS unique_customers,
    SUM(fo.total_payment_value)             AS total_revenue,
    AVG(fo.total_payment_value)             AS avg_order_value,
    AVG(fo.delivery_days)                   AS avg_delivery_days,
    ROUND(100.0 * SUM(fo.is_late::INT) /
          NULLIF(COUNT(*),0), 2)            AS late_rate_pct
FROM   warehouse.fact_orders fo
JOIN   warehouse.dim_customer dc  ON fo.customer_key  = dc.customer_key
JOIN   warehouse.dim_geography dg ON dc.geo_key       = dg.geo_key
WHERE  fo.is_delivered = TRUE
  AND  dc.is_current   = TRUE
GROUP  BY dg.state, dg.region;

CREATE UNIQUE INDEX ON mart.state_performance(state);

-- Category Performance
CREATE MATERIALIZED VIEW mart.category_performance AS
SELECT
    dcat.category_name_en,
    dcat.category_group,
    COUNT(DISTINCT foi.order_id)            AS total_orders,
    SUM(foi.price)                          AS total_revenue,
    AVG(foi.price)                          AS avg_price,
    AVG(fr.review_score)                    AS avg_review_score,
    COUNT(DISTINCT foi.seller_key)          AS distinct_sellers
FROM   warehouse.fact_order_items foi
JOIN   warehouse.dim_product dp     ON foi.product_key = dp.product_key
JOIN   warehouse.dim_category dcat  ON dp.category_key = dcat.category_key
LEFT JOIN warehouse.fact_reviews fr ON foi.order_id    = fr.order_id
WHERE  dp.is_current   = TRUE
  AND  dcat.category_key <> -1
GROUP  BY dcat.category_name_en, dcat.category_group;

CREATE UNIQUE INDEX ON mart.category_performance(category_name_en);

-- Refresh function (call after each ETL load)
CREATE OR REPLACE FUNCTION mart.refresh_all_views()
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mart.monthly_revenue;
    REFRESH MATERIALIZED VIEW CONCURRENTLY mart.customer_segment_summary;
    REFRESH MATERIALIZED VIEW CONCURRENTLY mart.state_performance;
    REFRESH MATERIALIZED VIEW CONCURRENTLY mart.category_performance;
    RAISE NOTICE 'All mart views refreshed at %', NOW();
END;
$$;

-- =============================================================================
-- STAGING TABLES — Raw ingestion layer (no constraints, flexible types)
-- =============================================================================
CREATE TABLE staging.stg_orders (
    order_id                        TEXT,
    customer_id                     TEXT,
    order_status                    TEXT,
    order_purchase_timestamp        TEXT,
    order_approved_at               TEXT,
    order_delivered_carrier_date    TEXT,
    order_delivered_customer_date   TEXT,
    order_estimated_delivery_date   TEXT,
    _loaded_at                      TIMESTAMPTZ DEFAULT NOW(),
    _source_file                    TEXT,
    _row_hash                       TEXT
);

CREATE TABLE staging.stg_customers (
    customer_id             TEXT,
    customer_unique_id      TEXT,
    customer_zip_code_prefix TEXT,
    customer_city           TEXT,
    customer_state          TEXT,
    _loaded_at              TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_order_items (
    order_id            TEXT,
    order_item_id       TEXT,
    product_id          TEXT,
    seller_id           TEXT,
    shipping_limit_date TEXT,
    price               TEXT,
    freight_value       TEXT,
    _loaded_at          TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_payments (
    order_id                TEXT,
    payment_sequential      TEXT,
    payment_type            TEXT,
    payment_installments    TEXT,
    payment_value           TEXT,
    _loaded_at              TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_reviews (
    review_id                   TEXT,
    order_id                    TEXT,
    review_score                TEXT,
    review_comment_title        TEXT,
    review_comment_message      TEXT,
    review_creation_date        TEXT,
    review_answer_timestamp     TEXT,
    _loaded_at                  TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_products (
    product_id                      TEXT,
    product_category_name           TEXT,
    product_name_lenght             TEXT,
    product_description_lenght      TEXT,
    product_photos_qty              TEXT,
    product_weight_g                TEXT,
    product_length_cm               TEXT,
    product_height_cm               TEXT,
    product_width_cm                TEXT,
    _loaded_at                      TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_sellers (
    seller_id               TEXT,
    seller_zip_code_prefix  TEXT,
    seller_city             TEXT,
    seller_state            TEXT,
    _loaded_at              TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE staging.stg_category_translation (
    product_category_name           TEXT,
    product_category_name_english   TEXT,
    _loaded_at                      TIMESTAMPTZ DEFAULT NOW()
);

-- =============================================================================
-- ETL STORED PROCEDURES
-- =============================================================================

-- Procedure: Load DimGeography from staging
CREATE OR REPLACE PROCEDURE warehouse.load_dim_geography()
LANGUAGE plpgsql AS $$
BEGIN
    -- Upsert from customers
    INSERT INTO warehouse.dim_geography (zip_code_prefix, city, state, region)
    SELECT DISTINCT
        LEFT(customer_zip_code_prefix, 5) AS zip_code_prefix,
        INITCAP(TRIM(customer_city))       AS city,
        UPPER(TRIM(customer_state))        AS state,
        CASE UPPER(TRIM(customer_state))
            WHEN 'SP' THEN 'Sudeste' WHEN 'RJ' THEN 'Sudeste'
            WHEN 'MG' THEN 'Sudeste' WHEN 'ES' THEN 'Sudeste'
            WHEN 'RS' THEN 'Sul'     WHEN 'SC' THEN 'Sul'
            WHEN 'PR' THEN 'Sul'
            WHEN 'BA' THEN 'Nordeste' WHEN 'PE' THEN 'Nordeste'
            WHEN 'CE' THEN 'Nordeste' WHEN 'MA' THEN 'Nordeste'
            WHEN 'AM' THEN 'Norte'   WHEN 'PA' THEN 'Norte'
            WHEN 'MT' THEN 'Centro-Oeste' WHEN 'GO' THEN 'Centro-Oeste'
            WHEN 'DF' THEN 'Centro-Oeste'
            ELSE 'Other'
        END
    FROM staging.stg_customers
    WHERE customer_zip_code_prefix IS NOT NULL
    ON CONFLICT (zip_code_prefix, state) DO UPDATE
        SET city = EXCLUDED.city;

    RAISE NOTICE 'dim_geography loaded';
END;
$$;

-- Procedure: Load DimCustomer (with SCD Type 2)
CREATE OR REPLACE PROCEDURE warehouse.load_dim_customer()
LANGUAGE plpgsql AS $$
BEGIN
    -- Expire changed records (Type 2: new zip or city)
    UPDATE warehouse.dim_customer dc
    SET    effective_to = CURRENT_DATE - 1,
           is_current   = FALSE
    FROM   staging.stg_customers sc
    JOIN   warehouse.dim_geography dg
           ON LEFT(sc.customer_zip_code_prefix,5) = dg.zip_code_prefix
           AND UPPER(sc.customer_state) = dg.state
    WHERE  dc.customer_unique_id = sc.customer_unique_id
      AND  dc.is_current = TRUE
      AND  dc.geo_key IS DISTINCT FROM dg.geo_key;

    -- Insert new/changed records
    INSERT INTO warehouse.dim_customer
        (customer_unique_id, customer_id, geo_key, zip_code_prefix, city, state,
         effective_from, effective_to, is_current)
    SELECT DISTINCT ON (sc.customer_unique_id)
        sc.customer_unique_id,
        sc.customer_id,
        dg.geo_key,
        LEFT(sc.customer_zip_code_prefix,5),
        INITCAP(TRIM(sc.customer_city)),
        UPPER(TRIM(sc.customer_state)),
        CURRENT_DATE,
        '9999-12-31'::DATE,
        TRUE
    FROM staging.stg_customers sc
    LEFT JOIN warehouse.dim_geography dg
        ON LEFT(sc.customer_zip_code_prefix,5) = dg.zip_code_prefix
        AND UPPER(sc.customer_state)            = dg.state
    WHERE NOT EXISTS (
        SELECT 1 FROM warehouse.dim_customer dc2
        WHERE  dc2.customer_unique_id = sc.customer_unique_id
          AND  dc2.is_current = TRUE
    );

    RAISE NOTICE 'dim_customer loaded (SCD2)';
END;
$$;

-- =============================================================================
-- HELPER: Convert text timestamp safely (returns NULL on failure, not error)
-- =============================================================================
CREATE OR REPLACE FUNCTION warehouse.safe_ts(p_text TEXT)
RETURNS TIMESTAMPTZ LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    RETURN p_text::TIMESTAMPTZ;
EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION warehouse.safe_date_key(p_ts TIMESTAMPTZ)
RETURNS INTEGER LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN p_ts IS NOT NULL
                THEN TO_CHAR(p_ts AT TIME ZONE 'America/Sao_Paulo', 'YYYYMMDD')::INTEGER
                ELSE NULL
           END;
$$;

-- =============================================================================
-- GRANTS FOR POWER BI SERVICE ACCOUNT
-- =============================================================================
-- CREATE ROLE powerbi_readonly;
-- GRANT USAGE ON SCHEMA warehouse, mart TO powerbi_readonly;
-- GRANT SELECT ON ALL TABLES IN SCHEMA warehouse TO powerbi_readonly;
-- GRANT SELECT ON ALL TABLES IN SCHEMA mart     TO powerbi_readonly;

-- =============================================================================
-- END OF SCHEMA
-- =============================================================================
