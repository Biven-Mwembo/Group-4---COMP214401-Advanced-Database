-- ============================================================================
-- COMP214 - Online Bookstore | Rubric #4: B-TREE + VECTOR (HNSW) INDEXES
-- File: COMP214_Create_Indexes.sql
-- ============================================================================
SET SERVEROUTPUT ON
SET LINESIZE 200
SET PAGESIZE 100

-- ----------------------------------------------------------------------------
--
--  idx_books_category_price   BOOKS(category_id, price)      catalogue browse + hybrid search filter
--                                                            ("Biography under $30")
--  idx_books_title_upper      BOOKS(UPPER(title))            case-insensitive title search
--                                                            (function-based B-tree)
--  idx_authors_name           AUTHORS(last_name, first_name) search by author
--  idx_book_authors_author    BOOK_AUTHORS(author_id)        author -> their books (PK leads with book_id)
--  idx_orders_customer_date   ORDERS(customer_id, order_date) customer order history / tracking
--  idx_orders_status          ORDERS(status_id)              staff: orders by status
--  idx_order_items_order      ORDER_ITEMS(order_id)          order details
--  idx_order_items_book       ORDER_ITEMS(book_id)           sales per book, inventory reports
--  idx_reviews_book           REVIEWS(book_id)               reviews for a book
--  idx_book_emb_book          BOOK_EMBEDDINGS(book_id)       join vector -> book in hybrid search
--  idx_review_emb_review      REVIEW_EMBEDDINGS(review_id)   join vector -> review
-- ----------------------------------------------------------------------------

PROMPT
PROMPT === B-TREE INDEXES ===
DECLARE
    PROCEDURE make_index (p_name IN VARCHAR2, p_ddl IN VARCHAR2) IS
    BEGIN
        EXECUTE IMMEDIATE p_ddl;
        DBMS_OUTPUT.PUT_LINE('Created  ' || p_name);
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLCODE = -955 THEN
                DBMS_OUTPUT.PUT_LINE('Exists   ' || p_name || ' (already created)');
            ELSIF SQLCODE = -1408 THEN
                DBMS_OUTPUT.PUT_LINE('Skipped  ' || p_name || ' (columns already indexed by a PK/UNIQUE constraint)');
            ELSE
                RAISE;
            END IF;
    END make_index;
BEGIN
    make_index('IDX_BOOKS_CATEGORY_PRICE',
        'CREATE INDEX idx_books_category_price ON books (category_id, price)');

    make_index('IDX_BOOKS_TITLE_UPPER',
        'CREATE INDEX idx_books_title_upper ON books (UPPER(title))');

    make_index('IDX_AUTHORS_NAME',
        'CREATE INDEX idx_authors_name ON authors (last_name, first_name)');

    make_index('IDX_BOOK_AUTHORS_AUTHOR',
        'CREATE INDEX idx_book_authors_author ON book_authors (author_id)');

    make_index('IDX_ORDERS_CUSTOMER_DATE',
        'CREATE INDEX idx_orders_customer_date ON orders (customer_id, order_date)');

    make_index('IDX_ORDERS_STATUS',
        'CREATE INDEX idx_orders_status ON orders (status_id)');

    make_index('IDX_ORDER_ITEMS_ORDER',
        'CREATE INDEX idx_order_items_order ON order_items (order_id)');

    make_index('IDX_ORDER_ITEMS_BOOK',
        'CREATE INDEX idx_order_items_book ON order_items (book_id)');

    make_index('IDX_REVIEWS_BOOK',
        'CREATE INDEX idx_reviews_book ON reviews (book_id)');

    make_index('IDX_BOOK_EMB_BOOK',
        'CREATE INDEX idx_book_emb_book ON book_embeddings (book_id)');

    make_index('IDX_REVIEW_EMB_REVIEW',
        'CREATE INDEX idx_review_emb_review ON review_embeddings (review_id)');
END;
/


-- ----------------------------------------------------------------------------
-- VECTOR (HNSW) INDEXES
-- HNSW = Hierarchical Navigable Small World: an in-memory graph that links
-- each vector to its nearest neighbours, so a similarity search walks the
-- graph instead of comparing the query against every row.
--
--  ORGANIZATION INMEMORY NEIGHBOR GRAPH  -> HNSW (built in the vector pool)
--  DISTANCE COSINE                       -> must match the metric used in the
--                                           hybrid search queries (rubric #5);
--                                           cosine is standard for MiniLM
--  WITH TARGET ACCURACY 95               -> approximate search aims to return
--                                           95% of the true nearest neighbours
--  NEIGHBORS / EFCONSTRUCTION            -> graph links per vector and build
--                                           effort (higher = better recall,
--                                           slower build, more memory)
-- ----------------------------------------------------------------------------
PROMPT
PROMPT === VECTOR (HNSW) INDEXES ===
DECLARE
    PROCEDURE make_vector_index (p_name IN VARCHAR2, p_ddl IN VARCHAR2) IS
    BEGIN
        EXECUTE IMMEDIATE p_ddl;
        DBMS_OUTPUT.PUT_LINE('Created  ' || p_name);
    EXCEPTION
        WHEN OTHERS THEN
            IF SQLCODE = -955 THEN
                DBMS_OUTPUT.PUT_LINE('Exists   ' || p_name || ' (already created)');
            ELSIF SQLCODE = -51962 THEN
                DBMS_OUTPUT.PUT_LINE('FAILED   ' || p_name ||
                    ' - vector memory pool is full or not configured (see note at end of file)');
            ELSE
                RAISE;
            END IF;
    END make_vector_index;
BEGIN
    make_vector_index('IDX_BOOK_EMB_HNSW',
        'CREATE VECTOR INDEX idx_book_emb_hnsw
           ON book_embeddings (embedding_vector)
           ORGANIZATION INMEMORY NEIGHBOR GRAPH
           DISTANCE COSINE
           WITH TARGET ACCURACY 95
           PARAMETERS (TYPE HNSW, NEIGHBORS 32, EFCONSTRUCTION 200)');

    make_vector_index('IDX_REVIEW_EMB_HNSW',
        'CREATE VECTOR INDEX idx_review_emb_hnsw
           ON review_embeddings (embedding_vector)
           ORGANIZATION INMEMORY NEIGHBOR GRAPH
           DISTANCE COSINE
           WITH TARGET ACCURACY 95
           PARAMETERS (TYPE HNSW, NEIGHBORS 32, EFCONSTRUCTION 200)');
END;
/

