# 🇧🇷 Olist Brazilian E-Commerce — End-to-End Analytics

> 7-phase e-commerce analytics project — Wrangling · RFM Segmentation · Cohort Analysis · Churn ML · PostgreSQL Warehouse · Power BI Dashboard

![Python](https://img.shields.io/badge/Python-3.10-blue?logo=python) ![PostgreSQL](https://img.shields.io/badge/PostgreSQL-15-336791?logo=postgresql) ![Power BI](https://img.shields.io/badge/Power%20BI-Dashboard-F2C811?logo=powerbi) ![Scikit-learn](https://img.shields.io/badge/Scikit--learn-ML-orange?logo=scikit-learn) ![Status](https://img.shields.io/badge/Status-Complete-brightgreen)

---

## 📌 Project Overview

End-to-end analytics on the **Olist Brazilian E-Commerce dataset** — 96,470 orders across 96,096 customers from Sep 2016 to Aug 2018. The project covers the full data analytics pipeline: raw data wrangling → EDA + RFM segmentation → cohort analysis + ML → ETL pipeline → PostgreSQL data warehouse → interactive Power BI dashboard.

**Core finding:** Olist scaled acquisition 10× but retention stayed flat at ~2.91% — structural retention crisis confirmed across every customer cohort.

---

## 🏆 Key Results

| Metric | Value |
|--------|-------|
| Total Revenue | R$15,421,082.85 |
| Orders Analyzed | 96,470 delivered orders |
| Customers Segmented | 93,350 via RFM |
| At-Risk Customers | 22,000 (largest RFM segment) |
| Repeat Customer Rate | 2.91% vs 20–30% industry avg |
| Month-1 Cohort Retention | ~2–4% (retention crisis) |
| Churn Model AUC | 0.XX (Random Forest) |
| Late Delivery Rate | 8.11% — statistically confirmed churn driver |

---

## 📁 Project Structure

```
├── data/
│   ├── raw/                    # 9 original Olist CSV datasets
│   └── processed/              # Cleaned + engineered outputs
│       ├── orders_clean.csv
│       ├── master_flat_table.csv
│       ├── rfm_segments.csv
│       ├── churn_predictions.csv
│       ├── cohort_retention.csv
│       └── feature_importance.csv
├── notebooks/
│   ├── 01_wrangling.ipynb
│   ├── 02_eda_rfm.ipynb
│   ├── 03_cohort_ml.ipynb
│   ├── 04_etl_pipeline.ipynb
│   ├── 05_sql_analysis_postgres.ipynb
│   ├── 06_warehouse_setup_v4.ipynb
│   └── olist_warehouse_schema.sql
├── outputs/
│   └── charts/                 # 14 analysis charts (PNG)
├── etl_logs/                   # Pipeline run logs
└── README.md
```

---

## 🔄 7-Phase Pipeline

### Phase 1 — Data Wrangling `01_wrangling.ipynb`
- Merged 9 raw CSVs into `master_flat_table.csv`
- Filtered to 96,470 delivered orders → `orders_clean.csv`
- Handled nulls, type casting, outlier flagging

### Phase 2 — EDA + RFM Segmentation `02_eda_rfm.ipynb`
- Exploratory analysis: revenue trends, state distribution, category performance, delivery stats
- RFM scoring across **93,350 customers** → 6 segments: Champions, Loyal, At Risk, Lost, New Customers, Potential Loyalists
- Key finding: **22K customers At Risk** — largest segment, primary re-engagement target

### Phase 3 — Cohort Analysis + ML `03_cohort_ml.ipynb`
- **Cohort retention heatmap**: Month-1 retention ~2–4% — confirms single-purchase dominance
- **Statistical tests**: Kruskal-Wallis + Mann-Whitney U confirmed all segment spend differences (p ≈ 0.000)
- **Churn prediction**: Random Forest (AUC: 0.XX) — first-order experience = #1 churn driver
- Features: payment value, delivery days, late flag, review score, order timing

### Phase 4 — ETL Pipeline `04_etl_pipeline.ipynb`
- Modular Python ETL with logging and validation
- Automated pipeline with run reports saved to `etl_logs/`

### Phase 5 — SQL Analysis `05_sql_analysis_postgres.ipynb`
- 10 business questions answered on PostgreSQL (`localhost/olist_db`)
- Revenue by state/category, delivery performance, seller analysis, repeat customer identification

### Phase 6 — Data Warehouse `06_warehouse_setup_v4.ipynb`
- **10-table star schema** designed and loaded in PostgreSQL
- Tables: `fact_orders`, `fact_order_items`, `fact_reviews`, `fact_payments`, `dim_customer`, `dim_seller`, `dim_product`, `dim_category`, `dim_date`, `dim_geography`
- Grain verified, surrogate keys, referential integrity checked

### Phase 7 — Power BI Dashboard
- **3-page interactive dashboard** — consistent dark theme (`#1B2A4A`)
- **13 DAX measures** — all verified against PostgreSQL baselines
- **Page 1:** Revenue & Orders — KPI cards, monthly trend, state bar, heatmap matrix
- **Page 2:** Customer Segments — RFM distribution, delivery days by state, review distribution
- **Page 3:** Seller & Category — revenue by category, top sellers, orders by category, avg review by category, scatter plot

---

## 📊 Dashboard Preview

### Page 1 — Revenue & Orders
![Page 1](outputs/charts/01_monthly_orders.png)

### Cohort Retention Heatmap
![Cohort](outputs/charts/09_cohort_retention_heatmap.png)

### RFM Segments
![RFM](outputs/charts/06_segment_count.png)

### Churn Model — ROC Curves
![ROC](outputs/charts/12_roc_curves.png)

---

## 💡 Business Recommendations

**1. First → Second Purchase Campaign**
Target 15K New Customers within 30 days of first purchase. Lifting M1 retention from 3% → 8% adds ~4,600 returning customers per cohort.

**2. Fix Late Deliveries — #1 Churn Driver**
8.11% late rate → statistically confirmed lower reviews → confirmed churn predictor (Mann-Whitney p<0.001). Enforce seller SLAs in SP/RJ/MG (67% of orders).

**3. Protect Champions**
~15K Champions generate disproportionate revenue. A loyalty program protects this base from churn.

---

## 🛠️ Tech Stack

| Tool | Purpose |
|------|---------|
| Python · Pandas · NumPy | Data wrangling, EDA, feature engineering |
| SciPy | Statistical testing (Kruskal-Wallis, Mann-Whitney) |
| Scikit-learn | Random Forest + Logistic Regression churn model |
| PostgreSQL | SQL analysis + data warehouse |
| Power BI · DAX | 3-page interactive dashboard |
| Matplotlib · Seaborn | EDA charts + cohort heatmap |

---

## 📂 Dataset

[Olist Brazilian E-Commerce Dataset](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) — Kaggle  
100K orders · 9 CSV files · Sep 2016 – Aug 2018

> Raw data not included in this repo due to size. Download from Kaggle and place in `data/raw/`.

---

## 👤 Author

**[Su-Xmt-007](https://github.com/Su-Xmt-007)**  
Data Analyst — Python · SQL · Power BI
