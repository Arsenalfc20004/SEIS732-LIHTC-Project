-- A. Statewide product measures and observed reporting coverage.
-- Query time is when this result was prepared; it is not HUD's publication date.
SELECT
  'P4_STATEWIDE_SUMMARY' AS result_set,
  CURRENT_TIMESTAMP() AS report_query_at_utc,
  COUNT(DISTINCT release_key) AS selected_release_count,
  MIN(service_year) AS earliest_reported_service_year,
  MAX(service_year) AS latest_reported_service_year,
  COUNT(DISTINCT city_key) AS reported_city_labels,
  SUM(reported_project_records) AS reported_project_records,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records,
  SUM(reported_total_units) AS reported_total_units,
  SUM(reported_low_income_units) AS reported_low_income_units,
  ROUND(100 * SAFE_DIVIDE(
    SUM(unit_eligible_records), SUM(reported_project_records)), 2)
    AS project_records_with_eligible_unit_values_pct
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`;

-- B. Cities in the ten highest ranks for either project records or low-income units.
-- Include ties. The two rankings answer different questions; retain both.
-- These are city totals across 1987-2024, not individual city/year rows.
WITH city_totals AS (
  SELECT
    release_key,
    city_key,
    display_city_label AS city,
    SUM(reported_project_records) AS reported_project_records,
    SUM(unit_eligible_records) AS unit_eligible_records,
    SUM(unit_excluded_records) AS unit_excluded_records,
    SUM(reported_total_units) AS reported_total_units,
    SUM(reported_low_income_units) AS reported_low_income_units
  FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`
  GROUP BY release_key, city_key, city
), ranked AS (
  SELECT *,
    DENSE_RANK() OVER (
      PARTITION BY release_key ORDER BY reported_project_records DESC
    ) AS project_record_rank,
    IF(reported_low_income_units IS NULL, NULL,
      DENSE_RANK() OVER (
        PARTITION BY release_key
        ORDER BY reported_low_income_units DESC NULLS LAST
      )) AS low_income_unit_rank
  FROM city_totals
)
SELECT
  'P4_CITY_COMPARISON' AS result_set,
  city,
  reported_project_records,
  reported_low_income_units,
  reported_total_units,
  unit_eligible_records,
  unit_excluded_records,
  project_record_rank,
  low_income_unit_rank
FROM ranked
WHERE project_record_rank <= 10 OR low_income_unit_rank <= 10
ORDER BY project_record_rank, city;

-- C. Statewide annual activity for a trend chart or supporting question.
-- Missing years have no returned row; unit sums remain NULL if unavailable.
SELECT
  'P4_YEARLY_ACTIVITY' AS result_set,
  service_year,
  SUM(reported_project_records) AS reported_project_records,
  SUM(reported_low_income_units) AS reported_low_income_units,
  SUM(reported_total_units) AS reported_total_units,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`
GROUP BY service_year
ORDER BY service_year;

-- D. Recorded provenance and freshness for the selected source release.
-- last_built_at is a warehouse rebuild time, not HUD's update/publication date.
-- A NULL acquisition_date means that exact acquisition date was not recorded.
SELECT
  'P4_RELEASE_DETAILS' AS result_set,
  release_key,
  archive_sha256,
  source_csv_uri,
  source_archive_url,
  source_member,
  source_sheet,
  acquisition_date,
  coverage_label,
  curation_rule_version,
  first_registered_at,
  last_built_at AS last_curated_build_at_utc
FROM `lucky-seis-732.HUD_LIHTC.dim_release`
WHERE release_key = 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
