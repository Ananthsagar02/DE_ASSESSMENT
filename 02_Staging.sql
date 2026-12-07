-- 2. Staging Load with Derived Columns (Age & Stale_Member)

INSERT INTO SKYPOINTS_DB.STAGING.STG_MEMBERS
WITH parsed_raw AS (
    SELECT
        -- Normalize leading pipe if missing (e.g., 'D|Nora...' vs '|D|Elena...')
        SPLIT(LTRIM(TRIM(RAW_LINE), '|'), '|') AS cols,
        SOURCE_FILE_NAME,
        INGESTED_AT
    FROM SKYPOINTS_DB.RAW.RAW_MEMBER_FILES
    WHERE TRIM(RAW_LINE) <> ''
      AND UPPER(TRIM(SPLIT_PART(LTRIM(TRIM(RAW_LINE), '|'), '|', 1))) = 'D' -- Detail records only
),
typed AS (
    SELECT
        TRIM(cols[1]::VARCHAR)                                      AS NAME,
        TRIM(cols[2]::VARCHAR)                                      AS MEM_ID,
        TRY_TO_DATE(TRIM(cols[3]::VARCHAR), 'YYYYMMDD')             AS ENROLL_DT,
        TRY_TO_DATE(TRIM(cols[4]::VARCHAR), 'YYYYMMDD')             AS FLIGHT_DT,
        TRIM(cols[5]::VARCHAR)                                      AS TIER,
        TRIM(cols[6]::VARCHAR)                                      AS AGENT_NAME,
        TRIM(cols[7]::VARCHAR)                                      AS STATE,
        UPPER(TRIM(cols[8]::VARCHAR))                               AS COUNTRY,
        TRY_TO_DATE(LPAD(TRIM(cols[9]::VARCHAR), 8, '0'), 'DDMMYYYY') AS DOB,
        UPPER(TRIM(cols[10]::VARCHAR))                              AS FLAG,
        -- Extract YYYYMMDD from filename if available, else current date
        COALESCE(TRY_TO_DATE(REGEXP_SUBSTR(SOURCE_FILE_NAME, '\\d{8}'), 'YYYYMMDD'), CURRENT_DATE()) AS SOURCE_FILE_DATE,
        INGESTED_AT
    FROM parsed_raw
    WHERE ARRAY_SIZE(cols) = 11 -- Basic structural guard
)
SELECT
    NAME,
    MEM_ID,
    ENROLL_DT,
    FLIGHT_DT,
    TIER,
    AGENT_NAME,
    STATE,
    COUNTRY,
    DOB,
    FLAG,
    -- Derived Column 1: Exact Age in years
    FLOOR(DATEDIFF('day', DOB, CURRENT_DATE()) / 365.25)            AS AGE,
    -- Derived Column 2: Stale_Member flag (> 90 days since last flight)
    CASE
        WHEN FLIGHT_DT IS NULL OR DATEDIFF('day', FLIGHT_DT, CURRENT_DATE()) > 90 THEN TRUE
        ELSE FALSE
    END                                                             AS STALE_MEMBER,
    SOURCE_FILE_DATE,
    INGESTED_AT
FROM typed
WHERE NAME IS NOT NULL
  AND MEM_ID IS NOT NULL
  AND ENROLL_DT IS NOT NULL
  AND COUNTRY IS NOT NULL;
