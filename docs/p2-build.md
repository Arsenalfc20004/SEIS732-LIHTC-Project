**Execution status: Raw verification, Curated build, and both acceptance checks completed.** I ran SQL 02, SQL 03, and SQL 04 in BigQuery. Both acceptance checks returned PASS. The observations below are transcribed from my result; the archive checksum was reported separately. Serving and the formal rerun, changed-input, and history demonstrations remain for P3.

## P3 completion and repository update

P3 Parts 1–3 are complete. My independent Serving check returned six PASS results, and the demonstration returned 31 PASS results. The tables in the P3 sections below record the expected and observed values from my BigQuery outputs, reported December 2, 2026. This reporting date is separate from the actual job timestamps retained in the cloud audit tables.

**Reproducible execution order:** approved input and existing Raw → P2 SQL 02 → SQL 03 → SQL 04 → P3 SQL 05 → SQL 06 → SQL 07. Use project `lucky-seis-732` and job location **US**. SQL 07 runs the saved P2 path to establish its production baseline and again for the same-input comparison. Its changed-input phase uses a separate test copy and reruns only the downstream steps after the update.

## 1. Establish the input and run ingestion

My intended user is a Minnesota Housing program analyst reviewing historical LIHTC activity. My primary question is: **Which Minnesota cities have the most reported LIHTC project records and reported low-income units for projects placed in service from 1987 through 2024?**

P2 builds the Raw-to-Curated path needed for that question. The city/year Serving view and dashboard remain for P3. I am retaining the [P1 model](p1-plan.md) and [diagram](model.svg), including the release-specific fact grain. I have not changed the source or counted project records as unique physical homes.

