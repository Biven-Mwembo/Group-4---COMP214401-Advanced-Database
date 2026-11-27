-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- B-Tree INDEXES CREATION SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-17
-- ============================================================================
-- Run AFTER Creating Tables.
-- Do not run twice unless indexes are dropped; duplicate names yield ORA-00955.
-- Oracle already indexes PK/UNIQUE constraints; avoid redundant indexes.
-- FK index on BOOK_AUTHORS.BOOK_ID is covered by PK(book_id,author_id).
-- The UNIQUE(book_id,author_order) constraint has its own supporting index.
-- ============================================================================

CREATE INDEX idx_books_category_price ON books (category_id, price);
CREATE INDEX idx_books_title_upper ON books (UPPER(title));
CREATE INDEX idx_authors_name ON authors (last_name, first_name);
CREATE INDEX idx_orders_customer_date ON orders (customer_id, order_date);
CREATE INDEX idx_book_authors_author ON book_authors (author_id);
CREATE INDEX idx_orders_status ON orders (status_id);
CREATE INDEX idx_order_items_order ON order_items (order_id);
CREATE INDEX idx_order_items_book ON order_items (book_id);
CREATE INDEX idx_returns_order_item ON returns (order_item_id);
CREATE INDEX idx_reviews_book ON reviews (book_id);
CREATE INDEX idx_reviews_customer ON reviews (customer_id);
CREATE INDEX idx_price_audit_book ON price_audit (book_id);
CREATE INDEX idx_embedding_log_book ON embedding_log (book_id);
CREATE INDEX idx_embedding_log_review ON embedding_log (review_id);

-- Verify all new indexes (indexes from PK/UNIQUE constraints are also visible in USER_INDEXES).
SELECT index_name, table_name, index_type, status
FROM user_indexes
WHERE index_name LIKE 'IDX_%'
ORDER BY table_name, index_name;

-- FK indexes for the two dedicated embedding tables are already supported by
-- their UNIQUE(book_id) and UNIQUE(review_id) constraints. No duplicates needed.
-- END OF B-Tree INDEXES CREATION SCRIPT.
