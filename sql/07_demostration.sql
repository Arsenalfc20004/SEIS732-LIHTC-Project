-- Reruns the saved P2 path twice on production, then tests a separate Raw copy.
-- The procedures below reuse P2 SQL 02-04 and P3 SQL 05-06.
-- rollback/rethrow around P2's transaction, and labelled test provenance.
-- Working snapshots are replaced on a later run; compact audit rows are appended.
CREATE SCHEMA IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST` OPTIONS(location='US');
CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_runs` (
  run_id STRING, started_at TIMESTAMP, finished_at TIMESTAMP,
  state STRING, release_key STRING, error_message STRING
);
CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` (
  run_id STRING, hud_id STRING, original_li_units_text STRING,
  original_low_income_units NUMERIC, changed_low_income_units NUMERIC,
  normalized_city_label STRING, service_year INT64
);
CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks` (
  run_id STRING, stage STRING, checked_at TIMESTAMP,
  check_name STRING, expected STRING, observed STRING, result STRING
);
CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` (
  run_id STRING, stage STRING, recorded_at TIMESTAMP,
  normalized_city_label STRING, service_year INT64,
  raw_li_units_text STRING, curated_low_income_units NUMERIC,
  city_year_low_income_units NUMERIC,
  statewide_project_records INT64, statewide_low_income_units NUMERIC,
  statewide_unit_eligible_records INT64, statewide_unit_excluded_records INT64
);

CREATE OR REPLACE PROCEDURE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_production`(p_run_id STRING,p_stage STRING)
OPTIONS(strict_mode=FALSE)
BEGIN
  BEGIN
    -- P2 / 02: verify and reuse the existing Raw table.
    DECLARE v_verified_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    DECLARE v_expected_columns ARRAY<STRING> DEFAULT [
      'hud_id', 'project', 'proj_add', 'proj_cty', 'proj_st', 'proj_zip',
      'state_id', 'latitude', 'longitude', 'place1990', 'place2000', 'place2010',
      'place2020', 'fips1990', 'fips2000', 'fips2010', 'fips2020', 'st2020',
      'cnty2020', 'trct2020', 'scattered_site_cd', 'resyndication_cd', 'allocamt', 'n_units',
      'li_units', 'n_0br', 'n_1br', 'n_2br', 'n_3br', 'n_4br',
      'aff_period', 'aff_yrs', 'inc_ceil', 'low_ceil', 'ceilunit', 'yr_pis',
      'yr_alloc', 'non_prof', 'basis', 'bond', 'mff_ra', 'fmha_514',
      'fmha_515', 'fmha_538', 'home', 'home_amt', 'tcap', 'tcap_amt',
      'cdbg', 'cdbg_amt', 'htf', 'htf_amt', 'fha', 'hopevi',
      'hpvi_amt', 'tcep', 'tcep_amt', 'rad', 'qozf', 'qozf_amt',
      'rentassist', 'trgt_pop', 'trgt_fam', 'trgt_eld', 'trgt_dis', 'trgt_hml',
      'trgt_oth', 'trgt_spc', 'type', 'credit', 'n_unitsr', 'li_unitr',
      'metro', 'dda', 'qct', 'nonprog', 'nlm_reason', 'nlm_spc',
      'datanote', 'record_stat'
    ];

    -- Match every field name, position, and type against the declared CSV schema.
    CREATE OR REPLACE TEMP TABLE raw_schema_issues AS
    WITH expected AS (
      SELECT name AS expected_name, offset_index + 1 AS ordinal_position
      FROM UNNEST(v_expected_columns) AS name WITH OFFSET AS offset_index
    ), actual AS (
      SELECT column_name, ordinal_position, data_type
      FROM `lucky-seis-732.HUD_LIHTC.INFORMATION_SCHEMA.COLUMNS`
      WHERE table_name = 'projects'
    )
    SELECT e.expected_name, a.column_name, a.data_type
    FROM expected AS e
    FULL OUTER JOIN actual AS a USING (ordinal_position)
    WHERE e.expected_name IS DISTINCT FROM a.column_name
       OR a.data_type IS DISTINCT FROM 'STRING';

    ASSERT (SELECT COUNT(*) FROM raw_schema_issues) = 0
      AS 'Raw schema differs: inspect raw_schema_issues before curating.';

    -- Save this aggregate result as the current P2 input verification.
    SELECT
      'P2_RAW_VERIFICATION' AS result_set,
      v_verified_at AS verified_at_utc,
      'gs://lihtc-hud-data-seis732/projects.csv' AS source_csv,
      'lucky-seis-732.HUD_LIHTC.projects' AS raw_table,
      COUNT(*) AS nationwide_raw_rows,
      COUNTIF(UPPER(TRIM(proj_st)) = 'MN') AS minnesota_raw_rows,
      COUNTIF(UPPER(TRIM(proj_st)) = 'MN'
              AND NULLIF(TRIM(hud_id), '') IS NULL) AS mn_missing_ids,
      COUNT(DISTINCT IF(UPPER(TRIM(proj_st)) = 'MN',
                         NULLIF(TRIM(hud_id), ''), NULL)) AS mn_distinct_ids,
      ARRAY_LENGTH(v_expected_columns) AS declared_columns,
      (SELECT COUNT(*) FROM raw_schema_issues) AS schema_issues
    FROM `lucky-seis-732.HUD_LIHTC.projects`;
  END;
  BEGIN
    
    -- Confirm the exact release/workbook/sheet and address any P1 feedback marked.
    DECLARE v_archive_sha256 STRING DEFAULT 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
    DECLARE v_source_confirmed BOOL DEFAULT TRUE; -- declaration used for this recorded P2 input
    DECLARE v_acquisition_date DATE DEFAULT NULL; -- enter actual date if known
    DECLARE v_run_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    DECLARE v_release_key STRING DEFAULT LOWER(TRIM(v_archive_sha256));
    DECLARE v_rule_version STRING DEFAULT 'p2_v1';

    ASSERT v_source_confirmed
      AS 'Confirm the source release, LIHTCPUB.xlsx/Data, and P1 conditions first.';
    ASSERT REGEXP_CONTAINS(v_release_key, r'^[0-9a-f]{64}$')
      AS 'Enter the actual 64-character archive SHA-256; do not use a placeholder.';
    ASSERT (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC.projects`) = 55345
      AS 'Nationwide Raw count differs from the P0/P1 input. Investigate first.';

    -- Temporary parsing stage. Raw is left intact. No arbitrary deduplication.
    -- BEGIN_STAGE_QUERY
    CREATE OR REPLACE TEMP TABLE staged_mn AS
    WITH parsed AS (
      SELECT
        NULLIF(TRIM(hud_id), '') AS hud_id,
        'MN' AS state_code,
        NULLIF(UPPER(TRIM(proj_cty)), '') AS normalized_city_label,
        SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS parsed_service_year,
        SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS parsed_total_units,
        SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS parsed_low_income_units,
        NULLIF(TRIM(resyndication_cd), '') AS resyndication_cd
      FROM `lucky-seis-732.HUD_LIHTC.projects`
      WHERE UPPER(TRIM(proj_st)) = 'MN'
    ), classified AS (
      SELECT *,
        CASE
          WHEN parsed_service_year BETWEEN 1987 AND 2024 THEN 'valid_1987_2024'
          WHEN parsed_service_year = 9999 THEN 'unknown_9999'
          WHEN parsed_service_year = 8888 THEN 'unknown_8888'
          WHEN parsed_service_year IS NULL THEN 'missing_or_invalid'
          ELSE 'outside_1987_2024'
        END AS service_year_status,
        CASE
          WHEN parsed_total_units IS NULL THEN 'missing_or_invalid_total_units'
          WHEN parsed_low_income_units IS NULL THEN 'missing_or_invalid_low_income_units'
          WHEN parsed_total_units <= 0 THEN 'nonpositive_total_units'
          WHEN parsed_low_income_units < 0 THEN 'negative_low_income_units'
          WHEN parsed_low_income_units > parsed_total_units THEN 'low_income_exceeds_total'
          ELSE 'eligible'
        END AS unit_status
      FROM parsed
    )
    SELECT
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        v_release_key AS release_key, hud_id AS hud_id)))) AS activity_key,
      v_release_key AS release_key,
      hud_id,
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        state_code AS state_code,
        normalized_city_label AS normalized_city_label)))) AS city_key,
      IF(service_year_status = 'valid_1987_2024',
         parsed_service_year, 0) AS service_year_key,
      1 AS project_record_count,
      service_year_status,
      unit_status,
      unit_status = 'eligible' AS units_eligible,
      IF(unit_status = 'eligible', parsed_total_units, NULL) AS reported_total_units,
      IF(unit_status = 'eligible', parsed_low_income_units, NULL) AS reported_low_income_units,
      resyndication_cd,
      state_code,
      normalized_city_label
    FROM classified;
    -- END_STAGE_QUERY

    ASSERT (SELECT COUNT(*) FROM staged_mn) = 1144
      AS 'Minnesota subset differs from the P0/P1 input. Investigate first.';
    ASSERT (SELECT COUNTIF(hud_id IS NULL) FROM staged_mn) = 0
      AS 'A Minnesota project ID is missing. Do not silently discard it.';
    ASSERT (SELECT COUNT(*) FROM (
      SELECT release_key, hud_id FROM staged_mn
      GROUP BY release_key, hud_id HAVING COUNT(*) > 1
    )) = 0 AS 'Repeated Minnesota project IDs violate the proposed fact grain.';

    -- Create absent objects, preserving any earlier releases already built.
    -- Permanent DDL occurs before the transaction.
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC.dim_release` (
      release_key STRING,
      archive_sha256 STRING,
      source_csv_uri STRING,
      source_archive_url STRING,
      source_member STRING,
      source_sheet STRING,
      acquisition_date DATE,
      coverage_label STRING,
      curation_rule_version STRING,
      nationwide_raw_rows INT64,
      minnesota_raw_rows INT64,
      first_registered_at TIMESTAMP,
      last_built_at TIMESTAMP
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC.dim_city` (
      city_key STRING, state_code STRING, normalized_city_label STRING,
      display_city_label STRING, is_unknown BOOL
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC.dim_service_year` (
      service_year_key INT64, service_year INT64, decade INT64, is_unknown BOOL
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC.fact_project_activity` (
      activity_key STRING, release_key STRING, hud_id STRING,
      city_key STRING, service_year_key INT64, project_record_count INT64,
      service_year_status STRING, unit_status STRING, units_eligible BOOL,
      reported_total_units NUMERIC, reported_low_income_units NUMERIC,
      resyndication_cd STRING
    );

 
    ASSERT NOT EXISTS (
      SELECT 1 FROM `lucky-seis-732.HUD_LIHTC.dim_release`
      WHERE release_key = v_release_key
        AND curation_rule_version IS DISTINCT FROM v_rule_version
    ) AS 'This release already uses another rule version. Review before rebuilding.';

    CREATE OR REPLACE TEMP TABLE staged_cities AS
    SELECT DISTINCT city_key, state_code, normalized_city_label,
      COALESCE(normalized_city_label, '[Unknown city]') AS display_city_label,
      normalized_city_label IS NULL AS is_unknown
    FROM staged_mn
    UNION DISTINCT
    SELECT
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        'MN' AS state_code, CAST(NULL AS STRING) AS normalized_city_label)))),
      'MN', CAST(NULL AS STRING), '[Unknown city]', TRUE;

    CREATE OR REPLACE TEMP TABLE staged_years AS
    SELECT service_year AS service_year_key, service_year,
      DIV(service_year, 10) * 10 AS decade, FALSE AS is_unknown
    FROM UNNEST(GENERATE_ARRAY(1987, 2024)) AS service_year
    UNION ALL
    SELECT 0, CAST(NULL AS INT64), CAST(NULL AS INT64), TRUE;

    -- INSERT/DELETE/MERGE are committed together.
    BEGIN TRANSACTION;

    MERGE `lucky-seis-732.HUD_LIHTC.dim_release` AS t
    USING (SELECT v_release_key AS release_key) AS s
    ON t.release_key = s.release_key
    WHEN MATCHED THEN UPDATE SET last_built_at = v_run_at
    WHEN NOT MATCHED THEN INSERT (
      release_key, archive_sha256, source_csv_uri, source_archive_url,
      source_member, source_sheet, acquisition_date, coverage_label,
      curation_rule_version, nationwide_raw_rows, minnesota_raw_rows,
      first_registered_at, last_built_at
    ) VALUES (
      v_release_key, v_release_key,
      'gs://lihtc-hud-data-seis732/projects.csv',
      'https://www.huduser.gov/lihtc/lihtcpub.zip',
      'LIHTCPUB.xlsx', 'Data', v_acquisition_date, 'Service years 1987-2024',
      v_rule_version, 55345, 1144, v_run_at, v_run_at
    );

    MERGE `lucky-seis-732.HUD_LIHTC.dim_city` AS t
    USING staged_cities AS s ON t.city_key = s.city_key
    WHEN NOT MATCHED THEN INSERT (
      city_key, state_code, normalized_city_label, display_city_label, is_unknown
    ) VALUES (
      s.city_key, s.state_code, s.normalized_city_label,
      s.display_city_label, s.is_unknown
    );

    MERGE `lucky-seis-732.HUD_LIHTC.dim_service_year` AS t
    USING staged_years AS s ON t.service_year_key = s.service_year_key
    WHEN NOT MATCHED THEN INSERT (
      service_year_key, service_year, decade, is_unknown
    ) VALUES (s.service_year_key, s.service_year, s.decade, s.is_unknown);

    DELETE FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity`
    WHERE release_key = v_release_key;

    INSERT INTO `lucky-seis-732.HUD_LIHTC.fact_project_activity` (
      activity_key, release_key, hud_id, city_key, service_year_key,
      project_record_count, service_year_status, unit_status, units_eligible,
      reported_total_units, reported_low_income_units, resyndication_cd
    )
    SELECT activity_key, release_key, hud_id, city_key, service_year_key,
      project_record_count, service_year_status, unit_status, units_eligible,
      reported_total_units, reported_low_income_units, resyndication_cd
    FROM staged_mn;

    COMMIT TRANSACTION;
    EXCEPTION WHEN ERROR THEN
      ROLLBACK TRANSACTION;
      RAISE;
    END;

    -- Save 
    SELECT
      'P2_CURATED_BUILD' AS result_set,
      v_run_at AS build_started_at_utc,
      v_release_key AS release_key,
      COUNT(*) AS curated_project_records,
      COUNT(DISTINCT hud_id) AS distinct_hud_ids,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024) AS valid_year_records,
      COUNTIF(service_year_key = 0) AS unknown_or_outside_year_records,
      COUNTIF(units_eligible) AS unit_eligible_records_all_years,
      COUNTIF(NOT units_eligible) AS unit_excluded_records_all_years,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024 AND units_eligible)
        AS unit_eligible_records_valid_years,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024 AND NOT units_eligible)
        AS unit_excluded_records_valid_years
    FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity`
    WHERE release_key = v_release_key;
  END;
  BEGIN
    -- P2 / 04: inspect the implemented Raw -> Curated path.
    DECLARE v_release_key STRING DEFAULT 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
    DECLARE v_checked_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    ASSERT v_release_key IS NOT NULL
      AS 'Select exactly one registered release; set its explicit release key.';

    CREATE OR REPLACE TEMP TABLE checked_fact AS
    SELECT * FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity`
    WHERE release_key = v_release_key;

    -- CHECK 1: keys and the actual joins, not just the Raw identifier profile.
    CREATE OR REPLACE TEMP TABLE joined_fact AS
    SELECT f.*, c.state_code, c.normalized_city_label,
      y.service_year, r.archive_sha256
    FROM checked_fact AS f
    JOIN `lucky-seis-732.HUD_LIHTC.dim_city` AS c USING (city_key)
    JOIN `lucky-seis-732.HUD_LIHTC.dim_service_year` AS y USING (service_year_key)
    JOIN `lucky-seis-732.HUD_LIHTC.dim_release` AS r USING (release_key);

    CREATE OR REPLACE TEMP TABLE grain_metrics AS
    SELECT
      (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC.projects`
       WHERE UPPER(TRIM(proj_st)) = 'MN') AS raw_mn_records,
      (SELECT COUNT(*) FROM checked_fact) AS curated_records,
      (SELECT COUNT(*) FROM joined_fact) AS records_after_dimension_joins,
      (SELECT COALESCE(SUM(project_record_count), 0) FROM joined_fact)
        AS project_count_after_dimension_joins,
      (SELECT COUNTIF(NULLIF(TRIM(hud_id), '') IS NULL
                      OR activity_key IS NULL OR release_key IS NULL)
       FROM checked_fact) AS missing_fact_keys,
      (SELECT COUNT(*) FROM (
        SELECT release_key, hud_id FROM checked_fact
        GROUP BY release_key, hud_id HAVING COUNT(*) > 1
      )) AS repeated_business_key_groups,
      (SELECT COUNT(*) FROM (
        SELECT activity_key FROM checked_fact
        GROUP BY activity_key HAVING COUNT(*) > 1
      )) AS repeated_activity_key_groups,
      (SELECT COUNT(*) FROM (
        SELECT release_key, hud_id FROM joined_fact
        GROUP BY release_key, hud_id HAVING COUNT(*) > 1
      )) AS repeated_groups_after_joins,
      (SELECT COUNT(*) FROM (
        SELECT city_key FROM `lucky-seis-732.HUD_LIHTC.dim_city`
        GROUP BY city_key HAVING COUNT(*) > 1
      )) AS repeated_city_keys,
      (SELECT COUNT(*) FROM (
        SELECT service_year_key FROM `lucky-seis-732.HUD_LIHTC.dim_service_year`
        GROUP BY service_year_key HAVING COUNT(*) > 1
      )) AS repeated_year_keys,
      (SELECT COUNT(*) FROM (
        SELECT release_key FROM `lucky-seis-732.HUD_LIHTC.dim_release`
        GROUP BY release_key HAVING COUNT(*) > 1
      )) AS repeated_release_keys,
      (SELECT COUNT(*) FROM checked_fact AS f
       LEFT JOIN `lucky-seis-732.HUD_LIHTC.dim_city` AS c USING (city_key)
       LEFT JOIN `lucky-seis-732.HUD_LIHTC.dim_service_year` AS y USING (service_year_key)
       LEFT JOIN `lucky-seis-732.HUD_LIHTC.dim_release` AS r USING (release_key)
       WHERE c.city_key IS NULL OR y.service_year_key IS NULL
          OR r.release_key IS NULL) AS unmatched_relationship_rows,
      (SELECT COUNTIF(project_record_count IS DISTINCT FROM 1)
       FROM checked_fact) AS project_count_rule_errors;

    -- CHECK 2: recompute eligibility directly from Raw, without using Curated flags.
    CREATE OR REPLACE TEMP TABLE expected_from_raw AS
    WITH parsed AS (
      SELECT
        NULLIF(TRIM(hud_id), '') AS hud_id,
        NULLIF(UPPER(TRIM(proj_cty)), '') AS expected_city,
        SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS service_year,
        SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS total_units,
        SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS low_income_units
      FROM `lucky-seis-732.HUD_LIHTC.projects`
      WHERE UPPER(TRIM(proj_st)) = 'MN'
    )
    SELECT *,
      COALESCE(service_year BETWEEN 1987 AND 2024, FALSE) AS valid_year,
      COALESCE(total_units > 0 AND low_income_units >= 0
               AND low_income_units <= total_units, FALSE) AS expected_units_eligible
    FROM parsed;

    CREATE OR REPLACE TEMP TABLE field_comparisons AS
    SELECT
      COUNTIF(e.hud_id IS NULL OR f.hud_id IS NULL) AS missing_or_unexpected_ids,
      COUNTIF(f.units_eligible IS DISTINCT FROM e.expected_units_eligible)
        AS eligibility_flag_errors,
      COUNTIF(f.reported_total_units IS DISTINCT FROM
                IF(e.expected_units_eligible, e.total_units, NULL)
           OR f.reported_low_income_units IS DISTINCT FROM
                IF(e.expected_units_eligible, e.low_income_units, NULL))
        AS unit_measure_errors,
      COUNTIF(f.service_year_key IS DISTINCT FROM IF(e.valid_year, e.service_year, 0))
        AS service_year_mapping_errors
    FROM expected_from_raw AS e
    FULL OUTER JOIN checked_fact AS f USING (hud_id);

    CREATE OR REPLACE TEMP TABLE audience_raw AS
    SELECT
      COUNT(*) AS valid_year_records,
      COUNTIF(expected_units_eligible) AS unit_eligible_records,
      COUNTIF(NOT expected_units_eligible) AS unit_excluded_records,
      SUM(IF(expected_units_eligible, total_units, NULL)) AS total_units,
      SUM(IF(expected_units_eligible, low_income_units, NULL)) AS low_income_units
    FROM expected_from_raw WHERE valid_year;

    CREATE OR REPLACE TEMP TABLE audience_curated AS
    SELECT
      COUNT(*) AS valid_year_records,
      COUNTIF(units_eligible) AS unit_eligible_records,
      COUNTIF(NOT units_eligible) AS unit_excluded_records,
      SUM(reported_total_units) AS total_units,
      SUM(reported_low_income_units) AS low_income_units
    FROM joined_fact
    WHERE state_code = 'MN' AND service_year BETWEEN 1987 AND 2024;

    CREATE OR REPLACE TEMP TABLE meaning_metrics AS
    SELECT x.*,
      (SELECT COUNT(*) FROM expected_from_raw AS e
       JOIN joined_fact AS j USING (hud_id)
       WHERE j.state_code IS DISTINCT FROM 'MN'
          OR j.normalized_city_label IS DISTINCT FROM e.expected_city)
        AS city_mapping_errors,
      (SELECT COUNTIF(NOT units_eligible
                      AND (reported_total_units IS NOT NULL
                           OR reported_low_income_units IS NOT NULL))
       FROM checked_fact) AS ineligible_records_with_unit_measures,
      r.valid_year_records AS raw_valid_year_records,
      c.valid_year_records AS curated_valid_year_records,
      r.unit_eligible_records AS raw_unit_eligible_records,
      c.unit_eligible_records AS curated_unit_eligible_records,
      r.unit_excluded_records AS raw_unit_excluded_records,
      c.unit_excluded_records AS curated_unit_excluded_records,
      r.total_units AS raw_eligible_total_units,
      c.total_units AS curated_eligible_total_units,
      r.low_income_units AS raw_eligible_low_income_units,
      c.low_income_units AS curated_eligible_low_income_units
    FROM field_comparisons AS x
    CROSS JOIN audience_raw AS r CROSS JOIN audience_curated AS c;

    -- Keep both acceptance checks together in the final result grid.
    CREATE OR REPLACE TEMP TABLE acceptance_results AS
    SELECT
      v_checked_at AS checked_at_utc,
      '1. Curated grain and relationships' AS acceptance_check,
      'MN Raw = Curated = joined project count; zero key or relationship violations'
        AS expected,
      TO_JSON_STRING(g) AS observed_metrics,
      IF(raw_mn_records = curated_records
         AND curated_records = records_after_dimension_joins
         AND curated_records = project_count_after_dimension_joins
         AND curated_records > 0
         AND missing_fact_keys = 0 AND repeated_business_key_groups = 0
         AND repeated_activity_key_groups = 0 AND repeated_groups_after_joins = 0
         AND repeated_city_keys = 0 AND repeated_year_keys = 0
         AND repeated_release_keys = 0 AND unmatched_relationship_rows = 0
         AND project_count_rule_errors = 0,
         'PASS', 'REVIEW') AS result
    FROM grain_metrics AS g
    UNION ALL
    SELECT
      v_checked_at,
      '2. Year scope and eligible unit meaning',
      'Zero field-rule errors; Raw and Curated counts and unit sums reconcile',
      TO_JSON_STRING(m),
      IF(missing_or_unexpected_ids = 0 AND eligibility_flag_errors = 0
         AND unit_measure_errors = 0 AND service_year_mapping_errors = 0
         AND city_mapping_errors = 0 AND ineligible_records_with_unit_measures = 0
         AND raw_valid_year_records = curated_valid_year_records
         AND raw_unit_eligible_records = curated_unit_eligible_records
         AND raw_unit_excluded_records = curated_unit_excluded_records
         AND raw_eligible_total_units IS NOT DISTINCT FROM curated_eligible_total_units
         AND raw_eligible_low_income_units IS NOT DISTINCT FROM curated_eligible_low_income_units,
         'PASS', 'REVIEW')
    FROM meaning_metrics AS m
    ORDER BY acceptance_check;

    -- FINAL RESULT: two acceptance rows plus the same compact field-trace JSON.
    SELECT a.*,
      TO_JSON_STRING(STRUCT(
      v_release_key AS release_key,
      (SELECT COUNT(*) FROM checked_fact) AS curated_project_records,
      r.valid_year_records AS raw_valid_year_records,
      c.valid_year_records AS curated_valid_year_records,
      r.unit_eligible_records AS raw_unit_eligible_records_valid_years,
      c.unit_eligible_records AS curated_unit_eligible_records_valid_years,
      r.unit_excluded_records AS raw_unit_excluded_records_valid_years,
      c.unit_excluded_records AS curated_unit_excluded_records_valid_years,
      r.low_income_units AS independently_calculated_reported_low_income_units,
      c.low_income_units AS curated_reported_low_income_units,
      r.total_units AS independently_calculated_reported_total_units,
      c.total_units AS curated_reported_total_units
      )) AS field_trace
    FROM acceptance_results AS a
    CROSS JOIN audience_raw AS r CROSS JOIN audience_curated AS c
    ORDER BY acceptance_check;
  END;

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
  BEGIN
    -- P3 Part 2. Independent Raw -> Serving reconciliation. 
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
  END;

  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  SELECT p_run_id, p_stage, CURRENT_TIMESTAMP(),
         CONCAT('P2: ',acceptance_check), expected, observed_metrics, result
  FROM acceptance_results;
  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  SELECT p_run_id, p_stage, CURRENT_TIMESTAMP(),
         check_name, expected, observed, result
  FROM p3_check_results;
  ASSERT NOT EXISTS (
    SELECT 1 FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
    WHERE run_id=p_run_id AND stage=p_stage AND result!='PASS'
  ) AS 'An upstream or Serving check needs REVIEW; saved metrics identify it.';
END;

CREATE OR REPLACE PROCEDURE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_test`(p_run_id STRING,p_stage STRING)
OPTIONS(strict_mode=FALSE)
BEGIN
  BEGIN
    -- P2 / 02: verify and reuse the existing Raw table. 
    DECLARE v_verified_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    DECLARE v_expected_columns ARRAY<STRING> DEFAULT [
      'hud_id', 'project', 'proj_add', 'proj_cty', 'proj_st', 'proj_zip',
      'state_id', 'latitude', 'longitude', 'place1990', 'place2000', 'place2010',
      'place2020', 'fips1990', 'fips2000', 'fips2010', 'fips2020', 'st2020',
      'cnty2020', 'trct2020', 'scattered_site_cd', 'resyndication_cd', 'allocamt', 'n_units',
      'li_units', 'n_0br', 'n_1br', 'n_2br', 'n_3br', 'n_4br',
      'aff_period', 'aff_yrs', 'inc_ceil', 'low_ceil', 'ceilunit', 'yr_pis',
      'yr_alloc', 'non_prof', 'basis', 'bond', 'mff_ra', 'fmha_514',
      'fmha_515', 'fmha_538', 'home', 'home_amt', 'tcap', 'tcap_amt',
      'cdbg', 'cdbg_amt', 'htf', 'htf_amt', 'fha', 'hopevi',
      'hpvi_amt', 'tcep', 'tcep_amt', 'rad', 'qozf', 'qozf_amt',
      'rentassist', 'trgt_pop', 'trgt_fam', 'trgt_eld', 'trgt_dis', 'trgt_hml',
      'trgt_oth', 'trgt_spc', 'type', 'credit', 'n_unitsr', 'li_unitr',
      'metro', 'dda', 'qct', 'nonprog', 'nlm_reason', 'nlm_spc',
      'datanote', 'record_stat'
    ];

    -- Match every field name, position, and type against the declared CSV schema.
    CREATE OR REPLACE TEMP TABLE raw_schema_issues AS
    WITH expected AS (
      SELECT name AS expected_name, offset_index + 1 AS ordinal_position
      FROM UNNEST(v_expected_columns) AS name WITH OFFSET AS offset_index
    ), actual AS (
      SELECT column_name, ordinal_position, data_type
      FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.INFORMATION_SCHEMA.COLUMNS`
      WHERE table_name = 'projects'
    )
    SELECT e.expected_name, a.column_name, a.data_type
    FROM expected AS e
    FULL OUTER JOIN actual AS a USING (ordinal_position)
    WHERE e.expected_name IS DISTINCT FROM a.column_name
       OR a.data_type IS DISTINCT FROM 'STRING';

    ASSERT (SELECT COUNT(*) FROM raw_schema_issues) = 0
      AS 'Raw schema differs: inspect raw_schema_issues before curating.';

    -- Save
    SELECT
      'P2_RAW_VERIFICATION' AS result_set,
      v_verified_at AS verified_at_utc,
      'bq-test-copy://lucky-seis-732.HUD_LIHTC_P3_TEST.projects' AS source_csv,
      'lucky-seis-732.HUD_LIHTC_P3_TEST.projects' AS raw_table,
      COUNT(*) AS nationwide_raw_rows,
      COUNTIF(UPPER(TRIM(proj_st)) = 'MN') AS minnesota_raw_rows,
      COUNTIF(UPPER(TRIM(proj_st)) = 'MN'
              AND NULLIF(TRIM(hud_id), '') IS NULL) AS mn_missing_ids,
      COUNT(DISTINCT IF(UPPER(TRIM(proj_st)) = 'MN',
                         NULLIF(TRIM(hud_id), ''), NULL)) AS mn_distinct_ids,
      ARRAY_LENGTH(v_expected_columns) AS declared_columns,
      (SELECT COUNT(*) FROM raw_schema_issues) AS schema_issues
    FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`;
  END;
  BEGIN
    -- P2 / 03: build the P1 Minnesota star model.
    DECLARE v_archive_sha256 STRING DEFAULT 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
    DECLARE v_source_confirmed BOOL DEFAULT TRUE; 
    DECLARE v_acquisition_date DATE 2026-10-13;
    DECLARE v_run_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    DECLARE v_release_key STRING DEFAULT LOWER(TRIM(v_archive_sha256));
    DECLARE v_rule_version STRING DEFAULT 'p2_v1';

    ASSERT v_source_confirmed
      AS 'Confirm the source release, LIHTCPUB.xlsx/Data, and P1 conditions first.';
    ASSERT REGEXP_CONTAINS(v_release_key, r'^[0-9a-f]{64}$')
      AS 'Enter the actual 64-character archive SHA-256; do not use a placeholder.';
    ASSERT (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`) = 55345
      AS 'Nationwide Raw count differs from the P0/P1 input. Investigate first.';

    -- Temporary parsing stage. Raw is left intact. No arbitrary deduplication.
    -- BEGIN_STAGE_QUERY
    CREATE OR REPLACE TEMP TABLE staged_mn AS
    WITH parsed AS (
      SELECT
        NULLIF(TRIM(hud_id), '') AS hud_id,
        'MN' AS state_code,
        NULLIF(UPPER(TRIM(proj_cty)), '') AS normalized_city_label,
        SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS parsed_service_year,
        SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS parsed_total_units,
        SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS parsed_low_income_units,
        NULLIF(TRIM(resyndication_cd), '') AS resyndication_cd
      FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
      WHERE UPPER(TRIM(proj_st)) = 'MN'
    ), classified AS (
      SELECT *,
        CASE
          WHEN parsed_service_year BETWEEN 1987 AND 2024 THEN 'valid_1987_2024'
          WHEN parsed_service_year = 9999 THEN 'unknown_9999'
          WHEN parsed_service_year = 8888 THEN 'unknown_8888'
          WHEN parsed_service_year IS NULL THEN 'missing_or_invalid'
          ELSE 'outside_1987_2024'
        END AS service_year_status,
        CASE
          WHEN parsed_total_units IS NULL THEN 'missing_or_invalid_total_units'
          WHEN parsed_low_income_units IS NULL THEN 'missing_or_invalid_low_income_units'
          WHEN parsed_total_units <= 0 THEN 'nonpositive_total_units'
          WHEN parsed_low_income_units < 0 THEN 'negative_low_income_units'
          WHEN parsed_low_income_units > parsed_total_units THEN 'low_income_exceeds_total'
          ELSE 'eligible'
        END AS unit_status
      FROM parsed
    )
    SELECT
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        v_release_key AS release_key, hud_id AS hud_id)))) AS activity_key,
      v_release_key AS release_key,
      hud_id,
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        state_code AS state_code,
        normalized_city_label AS normalized_city_label)))) AS city_key,
      IF(service_year_status = 'valid_1987_2024',
         parsed_service_year, 0) AS service_year_key,
      1 AS project_record_count,
      service_year_status,
      unit_status,
      unit_status = 'eligible' AS units_eligible,
      IF(unit_status = 'eligible', parsed_total_units, NULL) AS reported_total_units,
      IF(unit_status = 'eligible', parsed_low_income_units, NULL) AS reported_low_income_units,
      resyndication_cd,
      state_code,
      normalized_city_label
    FROM classified;
    -- END_STAGE_QUERY

    ASSERT (SELECT COUNT(*) FROM staged_mn) = 1144
      AS 'Minnesota subset differs from the P0/P1 input. Investigate first.';
    ASSERT (SELECT COUNTIF(hud_id IS NULL) FROM staged_mn) = 0
      AS 'A Minnesota project ID is missing. Do not silently discard it.';
    ASSERT (SELECT COUNT(*) FROM (
      SELECT release_key, hud_id FROM staged_mn
      GROUP BY release_key, hud_id HAVING COUNT(*) > 1
    )) = 0 AS 'Repeated Minnesota project IDs violate the proposed fact grain.';

    -- Create absent objects, preserving any earlier releases already built.
    -- Permanent DDL occurs before the transaction.
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release` (
      release_key STRING,
      archive_sha256 STRING,
      source_csv_uri STRING,
      source_archive_url STRING,
      source_member STRING,
      source_sheet STRING,
      acquisition_date DATE,
      coverage_label STRING,
      curation_rule_version STRING,
      nationwide_raw_rows INT64,
      minnesota_raw_rows INT64,
      first_registered_at TIMESTAMP,
      last_built_at TIMESTAMP
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city` (
      city_key STRING, state_code STRING, normalized_city_label STRING,
      display_city_label STRING, is_unknown BOOL
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year` (
      service_year_key INT64, service_year INT64, decade INT64, is_unknown BOOL
    );
    CREATE TABLE IF NOT EXISTS `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity` (
      activity_key STRING, release_key STRING, hud_id STRING,
      city_key STRING, service_year_key INT64, project_record_count INT64,
      service_year_status STRING, unit_status STRING, units_eligible BOOL,
      reported_total_units NUMERIC, reported_low_income_units NUMERIC,
      resyndication_cd STRING
    );

    -- A changed rule needs a documented migration.
    ASSERT NOT EXISTS (
      SELECT 1 FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release`
      WHERE release_key = v_release_key
        AND curation_rule_version IS DISTINCT FROM v_rule_version
    ) AS 'This release already uses another rule version. Review before rebuilding.';

    CREATE OR REPLACE TEMP TABLE staged_cities AS
    SELECT DISTINCT city_key, state_code, normalized_city_label,
      COALESCE(normalized_city_label, '[Unknown city]') AS display_city_label,
      normalized_city_label IS NULL AS is_unknown
    FROM staged_mn
    UNION DISTINCT
    SELECT
      TO_HEX(SHA256(TO_JSON_STRING(STRUCT(
        'MN' AS state_code, CAST(NULL AS STRING) AS normalized_city_label)))),
      'MN', CAST(NULL AS STRING), '[Unknown city]', TRUE;

    CREATE OR REPLACE TEMP TABLE staged_years AS
    SELECT service_year AS service_year_key, service_year,
      DIV(service_year, 10) * 10 AS decade, FALSE AS is_unknown
    FROM UNNEST(GENERATE_ARRAY(1987, 2024)) AS service_year
    UNION ALL
    SELECT 0, CAST(NULL AS INT64), CAST(NULL AS INT64), TRUE;

    -- Replace facts only for the selected release; keep other releases intact.
    -- INSERT/DELETE/MERGE are committed together. Temp stages disappear afterward.
    BEGIN
    BEGIN TRANSACTION;

    MERGE `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release` AS t
    USING (SELECT v_release_key AS release_key) AS s
    ON t.release_key = s.release_key
    WHEN MATCHED THEN UPDATE SET last_built_at = v_run_at
    WHEN NOT MATCHED THEN INSERT (
      release_key, archive_sha256, source_csv_uri, source_archive_url,
      source_member, source_sheet, acquisition_date, coverage_label,
      curation_rule_version, nationwide_raw_rows, minnesota_raw_rows,
      first_registered_at, last_built_at
    ) VALUES (
      v_release_key, v_release_key,
      'bq-test-copy://lucky-seis-732.HUD_LIHTC_P3_TEST.projects',
      'https://www.huduser.gov/lihtc/lihtcpub.zip',
      'SYNTHETIC_P3_TEST_COPY', 'Based on LIHTCPUB.xlsx/Data', v_acquisition_date, 'SYNTHETIC TEST; service years 1987-2024',
      v_rule_version, 55345, 1144, v_run_at, v_run_at
    );

    MERGE `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city` AS t
    USING staged_cities AS s ON t.city_key = s.city_key
    WHEN NOT MATCHED THEN INSERT (
      city_key, state_code, normalized_city_label, display_city_label, is_unknown
    ) VALUES (
      s.city_key, s.state_code, s.normalized_city_label,
      s.display_city_label, s.is_unknown
    );

    MERGE `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year` AS t
    USING staged_years AS s ON t.service_year_key = s.service_year_key
    WHEN NOT MATCHED THEN INSERT (
      service_year_key, service_year, decade, is_unknown
    ) VALUES (s.service_year_key, s.service_year, s.decade, s.is_unknown);

    DELETE FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity`
    WHERE release_key = v_release_key;

    INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity` (
      activity_key, release_key, hud_id, city_key, service_year_key,
      project_record_count, service_year_status, unit_status, units_eligible,
      reported_total_units, reported_low_income_units, resyndication_cd
    )
    SELECT activity_key, release_key, hud_id, city_key, service_year_key,
      project_record_count, service_year_status, unit_status, units_eligible,
      reported_total_units, reported_low_income_units, resyndication_cd
    FROM staged_mn;

    COMMIT TRANSACTION;
    EXCEPTION WHEN ERROR THEN
      ROLLBACK TRANSACTION;
      RAISE;
    END;

    -- Save this one-row result, then run 04_acceptance.sql.
    SELECT
      'P2_CURATED_BUILD' AS result_set,
      v_run_at AS build_started_at_utc,
      v_release_key AS release_key,
      COUNT(*) AS curated_project_records,
      COUNT(DISTINCT hud_id) AS distinct_hud_ids,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024) AS valid_year_records,
      COUNTIF(service_year_key = 0) AS unknown_or_outside_year_records,
      COUNTIF(units_eligible) AS unit_eligible_records_all_years,
      COUNTIF(NOT units_eligible) AS unit_excluded_records_all_years,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024 AND units_eligible)
        AS unit_eligible_records_valid_years,
      COUNTIF(service_year_key BETWEEN 1987 AND 2024 AND NOT units_eligible)
        AS unit_excluded_records_valid_years
    FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity`
    WHERE release_key = v_release_key;
  END;
  BEGIN
    -- P2 / 04: inspect the implemented Raw -> Curated path. GoogleSQL; US.
    DECLARE v_release_key STRING DEFAULT 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
    DECLARE v_checked_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP();
    ASSERT v_release_key IS NOT NULL
      AS 'Select exactly one registered release; set its explicit release key.';

    CREATE OR REPLACE TEMP TABLE checked_fact AS
    SELECT * FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity`
    WHERE release_key = v_release_key;

    -- CHECK 1: keys and the actual joins, not just the Raw identifier profile.
    CREATE OR REPLACE TEMP TABLE joined_fact AS
    SELECT f.*, c.state_code, c.normalized_city_label,
      y.service_year, r.archive_sha256
    FROM checked_fact AS f
    JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city` AS c USING (city_key)
    JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year` AS y USING (service_year_key)
    JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release` AS r USING (release_key);

    CREATE OR REPLACE TEMP TABLE grain_metrics AS
    SELECT
      (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
       WHERE UPPER(TRIM(proj_st)) = 'MN') AS raw_mn_records,
      (SELECT COUNT(*) FROM checked_fact) AS curated_records,
      (SELECT COUNT(*) FROM joined_fact) AS records_after_dimension_joins,
      (SELECT COALESCE(SUM(project_record_count), 0) FROM joined_fact)
        AS project_count_after_dimension_joins,
      (SELECT COUNTIF(NULLIF(TRIM(hud_id), '') IS NULL
                      OR activity_key IS NULL OR release_key IS NULL)
       FROM checked_fact) AS missing_fact_keys,
      (SELECT COUNT(*) FROM (
        SELECT release_key, hud_id FROM checked_fact
        GROUP BY release_key, hud_id HAVING COUNT(*) > 1
      )) AS repeated_business_key_groups,
      (SELECT COUNT(*) FROM (
        SELECT activity_key FROM checked_fact
        GROUP BY activity_key HAVING COUNT(*) > 1
      )) AS repeated_activity_key_groups,
      (SELECT COUNT(*) FROM (
        SELECT release_key, hud_id FROM joined_fact
        GROUP BY release_key, hud_id HAVING COUNT(*) > 1
      )) AS repeated_groups_after_joins,
      (SELECT COUNT(*) FROM (
        SELECT city_key FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city`
        GROUP BY city_key HAVING COUNT(*) > 1
      )) AS repeated_city_keys,
      (SELECT COUNT(*) FROM (
        SELECT service_year_key FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year`
        GROUP BY service_year_key HAVING COUNT(*) > 1
      )) AS repeated_year_keys,
      (SELECT COUNT(*) FROM (
        SELECT release_key FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release`
        GROUP BY release_key HAVING COUNT(*) > 1
      )) AS repeated_release_keys,
      (SELECT COUNT(*) FROM checked_fact AS f
       LEFT JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city` AS c USING (city_key)
       LEFT JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year` AS y USING (service_year_key)
       LEFT JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_release` AS r USING (release_key)
       WHERE c.city_key IS NULL OR y.service_year_key IS NULL
          OR r.release_key IS NULL) AS unmatched_relationship_rows,
      (SELECT COUNTIF(project_record_count IS DISTINCT FROM 1)
       FROM checked_fact) AS project_count_rule_errors;

    -- CHECK 2: recompute eligibility directly from Raw, without using Curated flags.
    CREATE OR REPLACE TEMP TABLE expected_from_raw AS
    WITH parsed AS (
      SELECT
        NULLIF(TRIM(hud_id), '') AS hud_id,
        NULLIF(UPPER(TRIM(proj_cty)), '') AS expected_city,
        SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS service_year,
        SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS total_units,
        SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS low_income_units
      FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
      WHERE UPPER(TRIM(proj_st)) = 'MN'
    )
    SELECT *,
      COALESCE(service_year BETWEEN 1987 AND 2024, FALSE) AS valid_year,
      COALESCE(total_units > 0 AND low_income_units >= 0
               AND low_income_units <= total_units, FALSE) AS expected_units_eligible
    FROM parsed;

    CREATE OR REPLACE TEMP TABLE field_comparisons AS
    SELECT
      COUNTIF(e.hud_id IS NULL OR f.hud_id IS NULL) AS missing_or_unexpected_ids,
      COUNTIF(f.units_eligible IS DISTINCT FROM e.expected_units_eligible)
        AS eligibility_flag_errors,
      COUNTIF(f.reported_total_units IS DISTINCT FROM
                IF(e.expected_units_eligible, e.total_units, NULL)
           OR f.reported_low_income_units IS DISTINCT FROM
                IF(e.expected_units_eligible, e.low_income_units, NULL))
        AS unit_measure_errors,
      COUNTIF(f.service_year_key IS DISTINCT FROM IF(e.valid_year, e.service_year, 0))
        AS service_year_mapping_errors
    FROM expected_from_raw AS e
    FULL OUTER JOIN checked_fact AS f USING (hud_id);

    CREATE OR REPLACE TEMP TABLE audience_raw AS
    SELECT
      COUNT(*) AS valid_year_records,
      COUNTIF(expected_units_eligible) AS unit_eligible_records,
      COUNTIF(NOT expected_units_eligible) AS unit_excluded_records,
      SUM(IF(expected_units_eligible, total_units, NULL)) AS total_units,
      SUM(IF(expected_units_eligible, low_income_units, NULL)) AS low_income_units
    FROM expected_from_raw WHERE valid_year;

    CREATE OR REPLACE TEMP TABLE audience_curated AS
    SELECT
      COUNT(*) AS valid_year_records,
      COUNTIF(units_eligible) AS unit_eligible_records,
      COUNTIF(NOT units_eligible) AS unit_excluded_records,
      SUM(reported_total_units) AS total_units,
      SUM(reported_low_income_units) AS low_income_units
    FROM joined_fact
    WHERE state_code = 'MN' AND service_year BETWEEN 1987 AND 2024;

    CREATE OR REPLACE TEMP TABLE meaning_metrics AS
    SELECT x.*,
      (SELECT COUNT(*) FROM expected_from_raw AS e
       JOIN joined_fact AS j USING (hud_id)
       WHERE j.state_code IS DISTINCT FROM 'MN'
          OR j.normalized_city_label IS DISTINCT FROM e.expected_city)
        AS city_mapping_errors,
      (SELECT COUNTIF(NOT units_eligible
                      AND (reported_total_units IS NOT NULL
                           OR reported_low_income_units IS NOT NULL))
       FROM checked_fact) AS ineligible_records_with_unit_measures,
      r.valid_year_records AS raw_valid_year_records,
      c.valid_year_records AS curated_valid_year_records,
      r.unit_eligible_records AS raw_unit_eligible_records,
      c.unit_eligible_records AS curated_unit_eligible_records,
      r.unit_excluded_records AS raw_unit_excluded_records,
      c.unit_excluded_records AS curated_unit_excluded_records,
      r.total_units AS raw_eligible_total_units,
      c.total_units AS curated_eligible_total_units,
      r.low_income_units AS raw_eligible_low_income_units,
      c.low_income_units AS curated_eligible_low_income_units
    FROM field_comparisons AS x
    CROSS JOIN audience_raw AS r CROSS JOIN audience_curated AS c;

    -- Keep both acceptance checks together in the final result grid.
    CREATE OR REPLACE TEMP TABLE acceptance_results AS
    SELECT
      v_checked_at AS checked_at_utc,
      '1. Curated grain and relationships' AS acceptance_check,
      'MN Raw = Curated = joined project count; zero key or relationship violations'
        AS expected,
      TO_JSON_STRING(g) AS observed_metrics,
      IF(raw_mn_records = curated_records
         AND curated_records = records_after_dimension_joins
         AND curated_records = project_count_after_dimension_joins
         AND curated_records > 0
         AND missing_fact_keys = 0 AND repeated_business_key_groups = 0
         AND repeated_activity_key_groups = 0 AND repeated_groups_after_joins = 0
         AND repeated_city_keys = 0 AND repeated_year_keys = 0
         AND repeated_release_keys = 0 AND unmatched_relationship_rows = 0
         AND project_count_rule_errors = 0,
         'PASS', 'REVIEW') AS result
    FROM grain_metrics AS g
    UNION ALL
    SELECT
      v_checked_at,
      '2. Year scope and eligible unit meaning',
      'Zero field-rule errors; Raw and Curated counts and unit sums reconcile',
      TO_JSON_STRING(m),
      IF(missing_or_unexpected_ids = 0 AND eligibility_flag_errors = 0
         AND unit_measure_errors = 0 AND service_year_mapping_errors = 0
         AND city_mapping_errors = 0 AND ineligible_records_with_unit_measures = 0
         AND raw_valid_year_records = curated_valid_year_records
         AND raw_unit_eligible_records = curated_unit_eligible_records
         AND raw_unit_excluded_records = curated_unit_excluded_records
         AND raw_eligible_total_units IS NOT DISTINCT FROM curated_eligible_total_units
         AND raw_eligible_low_income_units IS NOT DISTINCT FROM curated_eligible_low_income_units,
         'PASS', 'REVIEW')
    FROM meaning_metrics AS m
    ORDER BY acceptance_check;

    -- FINAL RESULT: two acceptance rows plus the same compact field-trace JSON.
    SELECT a.*,
      TO_JSON_STRING(STRUCT(
      v_release_key AS release_key,
      (SELECT COUNT(*) FROM checked_fact) AS curated_project_records,
      r.valid_year_records AS raw_valid_year_records,
      c.valid_year_records AS curated_valid_year_records,
      r.unit_eligible_records AS raw_unit_eligible_records_valid_years,
      c.unit_eligible_records AS curated_unit_eligible_records_valid_years,
      r.unit_excluded_records AS raw_unit_excluded_records_valid_years,
      c.unit_excluded_records AS curated_unit_excluded_records_valid_years,
      r.low_income_units AS independently_calculated_reported_low_income_units,
      c.low_income_units AS curated_reported_low_income_units,
      r.total_units AS independently_calculated_reported_total_units,
      c.total_units AS curated_reported_total_units
      )) AS field_trace
    FROM acceptance_results AS a
    CROSS JOIN audience_raw AS r CROSS JOIN audience_curated AS c
    ORDER BY acceptance_check;
  END;

  CREATE OR REPLACE VIEW `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity`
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
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity` AS f
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_city` AS c USING(city_key)
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.dim_service_year` AS y USING(service_year_key)
  WHERE f.release_key = 'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288'
    AND c.state_code = 'MN'
    AND y.service_year BETWEEN 1987 AND 2024
  GROUP BY f.release_key, f.city_key, c.state_code,
    c.normalized_city_label, c.display_city_label, y.service_year;
  BEGIN
    -- P3 Part 2. Independent Raw -> Serving reconciliation.
    CREATE OR REPLACE TEMP TABLE p3_expected_groups AS
    WITH parsed AS (
      SELECT
        NULLIF(UPPER(TRIM(proj_cty)), '') AS normalized_city_label,
        SAFE_CAST(NULLIF(TRIM(yr_pis), '') AS INT64) AS service_year,
        SAFE_CAST(NULLIF(TRIM(n_units), '') AS NUMERIC) AS total_units,
        SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC) AS low_income_units
      FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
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
    FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity`;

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
    FULL OUTER JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity` o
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
  END;

  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  SELECT p_run_id, p_stage, CURRENT_TIMESTAMP(),
         CONCAT('P2: ',acceptance_check), expected, observed_metrics, result
  FROM acceptance_results;
  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  SELECT p_run_id, p_stage, CURRENT_TIMESTAMP(),
         check_name, expected, observed, result
  FROM p3_check_results;
  ASSERT NOT EXISTS (
    SELECT 1 FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
    WHERE run_id=p_run_id AND stage=p_stage AND result!='PASS'
  ) AS 'An upstream or Serving check needs REVIEW; saved metrics identify it.';
END;

CREATE OR REPLACE PROCEDURE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(
  p_run_id STRING,p_stage STRING,p_dataset STRING)
BEGIN
  DECLARE p_target STRING;
  ASSERT p_dataset IN ('lucky-seis-732.HUD_LIHTC','lucky-seis-732.HUD_LIHTC_P3_TEST') AS 'Unexpected dataset';
  SET p_target=(SELECT hud_id FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` WHERE run_id=p_run_id);
  EXECUTE IMMEDIATE FORMAT('''
    INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results`
    WITH chosen AS (
      SELECT f.*,c.normalized_city_label,y.service_year
      FROM `%s.fact_project_activity` f
      JOIN `%s.dim_city` c USING(city_key)
      JOIN `%s.dim_service_year` y USING(service_year_key)
      WHERE f.release_key=@release_key AND f.hud_id=@target
    )
    SELECT @run_id,@stage,CURRENT_TIMESTAMP(),
      c.normalized_city_label,c.service_year,
      (SELECT li_units FROM `%s.projects`
       WHERE UPPER(TRIM(proj_st))='MN' AND NULLIF(TRIM(hud_id),'')=@target),
      c.reported_low_income_units,
      (SELECT reported_low_income_units FROM `%s.serving_city_year_activity`
       WHERE city_key=c.city_key AND service_year=c.service_year_key),
      (SELECT SUM(reported_project_records) FROM `%s.serving_city_year_activity`),
      (SELECT SUM(reported_low_income_units) FROM `%s.serving_city_year_activity`),
      (SELECT SUM(unit_eligible_records) FROM `%s.serving_city_year_activity`),
      (SELECT SUM(unit_excluded_records) FROM `%s.serving_city_year_activity`)
    FROM chosen c
  ''',p_dataset,p_dataset,p_dataset,p_dataset,p_dataset,p_dataset,p_dataset,p_dataset,p_dataset)
  USING p_run_id AS run_id,p_stage AS stage,p_target AS target,'e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288' AS release_key;
END;

CREATE OR REPLACE PROCEDURE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(
  p_run_id STRING,p_stage STRING,p_name STRING,p_before STRING,p_after STRING)
BEGIN
  DECLARE v_differences INT64;
  ASSERT REGEXP_CONTAINS(p_before,r'^lucky-seis-732[.]HUD_LIHTC(_P3_TEST)?[.][A-Za-z0-9_]+$')
     AND REGEXP_CONTAINS(p_after,r'^lucky-seis-732[.]HUD_LIHTC(_P3_TEST)?[.][A-Za-z0-9_]+$')
    AS 'Unexpected comparison object';
  EXECUTE IMMEDIATE FORMAT('''
    WITH b AS (
      SELECT TO_JSON_STRING(t) AS row_value,COUNT(*) AS n
      FROM `%s` t GROUP BY row_value
    ),a AS (
      SELECT TO_JSON_STRING(t) AS row_value,COUNT(*) AS n
      FROM `%s` t GROUP BY row_value
    )
    SELECT COUNT(*) FROM b FULL OUTER JOIN a USING(row_value)
    WHERE b.n IS DISTINCT FROM a.n
  ''',p_before,p_after) INTO v_differences;
  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  VALUES(p_run_id,p_stage,CURRENT_TIMESTAMP(),p_name,'0',
    CAST(v_differences AS STRING),IF(v_differences=0,'PASS','REVIEW'));
  ASSERT v_differences=0 AS 'Exact row-value comparison failed; inspect p3_checks.';
END;

-- The executable demonstration begins here.
BEGIN
  DECLARE v_run_id STRING DEFAULT GENERATE_UUID();
  DECLARE v_target STRING;
  DECLARE v_original_text STRING;
  DECLARE v_original_units NUMERIC;
  DECLARE v_changed_units NUMERIC;
  DECLARE v_error STRING;
  DECLARE v_fact_changes INT64;
  DECLARE v_serving_changes INT64;

  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_runs`
  VALUES(v_run_id,CURRENT_TIMESTAMP(),NULL,'RUNNING','e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288',NULL);

  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_input_baseline` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC.projects`;
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.projects` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_input_baseline`;

  INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases`
  SELECT v_run_id,NULLIF(TRIM(hud_id),''),li_units,
    SAFE_CAST(NULLIF(TRIM(li_units),'') AS NUMERIC),
    SAFE_CAST(NULLIF(TRIM(li_units),'') AS NUMERIC)-NUMERIC '1',
    NULLIF(UPPER(TRIM(proj_cty)), ''),
    SAFE_CAST(NULLIF(TRIM(yr_pis),'') AS INT64)
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
  WHERE UPPER(TRIM(proj_st))='MN'
    AND NULLIF(TRIM(hud_id),'') IS NOT NULL
    AND NULLIF(TRIM(proj_cty),'') IS NOT NULL
    AND SAFE_CAST(NULLIF(TRIM(yr_pis),'') AS INT64) BETWEEN 1987 AND 2024
    AND SAFE_CAST(NULLIF(TRIM(n_units),'') AS NUMERIC)>0
    AND SAFE_CAST(NULLIF(TRIM(li_units),'') AS NUMERIC)
        BETWEEN NUMERIC '1' AND SAFE_CAST(NULLIF(TRIM(n_units),'') AS NUMERIC)
  ORDER BY NULLIF(TRIM(hud_id),'') LIMIT 1;
  ASSERT (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` WHERE run_id=v_run_id)=1
    AS 'No suitable eligible record for the one-unit test.';
  SET (v_target,v_original_text,v_original_units,v_changed_units)=(
    SELECT AS STRUCT hud_id,original_li_units_text,
      original_low_income_units,changed_low_income_units
    FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` WHERE run_id=v_run_id
  );

  -- Baseline and full same-input rerun use the complete saved P2 path.
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_production`(v_run_id,'production_baseline');
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'production_baseline','lucky-seis-732.HUD_LIHTC');
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_before` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`;
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_fact_before` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity` WHERE release_key='e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';

  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_production`(v_run_id,'production_same_input');
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'production_same_input','lucky-seis-732.HUD_LIHTC');
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'same_input','same_input_serving_differences',
    'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_before','lucky-seis-732.HUD_LIHTC.serving_city_year_activity');

  -- Test downstream SQL reads this copy, with its own dimensions/fact/Serving.
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_test`(v_run_id,'test_baseline');
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'test_baseline','lucky-seis-732.HUD_LIHTC_P3_TEST');
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_before` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity`;
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_fact_before` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity`;
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'test_baseline','test_baseline_matches_production',
    'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_before','lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity');

  ASSERT (SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
    WHERE UPPER(TRIM(proj_st))='MN' AND NULLIF(TRIM(hud_id),'')=v_target)=1
    AS 'The test UPDATE must identify exactly one source row.';

  BEGIN
    -- Change precisely one numeric source cell. Do not run a Raw load after this.
    UPDATE `lucky-seis-732.HUD_LIHTC_P3_TEST.projects`
    SET li_units=CAST(v_changed_units AS STRING)
    WHERE UPPER(TRIM(proj_st))='MN' AND NULLIF(TRIM(hud_id),'')=v_target;
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_test`(v_run_id,'test_changed');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'test_changed','lucky-seis-732.HUD_LIHTC_P3_TEST');
    CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_changed` AS
    SELECT * FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity`;

    SET v_fact_changes=(
      SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_fact_before` b
      FULL OUTER JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity` a USING(activity_key)
      WHERE TO_JSON_STRING(b) IS DISTINCT FROM TO_JSON_STRING(a)
    );
    SET v_serving_changes=(
      SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_before` b
      FULL OUTER JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity` a
      USING(release_key,city_key,service_year)
      WHERE TO_JSON_STRING(b) IS DISTINCT FROM TO_JSON_STRING(a)
    );
    INSERT INTO `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks` VALUES
      (v_run_id,'test_changed',CURRENT_TIMESTAMP(),'changed_fact_rows','1',
       CAST(v_fact_changes AS STRING),IF(v_fact_changes=1,'PASS','REVIEW')),
      (v_run_id,'test_changed',CURRENT_TIMESTAMP(),'changed_serving_rows','1',
       CAST(v_serving_changes AS STRING),IF(v_serving_changes=1,'PASS','REVIEW'));
    ASSERT v_fact_changes=1 AND v_serving_changes=1
      AS 'The single-cell test must change exactly one fact and one city/year row.';
    ASSERT (
      SELECT COUNT(*) FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` a
      JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` b USING(run_id)
      WHERE a.run_id=v_run_id AND a.stage='test_changed' AND b.stage='test_baseline'
        AND a.curated_low_income_units=b.curated_low_income_units-NUMERIC '1'
        AND a.city_year_low_income_units=b.city_year_low_income_units-NUMERIC '1'
        AND a.statewide_low_income_units=b.statewide_low_income_units-NUMERIC '1'
        AND a.statewide_project_records=b.statewide_project_records
        AND a.statewide_unit_eligible_records=b.statewide_unit_eligible_records
        AND a.statewide_unit_excluded_records=b.statewide_unit_excluded_records
    )=1 AS 'Unexpected before/after measure or count change.';

    -- Restore the original STRING exactly, then rerun the same downstream steps.
    UPDATE `lucky-seis-732.HUD_LIHTC_P3_TEST.projects` SET li_units=v_original_text
    WHERE UPPER(TRIM(proj_st))='MN' AND NULLIF(TRIM(hud_id),'')=v_target;
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_test`(v_run_id,'test_restored');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'test_restored','lucky-seis-732.HUD_LIHTC_P3_TEST');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'test_restored','restored_input_differences',
      'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_input_baseline','lucky-seis-732.HUD_LIHTC_P3_TEST.projects');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'test_restored','restored_fact_differences',
      'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_fact_before','lucky-seis-732.HUD_LIHTC_P3_TEST.fact_project_activity');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'test_restored','restored_serving_differences',
      'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_before','lucky-seis-732.HUD_LIHTC_P3_TEST.serving_city_year_activity');
  EXCEPTION WHEN ERROR THEN
    SET v_error=@@error.message;
    UPDATE `lucky-seis-732.HUD_LIHTC_P3_TEST.projects` SET li_units=v_original_text
    WHERE UPPER(TRIM(proj_st))='MN' AND NULLIF(TRIM(hud_id),'')=v_target;
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_refresh_test`(v_run_id,'test_recovery');
    CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_save_stage`(v_run_id,'test_recovery','lucky-seis-732.HUD_LIHTC_P3_TEST');
    UPDATE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_runs`
    SET state='FAILED_TEST_RESTORED',finished_at=CURRENT_TIMESTAMP(),error_message=v_error
    WHERE run_id=v_run_id;
    RAISE USING MESSAGE=v_error;
  END;

  -- Test changes must not reach the original input or production audience view.
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'production_after_test','original_raw_differences',
    'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_input_baseline','lucky-seis-732.HUD_LIHTC.projects');
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'production_after_test','production_serving_differences',
    'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_before','lucky-seis-732.HUD_LIHTC.serving_city_year_activity');
  CREATE OR REPLACE TABLE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_fact_after` AS
  SELECT * FROM `lucky-seis-732.HUD_LIHTC.fact_project_activity` WHERE release_key='e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288';
  CALL `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_compare`(v_run_id,'production_after_test','production_fact_differences',
    'lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_fact_before','lucky-seis-732.HUD_LIHTC_P3_TEST.p3_production_fact_after');

  UPDATE `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_runs`
  SET state='COMPLETE',finished_at=CURRENT_TIMESTAMP()
  WHERE run_id=v_run_id;

  -- FINAL GRID: compact checks and actual before/after/restored values.
  SELECT stage,check_name AS metric,expected,observed,result
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
  WHERE run_id=v_run_id
    AND (stage='production_baseline' AND NOT STARTS_WITH(check_name,'P2:')
      OR check_name IN ('same_input_serving_differences','test_baseline_matches_production',
         'changed_fact_rows','changed_serving_rows','restored_input_differences',
         'restored_fact_differences','restored_serving_differences',
         'original_raw_differences','production_serving_differences','production_fact_differences'))
  UNION ALL
  SELECT s.stage,'test_source_li_units',
    CAST(IF(s.stage='test_changed',c.changed_low_income_units,c.original_low_income_units) AS STRING),
    s.raw_li_units_text,
    IF(SAFE_CAST(s.raw_li_units_text AS NUMERIC)=
       IF(s.stage='test_changed',c.changed_low_income_units,c.original_low_income_units),'PASS','REVIEW')
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` s
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` c USING(run_id)
  WHERE s.run_id=v_run_id AND s.stage IN ('test_baseline','test_changed','test_restored')
  UNION ALL
  SELECT s.stage,'curated_low_income_units',
    CAST(IF(s.stage='test_changed',c.changed_low_income_units,c.original_low_income_units) AS STRING),
    CAST(s.curated_low_income_units AS STRING),
    IF(s.curated_low_income_units=
       IF(s.stage='test_changed',c.changed_low_income_units,c.original_low_income_units),'PASS','REVIEW')
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` s
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_test_cases` c USING(run_id)
  WHERE s.run_id=v_run_id AND s.stage IN ('test_baseline','test_changed','test_restored')
  UNION ALL
  SELECT s.stage,'city_year_low_income_units',
    CAST(b.city_year_low_income_units-IF(s.stage='test_changed',NUMERIC '1',NUMERIC '0') AS STRING),
    CAST(s.city_year_low_income_units AS STRING),
    IF(s.city_year_low_income_units=
       b.city_year_low_income_units-IF(s.stage='test_changed',NUMERIC '1',NUMERIC '0'),'PASS','REVIEW')
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` s
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` b USING(run_id)
  WHERE s.run_id=v_run_id AND b.stage='test_baseline'
    AND s.stage IN ('test_baseline','test_changed','test_restored')
  UNION ALL
  SELECT s.stage,'statewide_project_records',CAST(b.statewide_project_records AS STRING),
    CAST(s.statewide_project_records AS STRING),
    IF(s.statewide_project_records=b.statewide_project_records,'PASS','REVIEW')
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` s
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` b USING(run_id)
  WHERE s.run_id=v_run_id AND b.stage='test_baseline'
    AND s.stage IN ('test_baseline','test_changed','test_restored')
  UNION ALL
  SELECT s.stage,'statewide_low_income_units',
    CAST(b.statewide_low_income_units-IF(s.stage='test_changed',NUMERIC '1',NUMERIC '0') AS STRING),
    CAST(s.statewide_low_income_units AS STRING),
    IF(s.statewide_low_income_units=
       b.statewide_low_income_units-IF(s.stage='test_changed',NUMERIC '1',NUMERIC '0'),'PASS','REVIEW')
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` s
  JOIN `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_stage_results` b USING(run_id)
  WHERE s.run_id=v_run_id AND b.stage='test_baseline'
    AND s.stage IN ('test_baseline','test_changed','test_restored')
  ORDER BY stage,metric;
END;

