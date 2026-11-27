-- ============================================================================
-- COMP214 - Online Bookstore | Rubric #4: TRIGGER EXECUTION EVIDENCE
-- File: COMP214_Test_Triggers.sql
-- Tests every trigger in COMP214_Create_Triggers.sql (8 triggers).
--
-- SAFE:       creates its own test book / customer / order / review and
--             ROLLs BACK at the end, so seed data is not changed.
-- ASSUMES:    ORDER_STATUS has rows named 'Shipped' and 'Cancelled'
--             (any capitalisation), and the ONNX model ALL_MINILM_L12_V2
--             is loaded in your schema.
--
-- TEST MAP
--  T1  trg_books_biu                 auto BOOK_ID + created_at/updated_at
--  T2  trg_books_description_change  new book logged EMBEDDING_REQUIRED
--  T3  trg_books_price_audit         price change written to PRICE_AUDIT
--      trg_books_biu                 updated_at refreshed, created_at kept
--  T4  trg_book_embeddings           auto ID, CREATED and UPDATED logged
--  T5  trg_books_description_change  same text -> nothing happens
--  T6  trg_books_description_change  new description -> stale vector deleted, logged
--  T7  trg_books_description_change  new TITLE -> stale vector deleted, logged
--  T8  trg_order_items_inventory     stock decremented, unit_price defaulted
--  T9  trg_order_items_inventory     over-ordering blocked (-20010)
--  T10 trg_order_items_inventory     deleting a line restores stock
--  T11 trg_orders_status_transition  move to Shipped stamps shipped_date
--  T12 trg_orders_status_transition  moving backwards blocked (-20021)
--  T13 trg_orders_status_transition  cancelling a shipped order blocked (-20022)
--  T14 trg_reviews_text_change +     review logged, vector stored, then
--      trg_review_embeddings         text edit deletes vector and logs it
--
-- ============================================================================
SET SERVEROUTPUT ON
SET LINESIZE 200
SET PAGESIZE 100
ALTER SESSION SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
ALTER SESSION SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS';

-- Column widths so each result fits on one line in the Script Output
COLUMN title            FORMAT A42
COLUMN source_table     FORMAT A12
COLUMN action           FORMAT A20
COLUMN model_name       FORMAT A18
COLUMN status           FORMAT A9
COLUMN changed_by       FORMAT A12
COLUMN status_name      FORMAT A12
COLUMN logged_at        FORMAT A19
COLUMN changed_at       FORMAT A19

SPOOL "C:\Users\12893\OneDrive\Documents\SoftwareEngTech\Semester 3\Advanced Databases\COMP214_Group4_Project\Trigger_Tests.log"

PROMPT
PROMPT === TEST 1: trg_books_biu - BOOK_ID from sequence, timestamps filled in ===
INSERT INTO books (isbn, title, price, stock_qty, description)
VALUES ('9990000000001', 'Trigger Test: Rising Again', 25.00, 5,
        'An inspiring story about overcoming adversity.');

SELECT book_id, title, price, stock_qty, created_at, updated_at
FROM   books
WHERE  isbn = '9990000000001';
-- Expected: BOOK_ID filled in although none was supplied; both dates = now


PROMPT
PROMPT === TEST 2: trg_books_description_change - new book logged as needing an embedding ===
SELECT log_id, source_table, book_id, action, model_name, status, logged_at
FROM   embedding_log
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001')
ORDER  BY log_id;
-- Expected: 1 row, EMBEDDING_REQUIRED / PENDING


PROMPT
PROMPT === TEST 3: trg_books_price_audit - price 25.00 -> 29.99 (and trg_books_biu on update) ===
EXEC DBMS_SESSION.SLEEP(2);
UPDATE books SET price = 29.99 WHERE isbn = '9990000000001';

SELECT pa.audit_id, pa.book_id, pa.old_price, pa.new_price, pa.changed_by, pa.changed_at
FROM   price_audit pa
WHERE  pa.book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: 1 row, 25 -> 29.99, changed_by = your schema user

SELECT book_id, price, created_at, updated_at
FROM   books
WHERE  isbn = '9990000000001';
-- Expected: created_at unchanged, updated_at ~2 seconds later


PROMPT
PROMPT === TEST 4: trg_book_embeddings - auto ID, CREATED then UPDATED logged ===
INSERT INTO book_embeddings (book_id, model_name, embedding_vector)
SELECT b.book_id,
       'ALL_MINILM_L12_V2',
       VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING b.title || '. ' || b.description AS data)
FROM   books b
WHERE  b.isbn = '9990000000001';

-- Re-generate the same vector to fire the UPDATE path of the trigger
UPDATE book_embeddings be
SET    be.embedding_vector = (SELECT VECTOR_EMBEDDING(ALL_MINILM_L12_V2
                                     USING b.title || '. ' || b.description AS data)
                              FROM   books b WHERE b.book_id = be.book_id)
