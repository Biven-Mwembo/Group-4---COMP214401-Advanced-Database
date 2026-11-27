-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- POPULATE BOOK AND REVIEW EMBEDDINGS SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-17
-- ============================================================================
-- Run in Oracle SQL Developer using F5 (Run Script), connected as the schema
-- owner, after the 14-table DDL and master seed have been loaded.
--
-- Prerequisites:
--   * In-database ONNX embedding model: ALL_MINILM_L12_V2, accessible here.
--   * 384-dimensional output compatible with VECTOR(384, FLOAT32).
--   * Tables: BOOKS, REVIEWS, BOOK_EMBEDDINGS, REVIEW_EMBEDDINGS.
--   * Sequences: SEQ_BOOK_EMBEDDING_ID, SEQ_REVIEW_EMBEDDING_ID.
--
-- Idempotent: existing embedding rows are refreshed; missing rows inserted.
-- All changes commit together; if either MERGE fails, the entire run rolls back.
-- For initial bulk load, build HNSW vector indexes *after* running this script.
--
-- IMPORTANT: Oracle's text embedding models have input length limits. We use
-- the first 2,000 characters of each CLOB. Long descriptions are truncated.
-- If your model is registered under a different SQL name/owner, edit both
-- VECTOR_EMBEDDING calls and the MODEL_NAME values accordingly.
-- ============================================================================

SET SERVEROUTPUT ON;

-- Check which schema you are using and whether you can see the model.
SELECT USER AS connected_user,
       SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA') AS current_schema
FROM dual;

SELECT owner, model_name
FROM all_mining_models
WHERE model_name = 'ALL_MINILM_L12_V2';

-- A simple one-off model test (uncomment to diagnose model permissions first):
-- SELECT VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'A touching novel about hope' AS DATA)
-- FROM dual;

DECLARE
    v_book_rows   PLS_INTEGER := 0;
    v_review_rows PLS_INTEGER := 0;
BEGIN
    -- Upsert one current book-description embedding per book.
    MERGE INTO book_embeddings dest
    USING (
        SELECT b.book_id,
               VECTOR_EMBEDDING(
                   ALL_MINILM_L12_V2
                   USING DBMS_LOB.SUBSTR(b.description, 2000, 1) AS DATA
               ) AS generated_vector
        FROM books b
        WHERE b.description IS NOT NULL
          AND DBMS_LOB.GETLENGTH(b.description) > 0
    ) src
    ON (dest.book_id = src.book_id)
    WHEN MATCHED THEN UPDATE SET
        dest.embedding_vector = src.generated_vector,
        dest.model_name       = 'ALL_MINILM_L12_V2',
        dest.updated_at       = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT (
        book_embedding_id, book_id, model_name, embedding_vector,
        created_at, updated_at
    ) VALUES (
        seq_book_embedding_id.NEXTVAL, src.book_id, 'ALL_MINILM_L12_V2',
        src.generated_vector, SYSTIMESTAMP, NULL
    );
    v_book_rows := SQL%ROWCOUNT;

    -- Upsert one current review-text embedding per review.
    MERGE INTO review_embeddings dest
    USING (
        SELECT r.review_id,
               VECTOR_EMBEDDING(
                   ALL_MINILM_L12_V2
                   USING DBMS_LOB.SUBSTR(r.review_text, 2000, 1) AS DATA
               ) AS generated_vector
        FROM reviews r
        WHERE r.review_text IS NOT NULL
          AND DBMS_LOB.GETLENGTH(r.review_text) > 0
    ) src
    ON (dest.review_id = src.review_id)
    WHEN MATCHED THEN UPDATE SET
        dest.embedding_vector = src.generated_vector,
        dest.model_name       = 'ALL_MINILM_L12_V2',
        dest.updated_at       = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT (
        review_embedding_id, review_id, model_name, embedding_vector,
        created_at, updated_at
    ) VALUES (
        seq_review_embedding_id.NEXTVAL, src.review_id, 'ALL_MINILM_L12_V2',
        src.generated_vector, SYSTIMESTAMP, NULL
    );
    v_review_rows := SQL%ROWCOUNT;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Book rows inserted/refreshed: ' || v_book_rows);
    DBMS_OUTPUT.PUT_LINE('Review rows inserted/refreshed: ' || v_review_rows);
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('Embedding generation failed; both merges rolled back.');
        DBMS_OUTPUT.PUT_LINE(SQLERRM);
        RAISE;
END;
/

-- Verification: on complete source data, expect 100 book and 150 review rows.
SELECT 'BOOK_EMBEDDINGS' AS source_table, COUNT(*) AS total,
       COUNT(embedding_vector) AS nonnull_vectors
FROM book_embeddings
UNION ALL
SELECT 'REVIEW_EMBEDDINGS', COUNT(*), COUNT(embedding_vector)
FROM review_embeddings;

-- Verify dimensions and model tags on stored vectors.
SELECT model_name, VECTOR_DIMS(embedding_vector) AS dimensions, COUNT(*) AS total
FROM book_embeddings
GROUP BY model_name, VECTOR_DIMS(embedding_vector);

SELECT model_name, VECTOR_DIMS(embedding_vector) AS dimensions, COUNT(*) AS total
FROM review_embeddings
GROUP BY model_name, VECTOR_DIMS(embedding_vector);

-- EMBEDDING_LOG is NOT modified here. If the team's operational process needs
-- per-record audit entries, add logging in the approved embedding procedure.
