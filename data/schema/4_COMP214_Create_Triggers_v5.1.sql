-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- CREATE TRIGGERS CREATION SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-17
-- ============================================================================
-- Prerequisites: v4.2 tables, seed data loaded.
--
-- !! RUN ORDER MATTERS: create these triggers AFTER the seed data is loaded.
--    Otherwise the inventory trigger will decrement stock for every seeded
--    order line, and the returns trigger will reject seeded returns that are
--    not in 'Requested' status.
--
-- TRIGGERS (11)
--  1. trg_books_biu                 BOOKS             BEFORE INS/UPD   PK from sequence, created/updated timestamps
--  2. trg_books_price_audit         BOOKS             AFTER UPD price  Price change audit -> PRICE_AUDIT
--  3. trg_books_description_change  BOOKS             AFTER INS/UPD    New/changed description -> delete stale vectors, log PENDING
--  4. trg_reviews_text_change       REVIEWS           AFTER INS/UPD    New/changed review text -> delete stale vectors, log PENDING
--  5. trg_book_embeddings           BOOK_EMBEDDINGS   COMPOUND         PK + timestamps; log CREATED/UPDATED/DELETED -> EMBEDDING_LOG
--  6. trg_review_embeddings         REVIEW_EMBEDDINGS COMPOUND         PK + timestamps; log CREATED/UPDATED/DELETED -> EMBEDDING_LOG
--  7. trg_order_items_inventory     ORDER_ITEMS       BEFORE I/U/D     Stock check + decrement/restore, default unit_price
--  8. trg_orders_status_transition  ORDERS            BEFORE UPD       Order status transition rules, auto shipped_date
--
-- CUSTOM ERROR CODES
--  -20010 insufficient stock            -20011 book not found
--  -20020 cancelled order is closed     -20021 status cannot move backwards
--  -20022 shipped order cannot be cancelled
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. BOOKS: key generation + timestamps
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_books_biu
BEFORE INSERT OR UPDATE ON books
FOR EACH ROW
BEGIN
    IF INSERTING THEN
        IF :NEW.book_id IS NULL THEN
            :NEW.book_id := seq_book_id.NEXTVAL;
        END IF;
        :NEW.created_at := NVL(:NEW.created_at, SYSDATE);
        :NEW.updated_at := NVL(:NEW.updated_at, :NEW.created_at);
    ELSE
        :NEW.created_at := :OLD.created_at;   -- creation date is immutable
        :NEW.updated_at := SYSDATE;
    END IF;
END;
/


-- ----------------------------------------------------------------------------
-- 2. BOOKS: price audit trail
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_books_price_audit
AFTER UPDATE OF price ON books
FOR EACH ROW
WHEN (NEW.price <> OLD.price)
BEGIN
    INSERT INTO price_audit (audit_id, book_id, old_price, new_price, changed_by, changed_at)
    VALUES (seq_price_audit_id.NEXTVAL,
            :NEW.book_id,
            :OLD.price,
            :NEW.price,
            SUBSTR(SYS_CONTEXT('USERENV', 'SESSION_USER'), 1, 50),
            SYSTIMESTAMP);
END;
/


-- ----------------------------------------------------------------------------
-- 3. BOOKS: description change -> embedding needed
--    INSERT with a description : log EMBEDDING_REQUIRED / PENDING
--    UPDATE that changes text   : the stored vectors no longer describe the
--                                 book, so they are deleted from
--                                 BOOK_EMBEDDINGS (trigger 5 logs each delete)
--                                 and the book is logged as PENDING.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_books_description_change
AFTER INSERT OR UPDATE ON books
FOR EACH ROW
DECLARE
    l_action embedding_log.action%TYPE;
BEGIN
    IF INSERTING THEN
        IF :NEW.description IS NULL THEN
            RETURN;
        END IF;
        l_action := 'EMBEDDING_REQUIRED';
    ELSE
        -- ignore updates where neither the title nor the description changed
        IF NOT (   (:OLD.description IS NULL AND :NEW.description IS NOT NULL)
                OR (:OLD.description IS NOT NULL AND :NEW.description IS NULL)
                OR DBMS_LOB.COMPARE(:OLD.description, :NEW.description) <> 0
                OR :OLD.title <> :NEW.title)
        THEN
            RETURN;
        END IF;

        DELETE FROM book_embeddings WHERE book_id = :NEW.book_id;
        l_action := 'DESCRIPTION_CHANGED';
    END IF;

    INSERT INTO embedding_log (log_id, book_id, review_id, source_table,
                               action, model_name, status, logged_at)
    VALUES (seq_embedding_log_id.NEXTVAL, :NEW.book_id, NULL, 'BOOKS',
            l_action, 'a_MiniLM_L12_v2', 'PENDING', SYSTIMESTAMP);
END;
/


