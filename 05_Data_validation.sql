-- 1. Mandatory Field Checks (Flat File & JSON)

-- Flat File: Quarantine rows missing mandatory fields
INSERT INTO SKYPOINTS_DB.RAW.MEMBER_REJECTS (RAW_LINE, SOURCE_FILE_NAME, REJECT_REASONS)
WITH parsed AS (
    SELECT
        RAW_LINE,
        SOURCE_FILE_NAME,
        SPLIT(LTRIM(TRIM(RAW_LINE), '|'), '|') AS cols
    FROM SKYPOINTS_DB.RAW.RAW_MEMBER_FILES
    WHERE TRIM(REPLACE(RAW_LINE, '|', '')) <> ''
      AND UPPER(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 1))) = 'D'
)
SELECT
    RAW_LINE,
    SOURCE_FILE_NAME,
    ARRAY_COMPACT(ARRAY_CONSTRUCT(
        IFF(NULLIF(TRIM(cols[1]::VARCHAR), '') IS NULL, 'MISSING_MEMBER_NAME', NULL),
        IFF(NULLIF(TRIM(cols[2]::VARCHAR), '') IS NULL, 'MISSING_MEMBER_ID', NULL),
        IFF(NULLIF(TRIM(cols[3]::VARCHAR), '') IS NULL, 'MISSING_ENROLLMENT_DATE', NULL),
        IFF(NULLIF(TRIM(cols[8]::VARCHAR), '') IS NULL, 'MISSING_COUNTRY', NULL)
    )) AS REJECT_REASONS
FROM parsed
WHERE ARRAY_SIZE(REJECT_REASONS) > 0;

-- JSON Feed: Flag records missing mandatory fields
SELECT
    j.SOURCE_FILE_NAME,
    j.RAW_PAYLOAD:"member id"::VARCHAR AS MEMBER_ID,
    r.value:txn_id::VARCHAR            AS TXN_ID,
    ARRAY_COMPACT(ARRAY_CONSTRUCT(
        IFF(NULLIF(TRIM(j.RAW_PAYLOAD:"member id"::VARCHAR), '') IS NULL, 'MISSING_MEMBER_ID', NULL),
        IFF(NULLIF(TRIM(j.RAW_PAYLOAD:feed_date::VARCHAR), '') IS NULL,   'MISSING_FEED_DATE', NULL),
        IFF(NULLIF(TRIM(r.value:txn_id::VARCHAR), '') IS NULL,            'MISSING_TXN_ID', NULL),
        IFF(r.value:miles_redeemed IS NULL OR r.value:miles_redeemed::NUMBER <= 0, 'INVALID_MILES', NULL)
    )) AS REJECT_REASONS
FROM SKYPOINTS_DB.RAW.RAW_REDEMPTION_JSON j,
     LATERAL FLATTEN(input => j.RAW_PAYLOAD:redemptions, outer => TRUE) r
WHERE ARRAY_SIZE(REJECT_REASONS) > 0;

-- 2. Key-Column Uniqueness Checks

-- A. Duplicate Member IDs within the same daily staging batch
SELECT MEM_ID, SOURCE_FILE_DATE, COUNT(*) AS dup_count
FROM SKYPOINTS_DB.STAGING.STG_MEMBERS
GROUP BY MEM_ID, SOURCE_FILE_DATE
HAVING COUNT(*) > 1;

-- B. Duplicate Member IDs across country tables (catches failed country-move deletes)
SELECT MEM_ID, COUNT(DISTINCT COUNTRY) AS country_count, ARRAY_AGG(COUNTRY) AS countries
FROM SKYPOINTS_DB.CURATED.VW_ALL_MEMBERS
GROUP BY MEM_ID
HAVING COUNT(*) > 1;

-- C. Duplicate Transaction IDs in the flattened redemption table
SELECT TXN_ID, COUNT(*) AS dup_count
FROM SKYPOINTS_DB.CURATED.FACT_REDEMPTIONS
GROUP BY TXN_ID
HAVING COUNT(*) > 1;


-- =============================================================================
-- 3. KEY-COLUMN UNIQUENESS CHECKS
-- =============================================================================
-- Note: Spec erroneously marks Member_Name as Key (Y) and Member_Id as (N).
--       Uniqueness MUST be enforced on MEM_ID (members) and TXN_ID (redemptions).

-- 3A. Intra-Batch Duplicate MEM_IDs in Staging (prevents nondeterministic MERGE)
SELECT
    'STG_INTRA_BATCH_DUPLICATE_MEM_ID' AS CHECK_NAME,
    MEM_ID,
    SOURCE_FILE_DATE,
    COUNT(*) AS RECORD_COUNT
FROM SKYPOINTS_DB.STAGING.STG_MEMBERS
GROUP BY MEM_ID, SOURCE_FILE_DATE
HAVING COUNT(*) > 1;

-- 3B. Cross-Country Duplicate MEM_IDs in Curated (verifies country-move deletes)
SELECT
    'CURATED_CROSS_COUNTRY_DUPLICATE_MEM_ID' AS CHECK_NAME,
    MEM_ID,
    COUNT(*)                AS TOTAL_RECORDS,
    COUNT(DISTINCT COUNTRY) AS DISTINCT_COUNTRIES,
    ARRAY_AGG(COUNTRY)      AS COUNTRIES_FOUND
FROM SKYPOINTS_DB.CURATED.VW_ALL_MEMBERS
GROUP BY MEM_ID
HAVING COUNT(*) > 1;

-- 3C. Duplicate Transaction IDs in Flattened Redemptions
SELECT
    'CURATED_DUPLICATE_TXN_ID' AS CHECK_NAME,
    TXN_ID,
    COUNT(*) AS RECORD_COUNT
