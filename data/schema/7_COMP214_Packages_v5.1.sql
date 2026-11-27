-- ============================================================================
-- Project          : Enterprise eCommerce Database Design (Online Bookstore)
-- Course           : COMP214401 - Advanced Database Concepts
-- Group 4 Members  : Junylou Daniel, Ndjadi Mwembo, Liam Jackson
-- 
-- PL/SQL PACKAGE INSTALL SCRIPT - v5.1
-- Source   : Enterprise eCommerce DDD
-- Target   : Oracle Database 26ai / compatible Autonomous AI Database
-- Revised  : 2026-11-17
-- ============================================================================
-- Corrections: standard SEQ_*_ID sequence names; valid EMBEDDING_LOG XOR
-- source values; avoid double-logging successes with existing embedding triggers;
-- keep created_at immutable on updates (embedding triggers set updated_at).
-- Requires tables/sequences and trigger script already installed.
-- Return-approved inventory is assumed resellable under the course policy.
-- Structural review only; compile and test in your Oracle schema.


SET SERVEROUTPUT ON SIZE UNLIMITED
SET DEFINE OFF


/* ============================================================================
   SECTION 2 : CATALOG_PKG  (books, pricing, stock, keyword + hybrid search)
   Create this package FIRST: REPORT_PKG uses its c_model_name constant.
   ============================================================================ */
CREATE OR REPLACE PACKAGE catalog_pkg AS

  -- Name of the ONNX embedding model loaded in the schema. Change here only.
  c_model_name CONSTANT VARCHAR2(30) := 'ALL_MINILM_L12_V2';

  -- Exceptions callers may reference
  e_invalid_price   EXCEPTION;
  e_negative_stock  EXCEPTION;

  -- Row shape returned by both search functions (fetch a SYS_REFCURSOR into it)
  TYPE t_search_rec IS RECORD (
    book_id       books.book_id%TYPE,
    title         books.title%TYPE,
    author_name   VARCHAR2(400),      -- all authors, comma separated
    category_name categories.category_name%TYPE,
    price         books.price%TYPE,
    distance      NUMBER            -- cosine distance (NULL for keyword search)
  );

  PROCEDURE add_book(
    p_isbn         IN  books.isbn%TYPE,
    p_title        IN  books.title%TYPE,
    p_author_id    IN  authors.author_id%TYPE,     -- first (main) author
    p_category_id  IN  books.category_id%TYPE,
    p_price        IN  books.price%TYPE,
    p_stock_qty    IN  books.stock_qty%TYPE,
    p_description  IN  CLOB,
    p_book_id      OUT books.book_id%TYPE,
    p_publisher    IN  books.publisher%TYPE    DEFAULT NULL,
    p_publish_year IN  books.publish_year%TYPE DEFAULT NULL);

  PROCEDURE add_book_author(
    p_book_id      IN book_authors.book_id%TYPE,
    p_author_id    IN book_authors.author_id%TYPE,
    p_author_order IN book_authors.author_order%TYPE DEFAULT NULL);   -- NULL = next position

  PROCEDURE update_price(
    p_book_id   IN books.book_id%TYPE,
    p_new_price IN books.price%TYPE);

  PROCEDURE adjust_stock(
    p_book_id IN books.book_id%TYPE,
    p_change  IN NUMBER);              -- positive = receive stock, negative = write off

  FUNCTION get_book_rating(
    p_book_id IN books.book_id%TYPE) RETURN NUMBER;

  FUNCTION search_books_keyword(
    p_keyword     IN VARCHAR2,
    p_category_id IN categories.category_id%TYPE DEFAULT NULL) RETURN SYS_REFCURSOR;

  FUNCTION search_books_hybrid(
    p_query_text  IN VARCHAR2,
    p_category_id IN categories.category_id%TYPE DEFAULT NULL,
    p_min_price   IN books.price%TYPE            DEFAULT NULL,
    p_max_price   IN books.price%TYPE            DEFAULT NULL,
    p_top_n       IN NUMBER                      DEFAULT 5) RETURN SYS_REFCURSOR;

END catalog_pkg;
/

