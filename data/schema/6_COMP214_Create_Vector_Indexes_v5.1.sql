-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- VECTOR INDEXES CREATION SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-17
-- ============================================================================
-- COMP214 Online Bookstore - HNSW vector indexes, Oracle Database 23ai+
-- Execute separately AFTER actual 384-dimensional FLOAT32 embeddings are populated.
-- Requires Oracle AI Vector Search HNSW availability and sufficient vector-memory capacity.
-- Keep metric COSINE consistent with semantic search queries.
-- Do not run twice unless existing indexes are dropped.

CREATE VECTOR INDEX idx_book_embeddings_hnsw
ON book_embeddings (embedding_vector)
ORGANIZATION INMEMORY NEIGHBOR GRAPH
DISTANCE COSINE
WITH TARGET ACCURACY 90;

CREATE VECTOR INDEX idx_review_embeddings_hnsw
ON review_embeddings (embedding_vector)
ORGANIZATION INMEMORY NEIGHBOR GRAPH
DISTANCE COSINE
WITH TARGET ACCURACY 90;

SELECT index_name, table_name, index_type, status
FROM user_indexes
WHERE index_name IN ('IDX_BOOK_EMBEDDINGS_HNSW', 'IDX_REVIEW_EMBEDDINGS_HNSW')
ORDER BY table_name;

-- END OF HNSW VECTOR INDEXES CREATION SCRIPT.