-- ----------------------------------------------------------------------------
-- 4. REVIEWS: review text change -> embedding needed (same logic as trigger 3)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_reviews_text_change
AFTER INSERT OR UPDATE ON reviews
FOR EACH ROW
DECLARE
    l_action embedding_log.action%TYPE;
BEGIN
    IF INSERTING THEN
        IF :NEW.review_text IS NULL THEN
            RETURN;
        END IF;
        l_action := 'EMBEDDING_REQUIRED';
    ELSE
        IF NOT (   (:OLD.review_text IS NULL AND :NEW.review_text IS NOT NULL)
                OR (:OLD.review_text IS NOT NULL AND :NEW.review_text IS NULL)
                OR DBMS_LOB.COMPARE(:OLD.review_text, :NEW.review_text) <> 0)
        THEN
            RETURN;
        END IF;

        DELETE FROM review_embeddings WHERE review_id = :NEW.review_id;
        l_action := 'TEXT_CHANGED';
    END IF;

    INSERT INTO embedding_log (log_id, book_id, review_id, source_table,
                               action, model_name, status, logged_at)
    VALUES (seq_embedding_log_id.NEXTVAL, NULL, :NEW.review_id, 'REVIEWS',
            l_action, 'a_MiniLM_L12_v2', 'PENDING', SYSTIMESTAMP);
END;
/


-- ----------------------------------------------------------------------------
-- 5. BOOK_EMBEDDINGS: key + timestamps (BEFORE) and embedding log (AFTER)
--    action : EMBEDDING_CREATED | EMBEDDING_UPDATED | EMBEDDING_DELETED
--    status : COMPLETE (vector stored) | PENDING (vector removed)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_book_embeddings
FOR INSERT OR UPDATE OR DELETE ON book_embeddings
COMPOUND TRIGGER

    BEFORE EACH ROW IS
    BEGIN
        IF INSERTING THEN
            IF :NEW.book_embedding_id IS NULL THEN
                :NEW.book_embedding_id := seq_book_embedding_id.NEXTVAL;
            END IF;
            :NEW.created_at := NVL(:NEW.created_at, SYSTIMESTAMP);
        ELSIF UPDATING THEN
            :NEW.created_at := :OLD.created_at;
            :NEW.updated_at := SYSTIMESTAMP;
        END IF;
    END BEFORE EACH ROW;

    AFTER EACH ROW IS
        l_book_id book_embeddings.book_id%TYPE;
        l_model   book_embeddings.model_name%TYPE;
        l_action  embedding_log.action%TYPE;
        l_status  embedding_log.status%TYPE;
    BEGIN
        IF DELETING THEN
            l_book_id := :OLD.book_id;  
            l_model := :OLD.model_name;
            l_action  := 'EMBEDDING_DELETED';  
            l_status := 'PENDING';
        ELSE
            l_book_id := :NEW.book_id;  
            l_model := :NEW.model_name;
            l_status  := 'COMPLETE';
            IF INSERTING THEN
                l_action := 'EMBEDDING_CREATED';
            ELSE
                l_action := 'EMBEDDING_UPDATED';
            END IF;
        END IF;

        INSERT INTO embedding_log (log_id, book_id, review_id, source_table,
                                   action, model_name, status, logged_at)
        VALUES (seq_embedding_log_id.NEXTVAL, l_book_id, NULL, 'BOOKS',
                l_action, l_model, l_status, SYSTIMESTAMP);
    END AFTER EACH ROW;

END;
/


-- ----------------------------------------------------------------------------
-- 6. REVIEW_EMBEDDINGS: key + timestamps (BEFORE) and embedding log (AFTER)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_review_embeddings
FOR INSERT OR UPDATE OR DELETE ON review_embeddings
COMPOUND TRIGGER

    BEFORE EACH ROW IS
    BEGIN
        IF INSERTING THEN
            IF :NEW.review_embedding_id IS NULL THEN
                :NEW.review_embedding_id := seq_review_embedding_id.NEXTVAL;
            END IF;
            :NEW.created_at := NVL(:NEW.created_at, SYSTIMESTAMP);
        ELSIF UPDATING THEN
            :NEW.created_at := :OLD.created_at;
            :NEW.updated_at := SYSTIMESTAMP;
        END IF;
    END BEFORE EACH ROW;

    AFTER EACH ROW IS
        l_review_id review_embeddings.review_id%TYPE;
        l_model     review_embeddings.model_name%TYPE;
        l_action    embedding_log.action%TYPE;
        l_status    embedding_log.status%TYPE;
    BEGIN
        IF DELETING THEN
            l_review_id := :OLD.review_id;  
            l_model := :OLD.model_name;
            l_action    := 'EMBEDDING_DELETED';  
            l_status := 'PENDING';
        ELSE
            l_review_id := :NEW.review_id;  
            l_model := :NEW.model_name;
            l_status    := 'COMPLETE';
            IF INSERTING THEN
                l_action := 'EMBEDDING_CREATED';
            ELSE
                l_action := 'EMBEDDING_UPDATED';
            END IF;
        END IF;

        INSERT INTO embedding_log (log_id, book_id, review_id, source_table,
                                   action, model_name, status, logged_at)
        VALUES (seq_embedding_log_id.NEXTVAL, NULL, l_review_id, 'REVIEWS',
                l_action, l_model, l_status, SYSTIMESTAMP);
    END AFTER EACH ROW;