CREATE OR REPLACE PACKAGE BODY catalog_pkg AS

  ex_fk_violation EXCEPTION;
  PRAGMA EXCEPTION_INIT(ex_fk_violation, -2291);   -- parent key not found

  ---------------------------------------------------------------------------
  -- ADD_BOOK : validate, insert the book and its first author (BOOK_AUTHORS)
  --   Use ADD_BOOK_AUTHOR afterwards to link co-authors.
  ---------------------------------------------------------------------------
  PROCEDURE add_book(
    p_isbn         IN  books.isbn%TYPE,
    p_title        IN  books.title%TYPE,
    p_author_id    IN  authors.author_id%TYPE,
    p_category_id  IN  books.category_id%TYPE,
    p_price        IN  books.price%TYPE,
    p_stock_qty    IN  books.stock_qty%TYPE,
    p_description  IN  CLOB,
    p_book_id      OUT books.book_id%TYPE,
    p_publisher    IN  books.publisher%TYPE    DEFAULT NULL,
    p_publish_year IN  books.publish_year%TYPE DEFAULT NULL) IS
  BEGIN
    SAVEPOINT before_add_book;

    IF p_price IS NULL OR p_price <= 0 THEN
      RAISE e_invalid_price;
    END IF;
    IF p_stock_qty IS NULL OR p_stock_qty < 0 THEN
      RAISE e_negative_stock;
    END IF;

    INSERT INTO books
      (book_id, isbn, title, category_id, publisher, publish_year,
       price, stock_qty, description, created_at, updated_at)
    VALUES
      (seq_book_id.NEXTVAL, p_isbn, p_title, p_category_id, p_publisher,
       p_publish_year, p_price, p_stock_qty, p_description, SYSDATE, SYSDATE)
    RETURNING book_id INTO p_book_id;

    INSERT INTO book_authors (book_id, author_id, author_order)
    VALUES (p_book_id, p_author_id, 1);

  EXCEPTION
    WHEN e_invalid_price THEN
      RAISE_APPLICATION_ERROR(-20020, 'Price must be greater than zero');
    WHEN e_negative_stock THEN
      RAISE_APPLICATION_ERROR(-20022, 'Stock quantity cannot be negative');
    WHEN DUP_VAL_ON_INDEX THEN
      ROLLBACK TO before_add_book;
      RAISE_APPLICATION_ERROR(-20021, 'A book with ISBN ' || p_isbn || ' already exists');
    WHEN ex_fk_violation THEN
      ROLLBACK TO before_add_book;       -- no book without an author is left behind
      RAISE_APPLICATION_ERROR(-20017, 'Author or category does not exist');
    WHEN OTHERS THEN
      ROLLBACK TO before_add_book;
      DBMS_OUTPUT.PUT_LINE('add_book failed: ' || SQLERRM);
      RAISE;
  END add_book;

  ---------------------------------------------------------------------------
  -- ADD_BOOK_AUTHOR : link one more author to a book (many-to-many)
  ---------------------------------------------------------------------------
  PROCEDURE add_book_author(
    p_book_id      IN book_authors.book_id%TYPE,
    p_author_id    IN book_authors.author_id%TYPE,
    p_author_order IN book_authors.author_order%TYPE DEFAULT NULL) IS
    v_book_id book_authors.book_id%TYPE;
    v_order   book_authors.author_order%TYPE;
  BEGIN
    SELECT book_id INTO v_book_id FROM books WHERE book_id = p_book_id;

    IF p_author_order IS NULL THEN
      SELECT NVL(MAX(author_order), 0) + 1 INTO v_order
        FROM book_authors
       WHERE book_id = p_book_id;
    ELSE
      v_order := p_author_order;
    END IF;

    INSERT INTO book_authors (book_id, author_id, author_order)
    VALUES (p_book_id, p_author_id, v_order);

  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
    WHEN DUP_VAL_ON_INDEX THEN
      RAISE_APPLICATION_ERROR(-20024, 'Author ' || p_author_id || ' is already linked to book ' || p_book_id);
    WHEN ex_fk_violation THEN
      RAISE_APPLICATION_ERROR(-20017, 'Author ' || p_author_id || ' does not exist');
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('add_book_author failed: ' || SQLERRM);
      RAISE;
  END add_book_author;

  ---------------------------------------------------------------------------
  -- UPDATE_PRICE : change a price (trigger trg_books_price_audit logs it)
  ---------------------------------------------------------------------------
  PROCEDURE update_price(
    p_book_id   IN books.book_id%TYPE,
    p_new_price IN books.price%TYPE) IS
    v_old_price books.price%TYPE;
  BEGIN
    IF p_new_price IS NULL OR p_new_price <= 0 THEN
      RAISE e_invalid_price;
    END IF;

    SELECT price INTO v_old_price
      FROM books
     WHERE book_id = p_book_id
       FOR UPDATE;

    IF v_old_price <> p_new_price THEN
      UPDATE books
         SET price = p_new_price,
             updated_at = SYSDATE
       WHERE book_id = p_book_id;
    END IF;

  EXCEPTION
    WHEN e_invalid_price THEN
      RAISE_APPLICATION_ERROR(-20020, 'Price must be greater than zero');
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('update_price failed: ' || SQLERRM);
      RAISE;
  END update_price;

  ---------------------------------------------------------------------------
  -- ADJUST_STOCK : staff inventory correction (receive stock / write-off)
  ---------------------------------------------------------------------------
  PROCEDURE adjust_stock(
    p_book_id IN books.book_id%TYPE,
    p_change  IN NUMBER) IS
    v_stock books.stock_qty%TYPE;
  BEGIN
    SELECT stock_qty INTO v_stock
      FROM books
     WHERE book_id = p_book_id
       FOR UPDATE;

    IF v_stock + p_change < 0 THEN
      RAISE e_negative_stock;
    END IF;

    UPDATE books
       SET stock_qty  = stock_qty + p_change,
           updated_at = SYSDATE
     WHERE book_id = p_book_id;

  EXCEPTION
    WHEN e_negative_stock THEN
      RAISE_APPLICATION_ERROR(-20022, 'Stock cannot go below zero (current stock: ' || v_stock || ')');
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('adjust_stock failed: ' || SQLERRM);
      RAISE;
  END adjust_stock;

  ---------------------------------------------------------------------------
  -- GET_BOOK_RATING : average star rating (NULL when the book has no reviews)
  ---------------------------------------------------------------------------
  FUNCTION get_book_rating(
    p_book_id IN books.book_id%TYPE) RETURN NUMBER IS
    v_book_id books.book_id%TYPE;
    v_avg     NUMBER;
  BEGIN
    SELECT book_id INTO v_book_id FROM books WHERE book_id = p_book_id;

    SELECT ROUND(AVG(rating), 2) INTO v_avg
      FROM reviews
     WHERE book_id = p_book_id;

    RETURN v_avg;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
  END get_book_rating;

  ---------------------------------------------------------------------------
  -- SEARCH_BOOKS_KEYWORD : classic title / author / ISBN search
  ---------------------------------------------------------------------------
  FUNCTION search_books_keyword(
    p_keyword     IN VARCHAR2,
    p_category_id IN categories.category_id%TYPE DEFAULT NULL) RETURN SYS_REFCURSOR IS
    v_rc SYS_REFCURSOR;
  BEGIN
    IF p_keyword IS NULL THEN
      RAISE_APPLICATION_ERROR(-20023, 'Search text is required');
    END IF;

    OPEN v_rc FOR
      SELECT b.book_id,
             b.title,
             (SELECT LISTAGG(a.first_name || ' ' || a.last_name, ', ')
                       WITHIN GROUP (ORDER BY ba.author_order)
                FROM book_authors ba
                JOIN authors a ON a.author_id = ba.author_id
               WHERE ba.book_id = b.book_id)      AS author_name,
             c.category_name,
             b.price,
             CAST(NULL AS NUMBER)                 AS distance
        FROM books b
        JOIN categories c ON c.category_id = b.category_id
       WHERE ( UPPER(b.title) LIKE '%' || UPPER(p_keyword) || '%'
            OR b.isbn = p_keyword
            OR EXISTS (SELECT 1
                         FROM book_authors ba2
                         JOIN authors a2 ON a2.author_id = ba2.author_id
                        WHERE ba2.book_id = b.book_id
                          AND ( UPPER(a2.last_name)  LIKE '%' || UPPER(p_keyword) || '%'
                             OR UPPER(a2.first_name) LIKE '%' || UPPER(p_keyword) || '%' )) )
         AND ( p_category_id IS NULL OR b.category_id = p_category_id )
       ORDER BY b.title;

    RETURN v_rc;
  END search_books_keyword;

  ---------------------------------------------------------------------------
  -- SEARCH_BOOKS_HYBRID : relational filters + semantic (vector) ranking
  --   * category / price / in-stock filters narrow the candidates
  --   * VECTOR_DISTANCE (cosine) between the query embedding and each book's
  --     stored embedding (BOOK_EMBEDDINGS.EMBEDDING_VECTOR) ranks them by meaning
  --   Dynamic SQL is used so the package still compiles before the ONNX model
  --   is loaded. If embeddings come from Python instead of ONNX, replace the
  --   VECTOR_EMBEDDING(...) expression with a bind of the query vector.
  ---------------------------------------------------------------------------
  FUNCTION search_books_hybrid(
    p_query_text  IN VARCHAR2,
    p_category_id IN categories.category_id%TYPE DEFAULT NULL,
    p_min_price   IN books.price%TYPE            DEFAULT NULL,
    p_max_price   IN books.price%TYPE            DEFAULT NULL,
    p_top_n       IN NUMBER                      DEFAULT 5) RETURN SYS_REFCURSOR IS
    v_rc  SYS_REFCURSOR;
    v_sql VARCHAR2(3000);
  BEGIN
    IF p_query_text IS NULL THEN
      RAISE_APPLICATION_ERROR(-20023, 'Search text is required');
    END IF;

    v_sql :=
      'SELECT b.book_id, b.title, ' ||
      '       (SELECT LISTAGG(a.first_name || '' '' || a.last_name, '', '') ' ||
      '                 WITHIN GROUP (ORDER BY ba.author_order) ' ||
      '          FROM book_authors ba JOIN authors a ON a.author_id = ba.author_id ' ||
      '         WHERE ba.book_id = b.book_id) AS author_name, ' ||
      '       c.category_name, b.price, ' ||
      '       VECTOR_DISTANCE(be.embedding_vector, ' ||
      '         VECTOR_EMBEDDING(' || c_model_name || ' USING :q AS data), COSINE) AS distance ' ||
      '  FROM books b ' ||
      '  JOIN book_embeddings be ON be.book_id = b.book_id ' ||
      '  JOIN categories c ON c.category_id = b.category_id ' ||
      ' WHERE be.embedding_vector IS NOT NULL ' ||
      '   AND b.stock_qty > 0 ' ||
      '   AND (:cat1 IS NULL OR b.category_id = :cat2) ' ||
      '   AND (:min1 IS NULL OR b.price >= :min2) ' ||
      '   AND (:max1 IS NULL OR b.price <= :max2) ' ||
      ' ORDER BY distance ' ||
      ' FETCH FIRST :topn ROWS ONLY';

    OPEN v_rc FOR v_sql
      USING p_query_text,
            p_category_id, p_category_id,
            p_min_price,   p_min_price,
            p_max_price,   p_max_price,
            p_top_n;

    RETURN v_rc;
  END search_books_hybrid;

