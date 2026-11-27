-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- CONSOLIDATED ORACLE TABLE CREATION SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-27
-- ============================================================================
-- PURPOSE: Runs the 7 scripts automatically in correct order to create the
--        database.
-- NOTE: Execute while connected as the intended schema owner, preferably on an
--       empty project schema. Running again without dropping tables will error.
-- ============================================================================
SET ECHO ON
SET FEEDBACK ON
SET SERVEROUTPUT ON SIZE UNLIMITED
SET TIMING ON

SPOOL COMP214_Final_Execution.log

@@1_COMP214_Create_Tables_v5.1.sql
@@2_COMP214_Master_Seed_v5.1.sql
@@3_COMP214_Create_Indexes_v5.1.sql
@@4_COMP214_Create_Triggers_v5.1.sql
@@5_COMP214_Populate_Embeddings_v5.1.sql
@@6_COMP214_Create_Vector_Indexes_v5.1.sql
@@7_COMP214_Packages_v5.1.sql

-- Verify final database objects
SELECT OBJECT_TYPE, STATUS, COUNT(*) AS OBJECT_COUNT
FROM USER_OBJECTS
WHERE OBJECT_TYPE IN (
    'TABLE', 'SEQUENCE', 'INDEX',
    'TRIGGER', 'PACKAGE', 'PACKAGE BODY'
)
GROUP BY OBJECT_TYPE, STATUS
ORDER BY OBJECT_TYPE, STATUS;

SPOOL OFF