| Input or resource | My project record |
| --- | --- |
| Provider and source | HUD National LIHTC property-level database; [source page](https://www.huduser.gov/portal/datasets/lihtc/property.html) |
| Official archive | `https://www.huduser.gov/lihtc/lihtcpub.zip` |
| File identified in P0/P1 | `LIHTCPUB.xlsx`, worksheet `Data`; 80 fields; dictionary coverage 1987–2024 |
| Cloud Storage input | `gs://lihtc-hud-data-seis732/projects.csv` |
| Execution project | `lucky-seis-732` |
| BigQuery dataset | `HUD_LIHTC` |
| Raw table | `lucky-seis-732.HUD_LIHTC.projects` |
| Processing location | `US`, the dataset and specified processing location for these scripts |
| Curated subset | All records where `UPPER(TRIM(proj_st)) = 'MN'`; retain unknown years and invalid unit records with flags |
| Declared source selection | P0-matching HUD archive; `LIHTCPUB.xlsx`, worksheet `Data`, exported to the stated `projects.csv`. The source-confirmation flag was enabled for SQL 03 |
| Actual archive SHA-256 | `e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288`; matches the P0 archive reference |
| Actual acquisition date | Not separately recorded for this P2 run; the checksum identifies the archive, and the verification/build/check times are recorded below |
| Feedback record | Instructor P1 feedback supported the project-count, unit-eligibility, and release-history choices. The requested progress update and direct diagram/SQL links are now included in the revised main P1 plan |

My instructor approved the external HUD source with conditions. I retained the source selection from P0/P1, reported an archive checksum matching P0, used consistent cloud names, and reconciled the loaded fields and counts with the local profile. The reported-activity interpretation is retained throughout the model. Source confirmation was declared when I enabled the SQL 03 guard; the SQL checks validate the loaded data rather than independently audit the manual workbook-to-CSV export. In the P1 feedback, the instructor asked for a documentation update rather than a change to the model or transformation rules. I updated the [main P1 plan](p1-plan.md) to reflect the completed Raw work and current build progress, with direct links to the model and comparison SQL. The grain and reported-activity interpretation remain unchanged.

**Source-to-Raw procedure.** I reuse the existing Raw table. To reproduce its load, select the `Data` sheet from the verified workbook and export a UTF-8 CSV with all 80 columns in their original order and one header row. Preserve text identifiers, blank values, and special year codes. Upload it to the stated Cloud Storage object. The optional recovery block in [02_ingest.sql](../sql/02_ingest.sql) defines all 80 fields as STRING and uses CSV format, UTF-8 encoding, one skipped header row, quoted newlines allowed, zero malformed records allowed, and `LOAD DATA OVERWRITE`. It replaces that designated Raw table rather than appending another copy. I do not reload a working table merely to create new evidence.

The active part of `02_ingest.sql` checks every Raw field name, position, and type, then returns input counts and a verification timestamp. One Raw row represents one HUD project record in the imported nationwide snapshot. Raw preserves the source codes and values before analytical typing or Minnesota filtering.

| Input observation | Previously reported in P1 | My current P2 result |
| --- | ---: | --- |
| Nationwide Raw records | 55,345 | 55,345 |
| Minnesota Raw records | 1,144 | 1,144 |
| Distinct nonblank Minnesota IDs | 1,144 | 1,144 |
| Missing Minnesota IDs | 0 | 0 |
| Declared fields / full schema issues | 80 fields; earlier checks confirmed STRING types | 80 / 0 |
| Last input verification, UTC | Earlier results recorded October 28, 2026 | 2026-11-11 21:36:49.162310 UTC |

**Observed Raw conclusion.** The nationwide and Minnesota counts agree with the previously reported P1 profile. All 1,144 Minnesota records have distinct nonblank IDs. The full schema check reports zero issues across 80 declared fields; SQL 02 compares their names, positions, and STRING types. This supports reusing Raw as the input to curation. The later SQL 04 checks verify the implemented Curated grain, relationships, and measure rules.

The HUD download URL and the uploaded object can change. Reproducing the identical input depends on retaining the original files outside Git and recording their identity. Matching counts alone do not prove byte-for-byte identity.

## 2. Build Curated at the intended grain

The implemented rules are in [03_curate.sql](../sql/03_curate.sql). **One fact row represents one Minnesota HUD project record in one verified source release.** The business key is `(release_key, hud_id)`, with whitespace trimmed from `hud_id`. The release key is the verified archive SHA-256. A deterministic hash of the release/ID pair becomes `activity_key`; the source ID remains available separately.

| Curated object | One row represents |
| --- | --- |
| `lucky-seis-732.HUD_LIHTC.fact_project_activity` | One Minnesota project record per verified release |
| `lucky-seis-732.HUD_LIHTC.dim_city` | One state/normalized reported-city label, including an unknown member |
| `lucky-seis-732.HUD_LIHTC.dim_service_year` | One service year from 1987–2024, plus key `0` for unknown or outside-scope years |
| `lucky-seis-732.HUD_LIHTC.dim_release` | One verified source archive and its provenance, rule version, and build timestamps |

I retain every Minnesota project record. Missing or repeated trimmed IDs stop the build; I do not remove them through arbitrary deduplication. P1 reported no such ID problems. This source therefore needs a uniqueness check rather than the latest-capture rule used in our Craigslist lab.

City labels are trimmed and converted to uppercase. A blank city maps to the unknown member, while differently spelled labels remain distinct. This supports transparent city comparisons without claiming that labels represent verified municipal boundaries.

Service years use `SAFE_CAST` to INT64. Years in 1987–2024 map to their year key. Codes `9999` and `8888`, missing or invalid years, and other outside-window years map to key `0`, with separate status labels. Their records remain in the fact for reconciliation. The eventual audience query will filter on the year dimension.

Unit fields use `SAFE_CAST` to NUMERIC. A record contributes units only when total units are positive and low-income units are nonnegative and do not exceed total units. Both Curated unit measures are NULL when that rule fails. The record still contributes `project_record_count = 1`. A genuine zero low-income-unit value is retained when it passes the rule. Blank or invalid numeric text remains distinguishable through `unit_status`. I preserve `resyndication_cd`, with a blank value left unknown, and do not substitute `n_unitsr` or `li_unitr` for the selected measures.

| Curated observation | Expected for the P1 input | My P2 result |
| --- | --- | --- |
| Fact records / distinct IDs | 1,144 / 1,144 | 1,144 / 1,144 |
| Valid-year records | 1,143 | 1,143 |
| Unknown or outside-year records | 1 | 1 |
| Unit-eligible / unit-excluded records, all years | Measure now; retain all project records | 1,142 eligible / 2 excluded |
| Unit-eligible / unit-excluded records, valid years | Measure the overlap; do not infer it by subtracting two from 1,143 | 1,141 eligible / 2 excluded |
| Build time and release key | Actual execution values | 2026-11-11 22:07:26.670323 UTC; release key `e07acee706174b276f89596d614ac5699efa9848659e5834fdfb5198fa0a7288` |

**Observed count explanation.** The nationwide-to-Curated difference is 54,201 records because the fact covers Minnesota rather than all states. Minnesota Raw and Curated both contain 1,144 records, with 1,144 distinct Curated HUD IDs. The build retained the one unknown/outside-year record for reconciliation. It classified 1,142 records as unit-eligible and two as unit-excluded across all years. Within the 1,143 valid-year records, 1,141 are unit-eligible and two are excluded, so both exclusions occur in the reporting-year cohort. These records remain in project counts. Check 1 passed with 1,144 records after the dimension joins and a project-count sum of 1,144. Check 2 passed the field-rule checks and the independent Raw-to-Curated count and unit-sum reconciliation.

**My field trace.** The source workbook's `li_units` becomes Raw `projects.li_units` as STRING. Curation parses it with `SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC)` and evaluates it with the similarly parsed `n_units`. Only eligible records populate `fact_project_activity.reported_low_income_units`; otherwise both unit measures are NULL.

| Observed trace evidence | Result and source |
| --- | --- |
| Curated records within service years 1987–2024 | 1,143; SQL 03 build result |
| Valid-year records eligible to contribute unit measures | 1,141; SQL 03 build result |
| Valid-year records excluded from unit measures but retained in project counts | 2; SQL 03 build result |
| Independent Raw/Curated eligibility, mapping, and unit-sum reconciliation | PASS; SQL 04 Check 2 |

The count of 1,141 supplies the compact observed evidence for the field trace. Check 2 independently recomputed eligibility from Raw and required equality with the Curated counts and both unit sums. Its PASS result supports that reconciliation. The long JSON values were clipped in the supplied screenshot, so I have not transcribed an exact unit total that is not visible. **Planned audience step:** group one selected release by reported city and service year, then sum eligible reported low-income units alongside project and unit-coverage counts. A group with no eligible unit records will remain unavailable rather than being displayed as zero. This field is public project-level information; the intended output is aggregate, and source rows and credentials stay out of Git.

## 3. Run and interpret two acceptance checks

[04_acceptance.sql](../sql/04_acceptance.sql) evaluates the implemented fact and dimension relationships. The final result grid contains two acceptance rows and a `field_trace` JSON column with the compact measure-trace evidence. The trace is repeated on both rows; I only need to record it once. The checks do not create a persistent Serving object.

| Risk and affected result | Check code | Expected result and why | Observed result | Interpretation or action |
| --- | --- | --- | --- | --- |
| A repeated fact key, unmatched dimension key, or duplicate dimension row inflates or loses project records | [SQL 04, Check 1](../sql/04_acceptance.sql) | Minnesota Raw = Curated = joined row count = joined project-count sum; all key, relationship, and count-rule violations zero. Expected pinned-input count: 1,144 | **PASS**. Raw records: 1,144; Curated records: 1,144; records after joins: 1,144; joined project-count sum: 1,144 | The implemented joins preserved the project grain. The passing condition detected no missing/repeated keys, unmatched relationships, or project-count-rule violations |
| Invalid units, a wrong city assignment, or an incorrect year mapping changes the meaning of city/year comparisons | [SQL 04, Check 2](../sql/04_acceptance.sql) | Zero eligibility, measure, city, or year mapping errors. Independently calculated Raw and Curated eligible-record counts and unit sums must agree for the same 1987–2024 cohort | **PASS**. The displayed metrics show zero missing/unexpected IDs, eligibility-flag errors, unit-measure errors, service-year mapping errors, and city mapping errors. The passing condition also requires Raw/Curated count and unit-sum equality | The implemented year and unit rules support the intended reporting cohort. Invalid units remain outside both unit measures, while their project records remain available for project counts and reconciliation |

**Acceptance run time:** 2026-11-11 22:18:10.049263 UTC, shown on both result rows. **Material unresolved data issue:** None detected by these two implemented checks. Their scope is limited to the key, relationship, mapping, eligibility, and reconciliation conditions in SQL 04.

These checks concern reported project records and their analytical measures. They cannot establish unique physical housing across financing rounds, current affordability, vacancies, or unmet housing need.

## 4. Make the run reproducible and record the next step

The prerequisites are approved course resources, access to the named source and dataset, the verified original archive/CSV, and resolution of applicable source/P1 conditions. I use GoogleSQL and the US job location throughout.

| Order | Step and code | What it changes | Result I retain before continuing |
| --- | --- | --- | --- |
| 1 | Confirm the input file and archive checksum; record source/P1 conditions above | Documentation only | Exact archive/workbook/sheet, actual checksum, and acquisition date if known |
| 2 | Reuse Raw and run [02_ingest.sql](../sql/02_ingest.sql) | Active code reads Raw and makes only a temporary schema-check table. The separate optional recovery block replaces Raw if deliberately enabled | `P2_RAW_VERIFICATION` counts, schema result, and UTC time. Stop if the schema or expected input differs |
| 3 | Verify the recorded input and prefilled checksum in [03_curate.sql](../sql/03_curate.sql), then run the whole script; `v_source_confirmed = TRUE` records the declaration used for this build | Creates absent Curated tables; inserts missing city/year/release members; replaces facts only for the selected release within a transaction; updates that release's last-build time | `P2_CURATED_BUILD` counts, release key, and build time. Stop on a failed assertion or job |
| 4 | Run [04_acceptance.sql](../sql/04_acceptance.sql) | Reads permanent objects and creates temporary check tables | Both acceptance rows, their metrics, and the `field_trace` values; resolve REVIEW results and save the recheck |
| 5 | Run [05_serve.sql](../sql/05_serve.sql) | Creates/replaces the city/year Serving view for the pinned release | The city ranking preview; this is reported activity, not unique physical homes |
| 6 | Run [06_serving_check.sql](../sql/06_serving_check.sql) | Reads Raw and Serving; makes only temporary check tables | Expected and observed values and all six PASS/REVIEW results |
| 7 | Run [07_p3_demonstration.sql](../sql/07_p3_demonstration.sql) as one whole script | Reruns the full saved P2 path on production; creates test copies and routines in HUD_LIHTC_P3_TEST; changes and restores one test value | Final compact result grid, plus p3_runs, p3_checks, and p3_stage_results in the test dataset |
| 8 | Save the actual P3 results in this same note and commit | Repository files only | This note now contains the observed results; retain the commit URL with the linked code | 

Each script must run as a whole because its temporary tables and variables are used by later statements. `04_acceptance.sql` selects the only registered release for this input URI; if more than one exists later, I must set an explicit release key. These P2 result summaries have been retained alongside the later tests. Earlier Curated releases are retained. The P3 sections below now provide the observed same-input, changed-input, and restoration evidence; repeatable code alone would not establish those results.

**Run-instruction check.** The recorded sequence is SQL 02 → SQL 03 → SQL 04. The result timestamps follow that order, and each named result set is recorded above. SQL 02 reused Raw, SQL 03 built the release-specific Curated facts and dimensions, and SQL 04 returned the two acceptance results. The saved configuration includes the reported archive checksum and the source-confirmation flag used for the successful build. The earlier local parsing and fictional-case checks were preparation; my BigQuery screenshots provide the actual P2 execution evidence.

**Main limitation.** A HUD project record does not reliably distinguish unique physical units across repeated financing. My city comparisons will describe reported activity, with unit eligibility and coverage visible.

**P3 execution now completed.** The P3 sections below record the six independent check results and 31 final demonstration results. No correction was needed after these PASS results.

**AI/tool accountability.** I used ChatGPT to help adapt the P1 design into SQL, organize this note, and review the rules.


## P3 Part 1. Build a Serving output

**User and question.** My intended user is a Minnesota Housing program analyst reviewing historical LIHTC activity. The main question is which reported Minnesota cities have the most project records and reported low-income units for projects placed in service from 1987 through 2024.

**Serving output:** `lucky-seis-732.HUD_LIHTC.serving_city_year_activity`, defined in [SQL 05](../sql/05_serve.sql). One row represents one selected source release, one reported Minnesota city, and one valid service year. The key is `(release_key, city_key, service_year)`. SQL 05 also rolls these rows up by city and ranks cities by project records and reported low-income units to answer the primary question.

The view joins the accepted fact to the city and service-year dimensions and selects the pinned P2 release. A view suits this small output because it reflects Curated without maintaining a separately refreshed summary table. Build timestamps are outside its audience fields, so a changed `dim_release.last_built_at` does not create a false difference in Serving.

The implemented output reconciles to **1,143 reported project records**, **1,141 unit-eligible records**, **2 unit-excluded records**, **65,326 reported low-income units**, and **70,794 reported total units**. The two unit-excluded records still contribute to project counts. The one unknown/outside-year record remains in the 1,144-row Curated fact and is outside Serving's 1987–2024 window.

These are reported project-activity measures. Repeated financing can involve the same physical housing, so the sums do not establish unique new homes, current affordable housing stock, vacancies, or current housing need.

## P3 Part 2. Check one number and extend the field trace

[SQL 06](../sql/06_serving_check.sql) independently calculates expected values from Raw. It parses `yr_pis`, `n_units`, and `li_units`, applies the same stated Minnesota/year/eligibility policy, and groups by reported city and service year. It does not use Curated's eligibility flag to calculate its expectations.

My important number is Serving `reported_low_income_units`. The independently calculated Raw total and Serving total were both **65,326**. The additional project, coverage, total-unit, and group checks also passed:

| Check | Expected from Raw | Observed in Serving | Result |
| --- | ---: | ---: | --- |
| Reported low-income units | 65,326 | 65,326 | PASS |
| Reported project records | 1,143 | 1,143 | PASS |
| Reported total units | 70,794 | 70,794 | PASS |
| Unit-eligible records | 1,141 | 1,141 | PASS |
| Unit-excluded records | 2 | 2 | PASS |
| City/year group mismatches | 0 | 0 | PASS |

The same six baseline values appeared in the production-baseline portion of SQL 07's final grid. I have recorded them once here rather than repeating that table.

The comparison checks that the reporting scope, field rules, and aggregation reached Serving correctly. Checking each city/year group also protects against offsetting errors that could leave a statewide sum unchanged. No unexpected difference was found, so no correction was needed. Passing these checks does not independently verify the accuracy of HUD's source reports.

**Field trace through Serving:**

| Step | Field or implemented rule |
| --- | --- |
| Source and Raw | Workbook `li_units` is retained in `projects.li_units` as STRING |
| Parse | `SAFE_CAST(NULLIF(TRIM(li_units), '') AS NUMERIC)` |
| Eligibility | Parsed total units must be positive; parsed low-income units must be nonnegative and no greater than total units |
| Curated | Eligible values populate `fact_project_activity.reported_low_income_units`; both unit measures are NULL for ineligible records |
| Serving | `SUM(f.reported_low_income_units) AS reported_low_income_units`, grouped by release/city/year |
| Observed reconciliation | Raw expectation 65,326 = Serving observation 65,326 |

A genuine eligible zero remains zero. A group with no eligible unit records keeps a NULL unit sum rather than being displayed as zero. Project counting uses `SUM(f.project_record_count)` separately from unit eligibility.

## P3 Part 3. Rerun, change one number, and trace it

### Full same-input rerun

[SQL 07](../sql/07_p3_demonstration.sql) reused the P2 verification, curation, and acceptance path together with the new Serving and reconciliation steps. The helper established a production baseline, reran the full path with the same input, and compared the final Serving rows and values.

The observed number of differing row-value groups was **0**, matching the expectation of zero. This comparison checks full row values and duplicate multiplicities; it does not depend on row order. The original ingestion path reuses the already-loaded Raw input, so this full rerun includes its verification rather than an unnecessary CSV reload.

The helper's reused P2 rules remain unchanged. Its orchestration adjustments are reusable temporary tables, an explicit release selection for acceptance, rollback/rethrow around the existing curation transaction, and test-specific destinations and provenance labels.

### Change in the test input

I used `lucky-seis-732.HUD_LIHTC_P3_TEST.projects` as the test input. Downstream test SQL reads that copy and writes its own dimensions, fact, and Serving view in the same test dataset. The original Raw table was not updated.

The selected source `li_units` value was **24**. I used `UPDATE` to reduce it to **23**, then reran the downstream test path without reloading the input copy. The chosen record had a valid service year and at least one eligible low-income unit, so decreasing the value by one preserved eligibility.

Exactly **one Curated fact row** and **one Serving city/year row** changed. The fact value fell from 24 to 23. The affected city/year sum fell from 100 to 99, and the statewide reported low-income-unit sum fell from 65,326 to 65,325. The statewide project count remained 1,143.

The selected record and its city/year identity are retained by run in the cloud control and stage-result tables. This note records the compact measure trace rather than copying the source record.

### Restore the original value

I used `UPDATE` to restore the original source STRING, then reran the same downstream steps. The source and fact values returned to 24, the city/year sum returned to 100, and the statewide unit sum returned to 65,326.

| Measure | Test baseline | Changed input | Restored input |
| --- | ---: | ---: | ---: |
| Source `li_units` | 24 | 23 | 24 |
| Curated `reported_low_income_units` for the selected fact | 24 | 23 | 24 |
| Serving `reported_low_income_units` for the affected city/year | 100 | 99 | 100 |
| Statewide `reported_low_income_units` | 65,326 | 65,325 | 65,326 |
| Statewide `reported_project_records` | 1,143 | 1,143 | 1,143 |

Each of the 15 before/changed/restored values above matched its expected value and returned PASS in the final grid. This demonstrates how the source field affects the fact and the audience aggregate while leaving project counting intact.

The comparisons below also matched their expectations:

| Comparison | Expected | Observed | Result |
| --- | ---: | ---: | --- |
| Same-input Serving differences | 0 | 0 | PASS |
| Test baseline versus production Serving differences | 0 | 0 | PASS |
| Changed Curated fact rows | 1 | 1 | PASS |
| Changed Serving city/year rows | 1 | 1 | PASS |
| Restored input differences | 0 | 0 | PASS |
| Restored fact differences | 0 | 0 | PASS |
| Restored Serving differences | 0 | 0 | PASS |
| Original production Raw differences after the test | 0 | 0 | PASS |
| Production selected-release fact differences after the test | 0 | 0 | PASS |
| Production Serving differences after the test | 0 | 0 | PASS |

The six baseline results in Part 2, the 15 trace values, and these ten comparisons account for all **31 PASS results** in SQL 07's final grid. Restoring the input reproduced the baseline fact and Serving values. The test phase left production Raw, the selected-release fact, and Serving values unchanged.

This was a synthetic one-value processing test in an isolated copy. It was not a newly verified HUD release, a real-world unit change, or a completed release-history demonstration. The seed release key remains identifiable within that separate test scope.

### Reproducibility and saved evidence

The run order in Section 4 now includes [SQL 05](../sql/05_serve.sql), [SQL 06](../sql/06_serving_check.sql), and [SQL 07](../sql/07_p3_demonstration.sql). SQL 07 contains the source-copy step, test `UPDATE`, downstream reruns, restoration `UPDATE`, and exact comparisons.

The helper preserved the following cloud audit records:

| Object in `lucky-seis-732.HUD_LIHTC_P3_TEST` | Evidence retained |
| --- | --- |
| `p3_runs` | Run ID, actual start/end times, run state, and error field |
| `p3_checks` | Expected and observed check values by run and stage |
| `p3_stage_results` | Source, Curated, city/year, and statewide values before, during, and after the test |
| `p3_test_cases` | Selected source ID, affected city/year, and the exact original value needed for restoration |

The pasted grids supplied the observed values transcribed above. They did not include job IDs or execution timestamps.

This read-only query retrieves the most recent run's complete checks without repeating the test:

```sql
SELECT stage, check_name, expected, observed, result
FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_checks`
WHERE run_id = (
  SELECT run_id
  FROM `lucky-seis-732.HUD_LIHTC_P3_TEST.p3_runs`
  ORDER BY started_at DESC
  LIMIT 1
)
ORDER BY stage, check_name;
```

If reproducing the work, run one helper at a time because its working snapshots use fixed names. A later run replaces those snapshots and appends a new run's compact audit records. Source rows, copied test tables, and credentials remain outside Git.

**P3 AI/tool accountability.** I used ChatGPT to extend my saved P2 code and organize the explanation. I ran the scripts in my BigQuery project.

**Outcome.** The Serving measures reconcile with an independent Raw calculation, the full same-input rerun reproduces Serving, the one-value test changes the expected fact and aggregate values, and restoration reproduces the baseline. No correction or SQL change was needed after the recorded PASS results.