END catalog_pkg;
/
SHOW ERRORS PACKAGE catalog_pkg
SHOW ERRORS PACKAGE BODY catalog_pkg

/* ============================================================================
   SECTION 3 : ORDER_PKG  (order life cycle, returns)
   ============================================================================ */
CREATE OR REPLACE PACKAGE order_pkg AS

  c_return_window_days CONSTANT PLS_INTEGER := 30;

  e_insufficient_stock        EXCEPTION;
  e_invalid_status_transition EXCEPTION;
  e_return_not_allowed        EXCEPTION;
  e_order_not_open            EXCEPTION;

  PROCEDURE place_order(
    p_customer_id      IN  customers.customer_id%TYPE,
    p_book_id          IN  books.book_id%TYPE,
    p_qty              IN  order_items.quantity%TYPE,
    p_order_id         OUT orders.order_id%TYPE,
    p_shipping_address IN  orders.shipping_address%TYPE DEFAULT NULL);

  PROCEDURE add_order_item(
    p_order_id IN orders.order_id%TYPE,
    p_book_id  IN books.book_id%TYPE,
    p_qty      IN order_items.quantity%TYPE);

  PROCEDURE update_order_status(
    p_order_id      IN orders.order_id%TYPE,
    p_new_status_id IN order_status.status_id%TYPE);

  PROCEDURE process_return(
    p_order_item_id IN  order_items.order_item_id%TYPE,
    p_reason        IN  returns.return_reason%TYPE,   -- Damaged, Defective, Wrong item,
                                                      -- Changed mind, Late delivery, Other
    p_qty           IN  returns.quantity%TYPE,
    p_return_id     OUT returns.return_id%TYPE);

  PROCEDURE update_return_status(
    p_return_id  IN returns.return_id%TYPE,
    p_new_status IN returns.return_status%TYPE);

  FUNCTION get_order_total(
    p_order_id IN orders.order_id%TYPE) RETURN orders.total_amount%TYPE;

  FUNCTION get_status_id(
    p_status_name IN order_status.status_name%TYPE) RETURN order_status.status_id%TYPE;

END order_pkg;
/

