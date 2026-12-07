-- 3. Country-Split Transformation ("Latest Record Wins" + Country Moves)

-- Snowflake Scripting Stored Procedure: Dynamic Country Routing + Move Handling
CREATE OR REPLACE PROCEDURE SKYPOINTS_DB.CURATED.SP_LOAD_COUNTRY_TABLES()
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
DECLARE
    v_country      VARCHAR;
    v_table_name   VARCHAR;
    c_countries CURSOR FOR
        SELECT DISTINCT COUNTRY FROM SKYPOINTS_DB.STAGING.STG_MEMBERS;
BEGIN
    -- 1. Deduplicate staging to Latest Record Wins per MEM_ID
    CREATE OR REPLACE TEMPORARY TABLE TMP_LATEST_MEMBERS AS
    SELECT *
    FROM SKYPOINTS_DB.STAGING.STG_MEMBERS
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY MEM_ID
        ORDER BY SOURCE_FILE_DATE DESC, INGESTED_AT DESC
    ) = 1;

    -- 2. Loop through countries present in the batch
    FOR rec IN c_countries DO
        v_country := rec.COUNTRY;
        v_table_name := 'SKYPOINTS_DB.CURATED.TABLE_' ||
                        CASE v_country
                            WHEN 'IND' THEN 'INDIA'
                            ELSE v_country
                        END;

        -- Auto-create table if a brand-new country appears in the feed
        EXECUTE IMMEDIATE 'CREATE TABLE IF NOT EXISTS ' || v_table_name ||
                          ' LIKE SKYPOINTS_DB.CURATED.TABLE_INDIA';

        -- A) Remove members who moved AWAY from this country in the latest batch
        EXECUTE IMMEDIATE '
            DELETE FROM ' || v_table_name || ' tgt
            USING TMP_LATEST_MEMBERS src
            WHERE tgt.MEM_ID = src.MEM_ID
              AND src.COUNTRY <> ''' || v_country || '''
        ';

        -- B) Upsert (MERGE) members whose latest country IS this country
        EXECUTE IMMEDIATE '
            MERGE INTO ' || v_table_name || ' tgt
            USING (SELECT * FROM TMP_LATEST_MEMBERS WHERE COUNTRY = ''' || v_country || ''') src
            ON tgt.MEM_ID = src.MEM_ID
            WHEN MATCHED THEN UPDATE SET
                tgt.NAME         = src.NAME,
                tgt.ENROLL_DT    = src.ENROLL_DT,
                tgt.FLIGHT_DT    = src.FLIGHT_DT,
                tgt.TIER         = src.TIER,
                tgt.AGENT_NAME   = src.AGENT_NAME,
                tgt.STATE        = src.STATE,
                tgt.COUNTRY      = src.COUNTRY,
                tgt.DOB          = src.DOB,
                tgt.FLAG         = src.FLAG,
                tgt.AGE          = src.AGE,
                tgt.STALE_MEMBER = src.STALE_MEMBER,
                tgt.UPDATED_AT   = CURRENT_TIMESTAMP()
            WHEN NOT MATCHED THEN INSERT (
                MEM_ID, NAME, ENROLL_DT, FLIGHT_DT, TIER, AGENT_NAME,
                STATE, COUNTRY, DOB, FLAG, AGE, STALE_MEMBER, UPDATED_AT
            ) VALUES (
                src.MEM_ID, src.NAME, src.ENROLL_DT, src.FLIGHT_DT, src.TIER, src.AGENT_NAME,
                src.STATE, src.COUNTRY, src.DOB, src.FLAG, src.AGE, src.STALE_MEMBER, CURRENT_TIMESTAMP()
            )
        ';
    END FOR;

    RETURN 'Country tables synced successfully.';
END;
$$;