WHERE  be.book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');

SELECT book_embedding_id, book_id, model_name,
       VECTOR_DIMENSION_COUNT(embedding_vector) AS dimensions,
       created_at, updated_at
FROM   book_embeddings
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: BOOK_EMBEDDING_ID filled in, updated_at filled in by the update

SELECT log_id, source_table, book_id, action, model_name, status
FROM   embedding_log
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001')
ORDER  BY log_id;
-- Expected: EMBEDDING_REQUIRED, EMBEDDING_CREATED, EMBEDDING_UPDATED


PROMPT
PROMPT === TEST 5: trg_books_description_change - re-saving the SAME text changes nothing ===
UPDATE books SET description = description WHERE isbn = '9990000000001';

SELECT COUNT(*) AS embeddings_still_present
FROM   book_embeddings
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: 1 (DBMS_LOB.COMPARE found no change, so the vector was kept)


PROMPT
PROMPT === TEST 6: trg_books_description_change - NEW text deletes the stale vector ===
UPDATE books
SET    description = 'A revised description: resilience, hope and second chances.'
WHERE  isbn = '9990000000001';

SELECT COUNT(*) AS embeddings_left_after_edit
FROM   book_embeddings
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: 0

SELECT log_id, source_table, book_id, action, model_name, status
FROM   embedding_log
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001')
ORDER  BY log_id;
-- Expected: ... EMBEDDING_DELETED (PENDING), DESCRIPTION_CHANGED (PENDING)


PROMPT
PROMPT === TEST 7: trg_books_description_change - a TITLE change also deletes the vector ===
-- Book vectors are built from title + description, so a new title makes
-- the stored vector stale too. Store a fresh vector, then rename the book.
INSERT INTO book_embeddings (book_id, model_name, embedding_vector)
SELECT b.book_id,
       'ALL_MINILM_L12_V2',
       VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING b.title || '. ' || b.description AS data)
FROM   books b
WHERE  b.isbn = '9990000000001';

SELECT COUNT(*) AS embeddings_before_rename
FROM   book_embeddings
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: 1

UPDATE books
SET    title = 'Trigger Test: Rising Again (2nd Edition)'
WHERE  isbn = '9990000000001';

SELECT COUNT(*) AS embeddings_after_rename
FROM   book_embeddings
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');
-- Expected: 0

SELECT log_id, source_table, book_id, action, model_name, status
FROM   embedding_log
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001')
ORDER  BY log_id;
-- Expected (last 3 rows): EMBEDDING_CREATED, EMBEDDING_DELETED, DESCRIPTION_CHANGED


PROMPT
PROMPT === Setup: test customer + order in the first workflow status ===
INSERT INTO customers (customer_id, first_name, last_name, email, created_at)
SELECT NVL(MAX(customer_id), 0) + 1, 'Trigger', 'Tester',
       'trigger.test@example.com', SYSDATE
FROM   customers;

INSERT INTO orders (order_id, customer_id, status_id, order_date, shipping_address)
SELECT (SELECT NVL(MAX(order_id), 0) + 1 FROM orders),
       c.customer_id,
       (SELECT status_id FROM order_status
        WHERE  status_sequence = (SELECT MIN(status_sequence) FROM order_status)),
       SYSDATE,
       '1 Test Street, Toronto ON'
FROM   customers c
WHERE  c.email = 'trigger.test@example.com';

SELECT o.order_id, o.customer_id, s.status_name, o.order_date, o.shipped_date
FROM   orders o JOIN order_status s ON s.status_id = o.status_id
WHERE  o.customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');


PROMPT
PROMPT === TEST 8: trg_order_items_inventory - order 2 copies, no unit_price supplied ===
SELECT stock_qty AS stock_before FROM books WHERE isbn = '9990000000001';

INSERT INTO order_items (order_id, book_id, quantity)
SELECT o.order_id, b.book_id, 2
FROM   orders o
JOIN   customers c ON c.customer_id = o.customer_id
CROSS  JOIN books b
WHERE  c.email = 'trigger.test@example.com'
AND    b.isbn  = '9990000000001';

SELECT oi.order_item_id, oi.quantity, oi.unit_price, b.stock_qty AS stock_after
FROM   order_items oi
JOIN   books b ON b.book_id = oi.book_id
WHERE  b.isbn = '9990000000001';
-- Expected: ORDER_ITEM_ID filled in, unit_price 29.99, stock 5 -> 3


PROMPT
PROMPT === TEST 9: trg_order_items_inventory - ordering 10 when only 3 are in stock ===
BEGIN
    INSERT INTO order_items (order_id, book_id, quantity)
    SELECT o.order_id, b.book_id, 10
    FROM   orders o
    JOIN   customers c ON c.customer_id = o.customer_id
    CROSS  JOIN books b
    WHERE  c.email = 'trigger.test@example.com'
    AND    b.isbn  = '9990000000001';
    DBMS_OUTPUT.PUT_LINE('UNEXPECTED: insert succeeded');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Blocked as expected -> ' || SQLERRM);