FROM SKYPOINTS_DB.CURATED.FACT_REDEMPTIONS
GROUP BY TXN_ID
HAVING COUNT(*) > 1;

-- 3. Checks for Sample Data Issues

-- Combined Sample-Data Quality Check (Format, Domain & Chronology)
SELECT
    RAW_LINE,
    ARRAY_COMPACT(ARRAY_CONSTRUCT(
        IFF(ARRAY_SIZE(cols) <> 11, 'ERR_COLUMN_COUNT_MISMATCH', NULL),
        IFF(TRY_TO_DATE(TRIM(cols[3]::VARCHAR), 'YYYYMMDD') IS NULL, 'ERR_BAD_ENROLL_DATE', NULL),
        IFF(NULLIF(TRIM(cols[4]::VARCHAR), '') IS NOT NULL
            AND TRY_TO_DATE(TRIM(cols[4]::VARCHAR), 'YYYYMMDD') IS NULL, 'ERR_BAD_FLIGHT_DATE', NULL),
        IFF(TRY_TO_DATE(TRIM(cols[4]::VARCHAR), 'YYYYMMDD') < TRY_TO_DATE(TRIM(cols[3]::VARCHAR), 'YYYYMMDD'),
            'ERR_FLIGHT_BEFORE_ENROLL', NULL),
        IFF(NULLIF(TRIM(cols[9]::VARCHAR), '') IS NOT NULL
            AND TRY_TO_DATE(LPAD(TRIM(cols[9]::VARCHAR), 8, '0'), 'DDMMYYYY') IS NULL, 'ERR_BAD_DOB', NULL),
        IFF(TRY_TO_DATE(LPAD(TRIM(cols[9]::VARCHAR), 8, '0'), 'DDMMYYYY') > CURRENT_DATE(),
            'ERR_FUTURE_DOB', NULL),
        IFF(UPPER(TRIM(cols[5]::VARCHAR)) NOT IN ('SLV', 'GLD', 'PLT', 'BRZ'), 'ERR_INVALID_TIER', NULL),
        IFF(UPPER(TRIM(cols[10]::VARCHAR)) NOT IN ('A', 'I'), 'ERR_INVALID_FLAG', NULL)
    )) AS QUALITY_ERRORS
FROM (
    SELECT RAW_LINE, SPLIT(LTRIM(TRIM(RAW_LINE), '|'), '|') AS cols
    FROM SKYPOINTS_DB.RAW.RAW_MEMBER_FILES
    WHERE TRIM(REPLACE(RAW_LINE, '|', '')) <> ''
      AND UPPER(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 1))) = 'D'
)
WHERE ARRAY_SIZE(QUALITY_ERRORS) > 0;

-- Raw-to-Staging Reconciliation (Catches silent drops like Agent_Name)
SELECT
    (SELECT COUNT(*) FROM SKYPOINTS_DB.RAW.RAW_MEMBER_FILES
     WHERE UPPER(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 1))) = 'D') AS raw_rows,
    (SELECT COUNT(*) FROM SKYPOINTS_DB.STAGING.STG_MEMBERS)                   AS staged_rows,
    (SELECT COUNT(*) FROM SKYPOINTS_DB.RAW.MEMBER_REJECTS)                    AS rejected_rows,
    (SELECT COUNT_IF(AGENT_NAME IS NOT NULL) FROM SKYPOINTS_DB.STAGING.STG_MEMBERS) AS staged_agents_populated;


-- =============================================================================
-- 5. RAW-TO-STAGING RECONCILIATION & SILENT-DROP ANOMALY CHECK
-- =============================================================================
-- Catches silent ETL bugs such as Agent_Name ('Sam') being populated in Raw
-- but dropped to blank for 4 of 5 rows in the sample Staging table.
WITH raw_stats AS (
    SELECT
        COUNT(*) AS RAW_DETAIL_ROWS,
        COUNT_IF(NULLIF(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 7)), '') IS NOT NULL) AS RAW_AGENT_POPULATED
    FROM SKYPOINTS_DB.RAW.RAW_MEMBER_FILES
    WHERE TRIM(REPLACE(RAW_LINE, '|', '')) <> ''
      AND UPPER(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 1))) = 'D'
),
stg_stats AS (
    SELECT
        COUNT(*) AS STG_ROWS,
        COUNT_IF(AGENT_NAME IS NOT NULL) AS STG_AGENT_POPULATED
    FROM SKYPOINTS_DB.STAGING.STG_MEMBERS
),
rej_stats AS (
    SELECT COUNT(*) AS REJ_ROWS
    FROM SKYPOINTS_DB.RAW.MEMBER_REJECTS
)
SELECT
    r.RAW_DETAIL_ROWS,
    s.STG_ROWS,
    j.REJ_ROWS,
    (r.RAW_DETAIL_ROWS = s.STG_ROWS + j.REJ_ROWS) AS IS_ROW_COUNT_BALANCED,
    r.RAW_AGENT_POPULATED,
    s.STG_AGENT_POPULATED,
    ROUND(100.0 * s.STG_AGENT_POPULATED / NULLIF(r.RAW_AGENT_POPULATED, 0), 2) AS AGENT_NAME_RETENTION_PCT,
    IFF(
        ROUND(100.0 * s.STG_AGENT_POPULATED / NULLIF(r.RAW_AGENT_POPULATED, 0), 2) < 95.0,
        'FAIL_AGENT_NAME_SILENT_DROP',
        'PASS'
    ) AS AGENT_ANOMALY_STATUS
FROM raw_stats r
CROSS JOIN stg_stats s
CROSS JOIN rej_stats j;



