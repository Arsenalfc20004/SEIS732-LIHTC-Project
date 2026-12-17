-- Query A: Verify the recording example. Keep all service years selected
SELECT
  display_city_label AS city,
  SUM(reported_project_records) AS project_records,
  SUM(reported_low_income_units) AS low_income_units
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`
WHERE display_city_label IN ('ROSEVILLE', 'SAINT CLOUD')
GROUP BY city
ORDER BY low_income_units DESC;

-- Query B: Verify the statewide cards with both slicers cleared.
SELECT
  MIN(service_year) AS first_service_year,
  MAX(service_year) AS last_service_year,
  SUM(reported_project_records) AS project_records,
  SUM(reported_low_income_units) AS low_income_units,
  SUM(reported_total_units) AS total_units,
  SUM(unit_eligible_records) AS unit_eligible_records,
  SUM(unit_excluded_records) AS unit_excluded_records
FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`;