END;
/
-- Expected: ORA-20010 Insufficient stock ...


PROMPT
PROMPT === TEST 10: trg_order_items_inventory - deleting the order line restores stock ===
DELETE FROM order_items
WHERE  book_id = (SELECT book_id FROM books WHERE isbn = '9990000000001');

SELECT stock_qty AS stock_after_delete FROM books WHERE isbn = '9990000000001';
-- Expected: 3 -> 5


PROMPT
PROMPT === TEST 11: trg_orders_status_transition - moving to Shipped stamps shipped_date ===
UPDATE orders
SET    status_id = (SELECT status_id FROM order_status WHERE UPPER(status_name) = 'SHIPPED')
WHERE  customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');

SELECT o.order_id, s.status_name, o.order_date, o.shipped_date
FROM   orders o JOIN order_status s ON s.status_id = o.status_id
WHERE  o.customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');
-- Expected: status Shipped, shipped_date filled in automatically


PROMPT
PROMPT === TEST 12: trg_orders_status_transition - moving backwards is blocked ===
BEGIN
    UPDATE orders
    SET    status_id = (SELECT status_id FROM order_status
                        WHERE  status_sequence = (SELECT MIN(status_sequence) FROM order_status))
    WHERE  customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');
    DBMS_OUTPUT.PUT_LINE('UNEXPECTED: update succeeded');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Blocked as expected -> ' || SQLERRM);
END;
/
-- Expected: ORA-20021 Invalid status change ... moves backwards


PROMPT
PROMPT === TEST 13: trg_orders_status_transition - cancelling a shipped order is blocked ===
BEGIN
    UPDATE orders
    SET    status_id = (SELECT status_id FROM order_status
                        WHERE  UPPER(status_name) IN ('CANCELLED', 'CANCELED'))
    WHERE  customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');
    DBMS_OUTPUT.PUT_LINE('UNEXPECTED: update succeeded');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Blocked as expected -> ' || SQLERRM);
END;
/
-- Expected: ORA-20022 ... has already shipped and cannot be cancelled


PROMPT
PROMPT === TEST 14: trg_reviews_text_change + trg_review_embeddings ===
INSERT INTO reviews (review_id, book_id, customer_id, rating, review_text, review_date)
SELECT (SELECT NVL(MAX(review_id), 0) + 1 FROM reviews),
       b.book_id, c.customer_id, 5,
       'Moving and hopeful, could not put it down.', SYSDATE
FROM   books b CROSS JOIN customers c
WHERE  b.isbn = '9990000000001'
AND    c.email = 'trigger.test@example.com';

INSERT INTO review_embeddings (review_id, model_name, embedding_vector)
SELECT r.review_id,
       'ALL_MINILM_L12_V2',
       VECTOR_EMBEDDING(ALL_MINILM_L12_V2 USING r.review_text AS data)
FROM   reviews r
WHERE  r.customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');

SELECT re.review_embedding_id, re.review_id, re.model_name, re.created_at
FROM   review_embeddings re
WHERE  re.review_id IN (SELECT review_id FROM reviews
                        WHERE  customer_id = (SELECT customer_id FROM customers
                                              WHERE  email = 'trigger.test@example.com'));
-- Expected: REVIEW_EMBEDDING_ID filled in automatically

UPDATE reviews
SET    review_text = 'Edited: hopeful, but the middle drags a little.'
WHERE  customer_id = (SELECT customer_id FROM customers WHERE email = 'trigger.test@example.com');

SELECT COUNT(*) AS review_embeddings_left
FROM   review_embeddings
WHERE  review_id IN (SELECT review_id FROM reviews
                     WHERE  customer_id = (SELECT customer_id FROM customers
                                           WHERE  email = 'trigger.test@example.com'));
-- Expected: 0

SELECT log_id, source_table, review_id, action, model_name, status
FROM   embedding_log
WHERE  review_id IN (SELECT review_id FROM reviews
                     WHERE  customer_id = (SELECT customer_id FROM customers
                                           WHERE  email = 'trigger.test@example.com'))
ORDER  BY log_id;
-- Expected: EMBEDDING_REQUIRED, EMBEDDING_CREATED, EMBEDDING_DELETED, TEXT_CHANGED


PROMPT
PROMPT === Clean-up: undo all test data ===
ROLLBACK;

SELECT COUNT(*) AS leftover_test_books     FROM books     WHERE isbn  = '9990000000001';
SELECT COUNT(*) AS leftover_test_customers FROM customers WHERE email = 'trigger.test@example.com';
-- Expected: 0 and 0

SPOOL OFF
