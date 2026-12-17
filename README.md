## P4 product: Minnesota LIHTC dashboard

**[[Open the Power BI dashboard](https://app.powerbi.com/groups/me/reports/0090f899-9928-48bb-ba95-0799e96957f2/ebbaa41b1d6fecd0c452?experience=power-bi)]**

I built this report for a Minnesota Housing program analyst who wants to compare reported Low-Income Housing Tax Credit (LIHTC) activity by city and year. The analyst can use it to identify cities or years worth a closer review. The **City** and **Service Year** filters narrow the three cards and charts. The bar chart ranks city labels by project records, the treemap ranks them by reported low-income units, and the area chart shows annual low-income unit totals. Service year refers to the reported year the project was placed in service.

### What the totals mean

The selected HUD release covers Minnesota service years **1987–2024**. With both filters cleared, it shows **1,143 reported project records**, **65,326 reported low-income units**, and **70,794 reported total units**. Records with a valid service year remain in the project count even if their unit values are unusable. Unit totals draw from **1,141 eligible records**; **2 records** in the statewide view are excluded from the unit sums. City names are reported labels; `SAINT PAUL` and `ST PAUL` remain separate. Reported units may include existing housing or repeated financing. The totals do not establish how many unique new homes were built, current inventory, or unmet need.

### Follow one result

With all years selected, Roseville has **10 project records and 1,224 reported low-income units**. Saint Cloud has **23 records and 957 units**. I show the two rankings separately because the number of project records and the number of units answer different questions.

The result starts in HUD's `li_units` workbook column. Raw preserves it as text in `projects.li_units`. [SQL 03](sql/03_curate.sql) parses it and checks it with the total-unit field: total units must be positive, and low-income units must be between zero and the total. Ineligible values are excluded from both unit sums. [SQL 05](sql/05_serve.sql) groups the eligible values by city and service year into `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`. Power BI sums that view's `reported_low_income_units` across the selected city and years. [SQL 09](sql/09_p4_dashboard_check.sql) reproduces the Roseville/Saint Cloud comparison and the statewide totals. [SQL 06](sql/06_serving_check.sql) checks the Serving aggregates independently from Raw.

### Source, update date, and refresh

- **Source:** [HUD LIHTC Property Database](https://www.huduser.gov/portal/datasets/lihtc/property.html), `LIHTCPUB.xlsx`, `Data` sheet. The pinned archive's acquisition date is recorded as **October 13, 2026**.
- **Data last built:** the recorded Curated build for this release was **December 2, 2026 at 11:15 UTC**. Dashboard values checked against BigQuery.
- **Refresh:** To reproduce the pinned release, follow the [build note](docs/p2-build.md), using SQL 02 → 03 → 04 → 05 → 06 in the **US** location. Then refresh the report from the Serving view (refresh loaded data in Import mode; refresh the visuals in DirectQuery). Run SQL 09 and compare the cards again. A report refresh does not advance the HUD release or the 1987–2024 scope. Verify a new source snapshot before changing the release selected in SQL 05.

### AI assistance

I used AI to help plan the chart layout and draft the comparison query. I checked the query's results in my BigQuery project against the statewide cards and Roseville's filtered values in Power BI. The SQL and build note show how the numbers were produced.