CREATE OR REPLACE PACKAGE BODY order_pkg AS

  ---------------------------------------------------------------------------
  -- PRIVATE: allowed order status transitions (business rule)
  --   PLACED    -> PAID, CANCELLED      PAID      -> SHIPPED, CANCELLED
  --   SHIPPED   -> DELIVERED            DELIVERED -> RETURNED
  ---------------------------------------------------------------------------
  FUNCTION is_valid_transition(
    p_from IN order_status.status_name%TYPE,
    p_to   IN order_status.status_name%TYPE) RETURN BOOLEAN IS
  BEGIN
    IF p_from = 'PLACED'    AND p_to IN ('PAID', 'CANCELLED')    THEN RETURN TRUE; END IF;
    IF p_from = 'PAID'      AND p_to IN ('SHIPPED', 'CANCELLED') THEN RETURN TRUE; END IF;
    IF p_from = 'SHIPPED'   AND p_to = 'DELIVERED'               THEN RETURN TRUE; END IF;
    IF p_from = 'DELIVERED' AND p_to = 'RETURNED'                THEN RETURN TRUE; END IF;
    RETURN FALSE;
  END is_valid_transition;

  ---------------------------------------------------------------------------
  -- GET_STATUS_ID : look up a status id by name (e.g. 'PAID')
  ---------------------------------------------------------------------------
  FUNCTION get_status_id(
    p_status_name IN order_status.status_name%TYPE) RETURN order_status.status_id%TYPE IS
    v_id order_status.status_id%TYPE;
  BEGIN
    SELECT status_id INTO v_id
      FROM order_status
     WHERE status_name = UPPER(p_status_name);
    RETURN v_id;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20018, 'Unknown order status: ' || p_status_name);
  END get_status_id;

  ---------------------------------------------------------------------------
  -- GET_ORDER_TOTAL : sum of quantity * unit_price for one order
  ---------------------------------------------------------------------------
  FUNCTION get_order_total(
    p_order_id IN orders.order_id%TYPE) RETURN orders.total_amount%TYPE IS
    v_id    orders.order_id%TYPE;
    v_total orders.total_amount%TYPE;
  BEGIN
    SELECT order_id INTO v_id FROM orders WHERE order_id = p_order_id;

    SELECT NVL(SUM(quantity * unit_price), 0) INTO v_total
      FROM order_items
     WHERE order_id = p_order_id;

    RETURN v_total;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20013, 'Order ' || p_order_id || ' not found');
  END get_order_total;

  ---------------------------------------------------------------------------
  -- ADD_ORDER_ITEM : add a book line to an open (PLACED) order
  --   Checks stock only; trigger trg_order_items_stock reduces it.
  ---------------------------------------------------------------------------
  PROCEDURE add_order_item(
    p_order_id IN orders.order_id%TYPE,
    p_book_id  IN books.book_id%TYPE,
    p_qty      IN order_items.quantity%TYPE) IS
    v_status_name order_status.status_name%TYPE;
    v_stock       books.stock_qty%TYPE;
    v_price       books.price%TYPE;
    v_total       orders.total_amount%TYPE;
  BEGIN
    IF p_qty IS NULL OR p_qty <= 0 THEN
      RAISE_APPLICATION_ERROR(-20015, 'Quantity must be greater than zero');
    END IF;

    -- the order must exist and still be open
    BEGIN
      SELECT s.status_name INTO v_status_name
        FROM orders o
        JOIN order_status s ON s.status_id = o.status_id
       WHERE o.order_id = p_order_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20013, 'Order ' || p_order_id || ' not found');
    END;

    IF v_status_name <> 'PLACED' THEN
      RAISE e_order_not_open;
    END IF;

    -- the book must exist; lock the row while stock is checked
    BEGIN
      SELECT stock_qty, price INTO v_stock, v_price
        FROM books
       WHERE book_id = p_book_id
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
    END;

    IF v_stock < p_qty THEN
      RAISE e_insufficient_stock;
    END IF;

    INSERT INTO order_items (order_item_id, order_id, book_id, quantity, unit_price)
    VALUES (seq_order_item_id.NEXTVAL, p_order_id, p_book_id, p_qty, v_price);

    v_total := get_order_total(p_order_id);
    UPDATE orders SET total_amount = v_total WHERE order_id = p_order_id;

  EXCEPTION
    WHEN e_order_not_open THEN
      RAISE_APPLICATION_ERROR(-20003, 'Order ' || p_order_id || ' is no longer open for new items');
    WHEN e_insufficient_stock THEN
      RAISE_APPLICATION_ERROR(-20011, 'Not enough stock for book ' || p_book_id ||
                              ' (available: ' || v_stock || ', requested: ' || p_qty || ')');
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('add_order_item failed: ' || SQLERRM);
      RAISE;
  END add_order_item;

  ---------------------------------------------------------------------------
  -- PLACE_ORDER : create an order for one customer with its first book line
  ---------------------------------------------------------------------------
  PROCEDURE place_order(
    p_customer_id      IN  customers.customer_id%TYPE,
    p_book_id          IN  books.book_id%TYPE,
    p_qty              IN  order_items.quantity%TYPE,
    p_order_id         OUT orders.order_id%TYPE,
    p_shipping_address IN  orders.shipping_address%TYPE DEFAULT NULL) IS
    v_customer customers%ROWTYPE;
    v_address  orders.shipping_address%TYPE;
    v_status   order_status.status_id%TYPE;
  BEGIN
    SAVEPOINT before_place_order;

    BEGIN
      SELECT * INTO v_customer
        FROM customers
       WHERE customer_id = p_customer_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20012, 'Customer ' || p_customer_id || ' not found');
    END;

    v_address := NVL(p_shipping_address,
                     SUBSTR(TRIM(v_customer.address || ', ' || v_customer.city || ', ' ||
                                 v_customer.province || ' ' || v_customer.postal_code), 1, 200));
    v_status  := get_status_id('PLACED');

    INSERT INTO orders (order_id, customer_id, status_id, order_date, total_amount, shipping_address)
    VALUES (seq_order_id.NEXTVAL, p_customer_id, v_status, SYSDATE, 0, v_address)
    RETURNING order_id INTO p_order_id;

    add_order_item(p_order_id, p_book_id, p_qty);

  EXCEPTION
    WHEN OTHERS THEN
      ROLLBACK TO before_place_order;      -- no half-created order is left behind
      p_order_id := NULL;
      RAISE;
  END place_order;

  ---------------------------------------------------------------------------
  -- UPDATE_ORDER_STATUS : move an order forward, validating the transition.
  --   Cancelling returns the ordered quantities to stock (explicit cursor).
  ---------------------------------------------------------------------------
  PROCEDURE update_order_status(
    p_order_id      IN orders.order_id%TYPE,
    p_new_status_id IN order_status.status_id%TYPE) IS

    v_current_name order_status.status_name%TYPE;
    v_new_name     order_status.status_name%TYPE;

    CURSOR c_items(cp_order_id orders.order_id%TYPE) IS
      SELECT book_id, quantity
        FROM order_items
       WHERE order_id = cp_order_id;
    v_item c_items%ROWTYPE;
  BEGIN
    BEGIN
      SELECT s.status_name INTO v_current_name
        FROM orders o
        JOIN order_status s ON s.status_id = o.status_id
       WHERE o.order_id = p_order_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20013, 'Order ' || p_order_id || ' not found');
    END;

    BEGIN
      SELECT status_name INTO v_new_name
        FROM order_status
       WHERE status_id = p_new_status_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20018, 'Unknown status id ' || p_new_status_id);
    END;

    IF NOT is_valid_transition(v_current_name, v_new_name) THEN
      RAISE e_invalid_status_transition;
    END IF;

    -- Shipment date is populated by TRG_ORDERS_STATUS_TRANSITION.
    -- Record the actual delivery timestamp only upon SHIPPED -> DELIVERED.
    UPDATE orders
       SET status_id      = p_new_status_id,
           delivered_date = CASE WHEN v_new_name = 'DELIVERED'
                                 THEN SYSDATE ELSE delivered_date END
     WHERE order_id = p_order_id;

    IF v_new_name = 'CANCELLED' THEN
      OPEN c_items(p_order_id);
      LOOP
        FETCH c_items INTO v_item;
        EXIT WHEN c_items%NOTFOUND;

        UPDATE books
           SET stock_qty  = stock_qty + v_item.quantity,
               updated_at = SYSDATE
         WHERE book_id = v_item.book_id;
      END LOOP;
      CLOSE c_items;
    END IF;

  EXCEPTION
    WHEN e_invalid_status_transition THEN
      IF c_items%ISOPEN THEN CLOSE c_items; END IF;
      RAISE_APPLICATION_ERROR(-20001, 'Invalid status change: ' || v_current_name || ' -> ' || v_new_name);
    WHEN OTHERS THEN
      IF c_items%ISOPEN THEN CLOSE c_items; END IF;
      DBMS_OUTPUT.PUT_LINE('update_order_status failed: ' || SQLERRM);
      RAISE;
  END update_order_status;

  ---------------------------------------------------------------------------
  -- PROCESS_RETURN : record a return request for a delivered order item
  --   Rules: order DELIVERED, inside the return window, quantity not above
  --   what is still returnable.
  ---------------------------------------------------------------------------
  PROCEDURE process_return(
    p_order_item_id IN  order_items.order_item_id%TYPE,
    p_reason        IN  returns.return_reason%TYPE,
    p_qty           IN  returns.quantity%TYPE,
    p_return_id     OUT returns.return_id%TYPE) IS

    v_status_name order_status.status_name%TYPE;
    v_delivered_date orders.delivered_date%TYPE;
    v_ordered_qty order_items.quantity%TYPE;
    v_unit_price  order_items.unit_price%TYPE;
    v_returned    NUMBER;
    v_msg         VARCHAR2(200);
  BEGIN
    BEGIN
      SELECT s.status_name, o.delivered_date, oi.quantity, oi.unit_price
        INTO v_status_name, v_delivered_date, v_ordered_qty, v_unit_price
        FROM order_items oi
        JOIN orders       o ON o.order_id  = oi.order_id
        JOIN order_status s ON s.status_id = o.status_id
       WHERE oi.order_item_id = p_order_item_id;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20014, 'Order item ' || p_order_item_id || ' not found');
    END;

    IF p_reason IS NULL OR
       p_reason NOT IN ('Damaged', 'Defective', 'Wrong item', 'Changed mind', 'Late delivery', 'Other') THEN
      RAISE_APPLICATION_ERROR(-20016, 'Invalid return reason: ' || NVL(p_reason, 'NULL'));
    END IF;

    IF v_status_name <> 'DELIVERED' THEN
      v_msg := 'Only delivered orders can be returned (current status: ' || v_status_name || ')';
      RAISE e_return_not_allowed;
    END IF;

    IF v_delivered_date IS NULL THEN
      v_msg := 'Return denied: delivery date has not been recorded';
      RAISE e_return_not_allowed;
    END IF;

    IF SYSDATE > v_delivered_date + c_return_window_days THEN
      v_msg := 'Return window of ' || c_return_window_days || ' days after delivery has passed';
      RAISE e_return_not_allowed;
    END IF;

    SELECT NVL(SUM(quantity), 0) INTO v_returned
      FROM returns
     WHERE order_item_id = p_order_item_id
       AND return_status <> 'Rejected';

    IF p_qty IS NULL OR p_qty <= 0 OR p_qty > (v_ordered_qty - v_returned) THEN
      v_msg := 'Invalid return quantity (still returnable: ' || (v_ordered_qty - v_returned) || ')';
      RAISE e_return_not_allowed;
    END IF;

    INSERT INTO returns
      (return_id, order_item_id, return_date, quantity, refund_amount, return_status, return_reason)
    VALUES
      (seq_return_id.NEXTVAL, p_order_item_id, SYSDATE, p_qty,
       p_qty * v_unit_price, 'Requested', p_reason)
    RETURNING return_id INTO p_return_id;

  EXCEPTION
    WHEN e_return_not_allowed THEN
      RAISE_APPLICATION_ERROR(-20002, v_msg);
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('process_return failed: ' || SQLERRM);
      RAISE;
  END process_return;

  ---------------------------------------------------------------------------
  -- UPDATE_RETURN_STATUS : Requested -> Approved/Rejected, Approved -> Refunded
  --   Restock only on Requested -> Approved, exactly once. The RETURNS row
  --   is locked to serialize concurrent approvals of the same request.
  --   Course policy assumes an approved returned book is resellable.
  ---------------------------------------------------------------------------
  PROCEDURE update_return_status(
    p_return_id  IN returns.return_id%TYPE,
    p_new_status IN returns.return_status%TYPE) IS
    v_current returns.return_status%TYPE;
    v_new     returns.return_status%TYPE := INITCAP(TRIM(p_new_status));
    v_valid   BOOLEAN := FALSE;
    v_book_id books.book_id%TYPE;
    v_qty     returns.quantity%TYPE;
  BEGIN
    SAVEPOINT before_update_return_status;

    BEGIN
      SELECT return_status INTO v_current
        FROM returns
       WHERE return_id = p_return_id
         FOR UPDATE;
    EXCEPTION
      WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20019, 'Return ' || p_return_id || ' not found');
    END;

    IF v_current = 'Requested' AND v_new IN ('Approved', 'Rejected') THEN v_valid := TRUE; END IF;
    IF v_current = 'Approved'  AND v_new = 'Refunded'                THEN v_valid := TRUE; END IF;

    IF NOT v_valid THEN
      RAISE e_return_not_allowed;
    END IF;

    -- Preserve the original order item. Restocking must not change order history.
    IF v_current = 'Requested' AND v_new = 'Approved' THEN
      SELECT oi.book_id, r.quantity
        INTO v_book_id, v_qty
        FROM returns r
        JOIN order_items oi ON oi.order_item_id = r.order_item_id
       WHERE r.return_id = p_return_id;

      UPDATE books
         SET stock_qty = stock_qty + v_qty,
             updated_at = SYSDATE
       WHERE book_id = v_book_id;

      IF SQL%ROWCOUNT <> 1 THEN
        RAISE_APPLICATION_ERROR(-20010, 'Book for return ' || p_return_id || ' not found');
      END IF;
    END IF;

    UPDATE returns
       SET return_status = v_new
     WHERE return_id = p_return_id;

  EXCEPTION
    WHEN e_return_not_allowed THEN
      ROLLBACK TO before_update_return_status;
      RAISE_APPLICATION_ERROR(-20002, 'Invalid return status change: ' || v_current || ' -> ' || v_new);
    WHEN OTHERS THEN
      ROLLBACK TO before_update_return_status;
      DBMS_OUTPUT.PUT_LINE('update_return_status failed: ' || SQLERRM);
      RAISE;
  END update_return_status;

