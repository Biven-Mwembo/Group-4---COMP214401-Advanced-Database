-- ============================================================================
-- COMP214 - Online Bookstore | Rubric #5: HYBRID SEARCH (simple version)
-- File: COMP214_Hybrid_Search_Simple.sql
-- ============================================================================
SET DEFINE OFF
SET LINESIZE 200
SET PAGESIZE 100
COLUMN title         FORMAT A45
COLUMN category_name FORMAT A20
COLUMN distance      FORMAT 0.0000
COLUMN review_start  FORMAT A50


PROMPT
PROMPT === S1: meaning only (no filter) - baseline for comparison ===
SELECT b.title,
       b.price,
       VECTOR_DISTANCE(be.embedding_vector,
             VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'inspiring stories about overcoming adversity' AS data),
             COSINE) AS distance
FROM books b
JOIN book_embeddings be ON be.book_id = b.book_id
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;


PROMPT
PROMPT === S2: meaning + price under $20 ===
SELECT b.title,
       b.price,
       VECTOR_DISTANCE(be.embedding_vector,
             VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'inspiring stories about overcoming adversity' AS data),
             COSINE) AS distance
FROM books b
JOIN book_embeddings be ON be.book_id = b.book_id
WHERE b.price < 20
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;


PROMPT
PROMPT === S3: meaning + one category ===
-- Change 'Fiction' to a category that exists:
--   SELECT category_name FROM categories ORDER BY 1;
SELECT b.title,
       c.category_name,
       b.price,
       VECTOR_DISTANCE(be.embedding_vector,
             VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'a mystery with a surprising twist' AS data),
             COSINE) AS distance
FROM books b
JOIN book_embeddings be ON be.book_id = b.book_id
JOIN categories c ON c.category_id = b.category_id
WHERE c.category_name = 'Mystery & Thriller'
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;


PROMPT
PROMPT === S4: meaning + in stock + published since 2010 ===
SELECT b.title,
       b.publish_year,
       b.stock_qty,
       VECTOR_DISTANCE(be.embedding_vector,
             VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'learning to lead a team' AS data),
             COSINE) AS distance
FROM books b
JOIN book_embeddings be ON be.book_id = b.book_id
WHERE b.stock_qty > 0
AND b.publish_year >= 2010
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;


PROMPT
PROMPT === S5: search REVIEWS by meaning + only 5-star reviews ===
SELECT b.title,
       r.rating,
       DBMS_LOB.SUBSTR(r.review_text, 80, 1) AS review_start,
       VECTOR_DISTANCE(re.embedding_vector,
             VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'could not put it down' AS data),
             COSINE) AS distance
FROM reviews r
JOIN review_embeddings re ON re.review_id = r.review_id
JOIN books b ON b.book_id = r.book_id
WHERE r.rating = 5
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;

PROMPT
PROMPT === S6: recommend books to a customer based on others' reviews ===
SELECT 
    b.title,
    r.rating,
    DBMS_LOB.SUBSTR(r.review_text, 100, 1) AS review_start,
    ROUND(
        VECTOR_DISTANCE(re.embedding_vector,
            VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING 'romantic and sad' AS data),
            COSINE),
        4) AS distance
FROM reviews r
JOIN review_embeddings re ON re.review_id = r.review_id
JOIN books b on b.book_id = r.book_id
WHERE r.customer_id <> 1
AND r.rating >= 4
AND r.book_id NOT IN 
    (SELECT oi.book_id
        FROM order_items oi
        JOIN orders o ON o.order_id = oi.order_id
        WHERE o.customer_id = 1)
ORDER BY distance
FETCH APPROX FIRST 5 ROWS ONLY;
    
