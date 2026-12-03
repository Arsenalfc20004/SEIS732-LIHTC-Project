CREATE OR REPLACE TEMP TABLE p3_expected_groups AS
WITH parsed AS (
  SELECT
    NULLIF(UPPER(TRIM(proj_cty)), '') AS normalized_city_label,
    SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS service_year,
    SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS total_units,
    SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS low_income_units
  FROM `lucky-seis-732.HUD_LIHTC.projects`
  WHERE UPPER(TRIM(proj_st)) = 'MN'
), eligible AS (
  SELECT *, COALESCE(total_units > 0 AND low_income_units >= 0
    AND low_income_units <= total_units, FALSE) AS units_eligible
  FROM parsed
  WHERE service_year BETWEEN 1987 AND 2024
)
SELECT normalized_city_label, service_year,
  COUNT(*) AS reported_project_records,
  COUNTIF(units_eligible) AS unit_eligible_records,
  COUNTIF(NOT units_eligible) AS unit_excluded_records,
  SUM(IF(units_eligible, total_units, NULL)) AS reported_total_units,
  SUM(IF(units_eligible, low_income_units, NULL)) AS reported_low_income_units
FROM eligible GROUP BY normalized_city_label, service_year;

CREATE OR REPLACE TEMP TABLE p3_expected_totals AS
SELECT SUM(reported_project_records) AS reported_project_records,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records,
  SUM(reported_total_units) AS reported_total_units,
  SUM(reported_low_income_units) AS reported_low_income_units
FROM p3_expected_groups;

CREATE OR REPLACE TEMP TABLE p3_observed_totals AS
SELECT SUM(reported_project_records) AS reported_project_records,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records,
  SUM(reported_total_units) AS reported_total_units,
  SUM(reported_low_income_units) AS reported_low_income_units
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`;

CREATE OR REPLACE TEMP TABLE p3_check_results AS
SELECT
  'reported_project_records' AS check_name,
  CAST(e.reported_project_records AS STRING) AS expected,
  CAST(o.reported_project_records AS STRING) AS observed,
  IF(e.reported_project_records IS NOT DISTINCT FROM o.reported_project_records,
     'PASS', 'REVIEW') AS result
FROM p3_expected_totals e CROSS JOIN p3_observed_totals o
UNION ALL
SELECT 'unit_eligible_records', CAST(e.unit_eligible_records AS STRING),
  CAST(o.unit_eligible_records AS STRING),
  IF(e.unit_eligible_records IS NOT DISTINCT FROM o.unit_eligible_records,'PASS','REVIEW')
FROM p3_expected_totals e CROSS JOIN p3_observed_totals o
UNION ALL
SELECT 'unit_excluded_records', CAST(e.unit_excluded_records AS STRING),
  CAST(o.unit_excluded_records AS STRING),
  IF(e.unit_excluded_records IS NOT DISTINCT FROM o.unit_excluded_records,'PASS','REVIEW')
FROM p3_expected_totals e CROSS JOIN p3_observed_totals o
UNION ALL
SELECT 'reported_low_income_units', CAST(e.reported_low_income_units AS STRING),
  CAST(o.reported_low_income_units AS STRING),
  IF(e.reported_low_income_units IS NOT DISTINCT FROM o.reported_low_income_units,'PASS','REVIEW')
FROM p3_expected_totals e CROSS JOIN p3_observed_totals o
UNION ALL
SELECT 'reported_total_units', CAST(e.reported_total_units AS STRING),
  CAST(o.reported_total_units AS STRING),
  IF(e.reported_total_units IS NOT DISTINCT FROM o.reported_total_units,'PASS','REVIEW')
FROM p3_expected_totals e CROSS JOIN p3_observed_totals o
UNION ALL
SELECT 'city_year_group_mismatches', '0', CAST(COUNT(*) AS STRING),
  IF(COUNT(*)=0,'PASS','REVIEW')
FROM p3_expected_groups e
FULL OUTER JOIN `lucky-seis-732.HUD_LIHTC.serving_city_year_activity` o
  ON e.normalized_city_label IS NOT DISTINCT FROM o.normalized_city_label
 AND e.service_year = o.service_year
WHERE e.service_year IS NULL OR o.service_year IS NULL
   OR e.reported_project_records IS DISTINCT FROM o.reported_project_records
   OR e.unit_eligible_records IS DISTINCT FROM o.unit_eligible_records
   OR e.unit_excluded_records IS DISTINCT FROM o.unit_excluded_records
   OR e.reported_total_units IS DISTINCT FROM o.reported_total_units
   OR e.reported_low_income_units IS DISTINCT FROM o.reported_low_income_units;

SELECT check_name, expected, observed, result
FROM p3_check_results ORDER BY check_name;