END;
/


-- ----------------------------------------------------------------------------
-- 7. ORDER_ITEMS: inventory management
--    INSERT : reject if stock is short, else decrement stock; default
--             unit_price to the book's current price; generate PK.
--    UPDATE : give back the old quantity, then re-check and take the new one.
--    DELETE : give the quantity back to stock.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_order_items_inventory
BEFORE INSERT OR UPDATE OF quantity, book_id OR DELETE ON order_items
FOR EACH ROW
DECLARE
    l_stock books.stock_qty%TYPE;
    l_price books.price%TYPE;
BEGIN
    IF DELETING THEN
        UPDATE books
        SET stock_qty = stock_qty + :OLD.quantity
        WHERE book_id = :OLD.book_id;
        RETURN;
    END IF;

    IF INSERTING AND :NEW.order_item_id IS NULL THEN
        :NEW.order_item_id := seq_order_item_id.NEXTVAL;
    END IF;

    IF UPDATING THEN
        UPDATE books
        SET stock_qty = stock_qty + :OLD.quantity
        WHERE book_id = :OLD.book_id;
    END IF;

    BEGIN
        SELECT stock_qty, price
        INTO l_stock, l_price
        FROM books
        WHERE book_id = :NEW.book_id
        FOR UPDATE;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(-20011, 'Book ' || :NEW.book_id || ' does not exist.');
    END;

    IF l_stock < :NEW.quantity THEN
        RAISE_APPLICATION_ERROR(-20010,
            'Insufficient stock for book ' || :NEW.book_id ||
            ': requested ' || :NEW.quantity || ', available ' || l_stock || '.');
    END IF;

    UPDATE books
    SET stock_qty = stock_qty - :NEW.quantity
    WHERE book_id = :NEW.book_id;

    IF :NEW.unit_price IS NULL THEN
        :NEW.unit_price := l_price;
    END IF;
END;
/

-- ----------------------------------------------------------------------------
-- 8. ORDERS: status transition rules
--    - An order cannot move to a lower STATUS_SEQUENCE (no going backwards).
--    - A cancelled order is closed; its status cannot change again.
--    - Cancelling is allowed from any status EXCEPT once the order has shipped.
--    - Moving to 'Shipped' stamps SHIPPED_DATE automatically.
--    Status names are matched case-insensitively; adjust the literals if your
--    ORDER_STATUS seed rows use different names.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_orders_status_transition
BEFORE UPDATE OF status_id ON orders
FOR EACH ROW
WHEN (NEW.status_id <> OLD.status_id)
DECLARE
    l_old       order_status%ROWTYPE;
    l_new       order_status%ROWTYPE;
    l_cancel    BOOLEAN;
BEGIN
    SELECT * INTO l_old FROM order_status WHERE status_id = :OLD.status_id;
    SELECT * INTO l_new FROM order_status WHERE status_id = :NEW.status_id;

    IF UPPER(l_old.status_name) IN ('CANCELLED', 'CANCELED') THEN
        RAISE_APPLICATION_ERROR(-20020,
            'Order ' || :OLD.order_id || ' is cancelled and cannot change status.');
    END IF;

    l_cancel := UPPER(l_new.status_name) IN ('CANCELLED', 'CANCELED');

    IF l_cancel AND :OLD.shipped_date IS NOT NULL THEN
        RAISE_APPLICATION_ERROR(-20022,
            'Order ' || :OLD.order_id || ' has already shipped and cannot be cancelled; process a return instead.');
    END IF;

    IF NOT l_cancel AND l_new.status_sequence < l_old.status_sequence THEN
        RAISE_APPLICATION_ERROR(-20021,
            'Invalid status change for order ' || :OLD.order_id || ': ' ||
            l_old.status_name || ' -> ' || l_new.status_name || ' moves backwards.');
    END IF;

    IF UPPER(l_new.status_name) = 'SHIPPED' AND :NEW.shipped_date IS NULL THEN
        :NEW.shipped_date := SYSDATE;
    END IF;
END;
/

-- ----------------------------------------------------------------------------
-- Evidence: all triggers compiled and enabled
-- ----------------------------------------------------------------------------
SELECT trigger_name, table_name, trigger_type, triggering_event, status
FROM   user_triggers
ORDER  BY table_name, trigger_name;

SELECT name, type, line, position, text
FROM   user_errors
WHERE  type = 'TRIGGER'
ORDER  BY name, sequence;
-- Expected: no rows from user_errors.