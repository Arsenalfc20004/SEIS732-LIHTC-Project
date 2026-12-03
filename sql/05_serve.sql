-- Creates/replaces only the Serving view, without changing Raw or Curated.
CREATE OR REPLACE VIEW `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`
OPTIONS(description='Reported Minnesota LIHTC activity for one pinned release, by reported city and service year; not unique new physical homes.')
AS
SELECT
  f.release_key, f.city_key, c.state_code,
  c.normalized_city_label, c.display_city_label,
  y.service_year,
  SUM(f.project_record_count) AS reported_project_records,
  COUNTIF(f.units_eligible) AS unit_eligible_records,
  COUNTIF(NOT f.units_eligible) AS unit_excluded_records,
  SUM(f.reported_total_units) AS reported_total_units,
  SUM(f.reported_low_income_units) AS reported_low_income_units
FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity` AS f
JOIN `lucky-seis-732.HUD_LIHTC.dim_city` AS c USING(city_key)
JOIN `lucky-seis-732.HUD_LIHTC.dim_service_year` AS y USING(service_year_key)
WHERE f.release_key = 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288'
  AND c.state_code = 'MN'
  AND y.service_year BETWEEN 1987 AND 2024
GROUP BY f.release_key, f.city_key, c.state_code,
  c.normalized_city_label, c.display_city_label, y.service_year;

WITH city_totals AS (
SELECT display_city_label,
  SUM(reported_project_records) AS reported_project_records,
  SUM(reported_low_income_units) AS reported_low_income_units,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`
GROUP BY display_city_label
), ranked AS (
  SELECT *,
    DENSE_RANK() OVER(ORDER BY reported_project_records DESC) AS project_record_rank,
    IF(reported_low_income_units IS NULL, NULL,
      DENSE_RANK() OVER(ORDER BY reported_low_income_units DESC)) AS low_income_unit_rank
  FROM city_totals
)
SELECT * FROM ranked
WHERE project_record_rank <= 10 OR low_income_unit_rank <= 10
ORDER BY project_record_rank, display_city_label;