END order_pkg;
/
SHOW ERRORS PACKAGE order_pkg
SHOW ERRORS PACKAGE BODY order_pkg

/* ============================================================================
   SECTION 4 : REPORT_PKG  (management reports + embedding maintenance)
   ============================================================================ */
CREATE OR REPLACE PACKAGE report_pkg AS

  FUNCTION get_sales_by_category(
    p_category_id IN categories.category_id%TYPE) RETURN NUMBER;

  FUNCTION get_low_stock_count(
    p_threshold IN NUMBER DEFAULT 5) RETURN NUMBER;

  FUNCTION get_return_rate(
    p_book_id IN books.book_id%TYPE) RETURN NUMBER;     -- % of ordered units returned

  PROCEDURE print_sales_report;

  PROCEDURE print_low_stock_report(
    p_threshold IN NUMBER DEFAULT 5);

  PROCEDURE refresh_embeddings(
    p_refresh_all     IN BOOLEAN DEFAULT FALSE,   -- FALSE = only rows with no embedding row yet
    p_include_reviews IN BOOLEAN DEFAULT TRUE);

END report_pkg;
/

CREATE OR REPLACE PACKAGE BODY report_pkg AS

  ---------------------------------------------------------------------------
  -- PRIVATE: write one row to EMBEDDING_LOG
  ---------------------------------------------------------------------------
  -- Only log unsuccessful generation attempts here. Successful INSERT/UPDATE
  -- operations are logged automatically by TRG_BOOK_EMBEDDINGS and
  -- TRG_REVIEW_EMBEDDINGS. Source values must be BOOKS or REVIEWS.
  PROCEDURE log_embedding_failure(
    p_source_id IN NUMBER,
    p_source    IN embedding_log.source_table%TYPE) IS
  BEGIN
    INSERT INTO embedding_log
      (log_id, book_id, review_id, source_table, action,
       model_name, status, logged_at)
    VALUES
      (seq_embedding_log_id.NEXTVAL,
       CASE WHEN p_source = 'BOOKS' THEN p_source_id END,
       CASE WHEN p_source = 'REVIEWS' THEN p_source_id END,
       p_source, 'GENERATE_FAILED', catalog_pkg.c_model_name,
       'FAILED', SYSTIMESTAMP);
  END log_embedding_failure;

  ---------------------------------------------------------------------------
  -- GET_SALES_BY_CATEGORY : revenue of non-cancelled orders for one category
  ---------------------------------------------------------------------------
  FUNCTION get_sales_by_category(
    p_category_id IN categories.category_id%TYPE) RETURN NUMBER IS
    v_cat_id categories.category_id%TYPE;
    v_sales  NUMBER;
  BEGIN
    SELECT category_id INTO v_cat_id
      FROM categories
     WHERE category_id = p_category_id;

    SELECT NVL(SUM(oi.quantity * oi.unit_price), 0) INTO v_sales
      FROM order_items  oi
      JOIN books        b ON b.book_id   = oi.book_id
      JOIN orders       o ON o.order_id  = oi.order_id
      JOIN order_status s ON s.status_id = o.status_id
     WHERE b.category_id = p_category_id
       AND s.status_name <> 'CANCELLED';

    RETURN v_sales;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20030, 'Category ' || p_category_id || ' not found');
  END get_sales_by_category;

  ---------------------------------------------------------------------------
  -- GET_LOW_STOCK_COUNT : number of books below a stock threshold
  ---------------------------------------------------------------------------
  FUNCTION get_low_stock_count(
    p_threshold IN NUMBER DEFAULT 5) RETURN NUMBER IS
    v_count NUMBER;
  BEGIN
    SELECT COUNT(*) INTO v_count
      FROM books
     WHERE stock_qty < p_threshold;
    RETURN v_count;
  END get_low_stock_count;

  ---------------------------------------------------------------------------
  -- GET_RETURN_RATE : returned units / ordered units * 100 for one book
  ---------------------------------------------------------------------------
  FUNCTION get_return_rate(
    p_book_id IN books.book_id%TYPE) RETURN NUMBER IS
    v_book_id  books.book_id%TYPE;
    v_ordered  NUMBER;
    v_returned NUMBER;
  BEGIN
    SELECT book_id INTO v_book_id FROM books WHERE book_id = p_book_id;

    SELECT NVL(SUM(quantity), 0) INTO v_ordered
      FROM order_items
     WHERE book_id = p_book_id;

    SELECT NVL(SUM(r.quantity), 0) INTO v_returned
      FROM returns r
      JOIN order_items oi ON oi.order_item_id = r.order_item_id
     WHERE oi.book_id = p_book_id
       AND r.return_status <> 'Rejected';

    IF v_ordered = 0 THEN
      RETURN 0;
    END IF;
    RETURN ROUND(v_returned / v_ordered * 100, 2);
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE_APPLICATION_ERROR(-20010, 'Book ' || p_book_id || ' not found');
  END get_return_rate;

  ---------------------------------------------------------------------------
  -- PRINT_SALES_REPORT : orders and revenue per category
  --   Explicit cursor: OPEN / FETCH / CLOSE with a %ROWTYPE record
  ---------------------------------------------------------------------------
  PROCEDURE print_sales_report IS
    CURSOR c_sales IS
      SELECT c.category_name,
             COUNT(DISTINCT CASE WHEN s.status_id IS NOT NULL THEN o.order_id END) AS order_count,
             NVL(SUM(CASE WHEN s.status_id IS NOT NULL
                          THEN oi.quantity * oi.unit_price END), 0) AS revenue
        FROM categories c
        LEFT JOIN books b        ON b.category_id = c.category_id
        LEFT JOIN order_items oi ON oi.book_id    = b.book_id
        LEFT JOIN orders o       ON o.order_id    = oi.order_id
        LEFT JOIN order_status s ON s.status_id   = o.status_id
                                AND s.status_name <> 'CANCELLED'
       GROUP BY c.category_name
       ORDER BY revenue DESC, c.category_name;

    v_row   c_sales%ROWTYPE;
    v_total NUMBER := 0;
  BEGIN
    DBMS_OUTPUT.PUT_LINE('=== SALES BY CATEGORY (cancelled orders excluded) ===');
    DBMS_OUTPUT.PUT_LINE(RPAD('Category', 28) || RPAD('Orders', 10) || 'Revenue');

    OPEN c_sales;
    LOOP
      FETCH c_sales INTO v_row;
      EXIT WHEN c_sales%NOTFOUND;

      DBMS_OUTPUT.PUT_LINE(RPAD(v_row.category_name, 28) ||
                           RPAD(v_row.order_count, 10) ||
                           TO_CHAR(v_row.revenue, 'FM999,999,990.00'));
      v_total := v_total + v_row.revenue;
    END LOOP;
    CLOSE c_sales;

    DBMS_OUTPUT.PUT_LINE(RPAD('TOTAL', 38) || TO_CHAR(v_total, 'FM999,999,990.00'));
  EXCEPTION
    WHEN OTHERS THEN
      IF c_sales%ISOPEN THEN CLOSE c_sales; END IF;
      DBMS_OUTPUT.PUT_LINE('print_sales_report failed: ' || SQLERRM);
      RAISE;
  END print_sales_report;

  ---------------------------------------------------------------------------
  -- PRINT_LOW_STOCK_REPORT : books under a threshold
  --   Parameterised explicit cursor used in a cursor FOR loop
  ---------------------------------------------------------------------------
  PROCEDURE print_low_stock_report(
    p_threshold IN NUMBER DEFAULT 5) IS
    CURSOR c_low(cp_threshold NUMBER) IS
      SELECT book_id, title, stock_qty
        FROM books
       WHERE stock_qty < cp_threshold
       ORDER BY stock_qty, title;
    v_count PLS_INTEGER := 0;
  BEGIN
    DBMS_OUTPUT.PUT_LINE('=== LOW STOCK (fewer than ' || p_threshold || ' units) ===');
    FOR rec IN c_low(p_threshold) LOOP
      DBMS_OUTPUT.PUT_LINE(RPAD(rec.book_id, 8) || RPAD(SUBSTR(rec.title, 1, 45), 48) || rec.stock_qty);
      v_count := v_count + 1;
    END LOOP;

    IF v_count = 0 THEN
      DBMS_OUTPUT.PUT_LINE('No books below the threshold.');
    ELSE
      DBMS_OUTPUT.PUT_LINE(v_count || ' book(s) need restocking.');
    END IF;
  END print_low_stock_report;

  ---------------------------------------------------------------------------
  -- REFRESH_EMBEDDINGS : generate vectors in the database (ONNX model) and
  --   store them in BOOK_EMBEDDINGS / REVIEW_EMBEDDINGS. Every attempt is
  --   written to EMBEDDING_LOG; one failed row does not stop the run.
  --     book text   = title || '. ' || first 3500 characters of description
  --     review text = first 3500 characters of review_text
  --   p_refresh_all => FALSE : only books/reviews that have no embedding row
  --   p_refresh_all => TRUE  : re-embed everything (UPDATE, or INSERT if missing)
  --   Dynamic SQL keeps the package valid before the ONNX model is loaded.
  ---------------------------------------------------------------------------
  PROCEDURE refresh_embeddings(
    p_refresh_all     IN BOOLEAN DEFAULT FALSE,
    p_include_reviews IN BOOLEAN DEFAULT TRUE) IS

    v_all NUMBER := 0;

    CURSOR c_books(cp_all NUMBER) IS
      SELECT b.book_id
        FROM books b
       WHERE cp_all = 1
          OR NOT EXISTS (SELECT 1 FROM book_embeddings be WHERE be.book_id = b.book_id)
       ORDER BY b.book_id;
    v_book c_books%ROWTYPE;

    CURSOR c_reviews(cp_all NUMBER) IS
      SELECT r.review_id, r.book_id
        FROM reviews r
       WHERE r.review_text IS NOT NULL
         AND ( cp_all = 1
            OR NOT EXISTS (SELECT 1 FROM review_embeddings re WHERE re.review_id = r.review_id))
       ORDER BY r.review_id;
    v_review c_reviews%ROWTYPE;

    v_text        VARCHAR2(4000);
    v_sql_upd_b   VARCHAR2(600);
    v_sql_ins_b   VARCHAR2(600);
    v_sql_upd_r   VARCHAR2(600);
    v_sql_ins_r   VARCHAR2(600);
    v_ok          PLS_INTEGER := 0;
    v_failed      PLS_INTEGER := 0;
  BEGIN
    IF p_refresh_all THEN
      v_all := 1;
    END IF;

    v_sql_upd_b :=
      'UPDATE book_embeddings SET embedding_vector = VECTOR_EMBEDDING(' || catalog_pkg.c_model_name ||
      ' USING :t AS data), model_name = :m WHERE book_id = :id';
    v_sql_ins_b :=
      'INSERT INTO book_embeddings (book_embedding_id, book_id, model_name, embedding_vector, created_at) ' ||
      'VALUES (seq_book_embedding_id.NEXTVAL, :id, :m, VECTOR_EMBEDDING(' || catalog_pkg.c_model_name ||
      ' USING :t AS data), SYSTIMESTAMP)';
    v_sql_upd_r :=
      'UPDATE review_embeddings SET embedding_vector = VECTOR_EMBEDDING(' || catalog_pkg.c_model_name ||
      ' USING :t AS data), model_name = :m WHERE review_id = :id';
    v_sql_ins_r :=
      'INSERT INTO review_embeddings (review_embedding_id, review_id, model_name, embedding_vector, created_at) ' ||
      'VALUES (seq_review_embedding_id.NEXTVAL, :id, :m, VECTOR_EMBEDDING(' || catalog_pkg.c_model_name ||
      ' USING :t AS data), SYSTIMESTAMP)';

    -- 1) book titles + descriptions
    OPEN c_books(v_all);
    LOOP
      FETCH c_books INTO v_book;
      EXIT WHEN c_books%NOTFOUND;
      BEGIN
        SELECT title || NVL('. ' || DBMS_LOB.SUBSTR(description, 3500, 1), '')
          INTO v_text
          FROM books
         WHERE book_id = v_book.book_id;

        EXECUTE IMMEDIATE v_sql_upd_b USING v_text, catalog_pkg.c_model_name, v_book.book_id;
        IF SQL%ROWCOUNT = 0 THEN
          EXECUTE IMMEDIATE v_sql_ins_b USING v_book.book_id, catalog_pkg.c_model_name, v_text;
        END IF;

        -- Success is logged by the BOOK_EMBEDDINGS DML trigger.
        v_ok := v_ok + 1;
      EXCEPTION
        WHEN OTHERS THEN
          log_embedding_failure(v_book.book_id, 'BOOKS');
          DBMS_OUTPUT.PUT_LINE('Book ' || v_book.book_id || ' failed: ' || SQLERRM);
          v_failed := v_failed + 1;
      END;
    END LOOP;
    CLOSE c_books;

    -- 2) customer reviews
    IF p_include_reviews THEN
      OPEN c_reviews(v_all);
      LOOP
        FETCH c_reviews INTO v_review;
        EXIT WHEN c_reviews%NOTFOUND;
        BEGIN
          SELECT DBMS_LOB.SUBSTR(review_text, 3500, 1)
            INTO v_text
            FROM reviews
           WHERE review_id = v_review.review_id;

          EXECUTE IMMEDIATE v_sql_upd_r USING v_text, catalog_pkg.c_model_name, v_review.review_id;
          IF SQL%ROWCOUNT = 0 THEN
            EXECUTE IMMEDIATE v_sql_ins_r USING v_review.review_id, catalog_pkg.c_model_name, v_text;
          END IF;

          -- Success is logged by the REVIEW_EMBEDDINGS DML trigger.
          v_ok := v_ok + 1;
        EXCEPTION
          WHEN OTHERS THEN
            log_embedding_failure(v_review.review_id, 'REVIEWS');
            DBMS_OUTPUT.PUT_LINE('Review ' || v_review.review_id || ' failed: ' || SQLERRM);
            v_failed := v_failed + 1;
        END;
      END LOOP;
      CLOSE c_reviews;
    END IF;

    DBMS_OUTPUT.PUT_LINE('Embeddings generated: ' || v_ok || ', failed: ' || v_failed);
  EXCEPTION
    WHEN OTHERS THEN
      IF c_books%ISOPEN   THEN CLOSE c_books;   END IF;
      IF c_reviews%ISOPEN THEN CLOSE c_reviews; END IF;
      DBMS_OUTPUT.PUT_LINE('refresh_embeddings failed: ' || SQLERRM);
      RAISE;
  END refresh_embeddings;

END report_pkg;
/
SHOW ERRORS PACKAGE report_pkg
SHOW ERRORS PACKAGE BODY report_pkg

/* ---------------------------------------------------------------------------
   Check that everything compiled (expect no rows with status INVALID)
   --------------------------------------------------------------------------- */
SELECT object_name, object_type, status
  FROM user_objects
 WHERE object_name IN ('CATALOG_PKG', 'ORDER_PKG', 'REPORT_PKG')
 ORDER BY object_name, object_type;
