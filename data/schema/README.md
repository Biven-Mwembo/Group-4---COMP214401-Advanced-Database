# COMP214 — Online Bookstore Database

Oracle SQL and PL/SQL installation scripts for the COMP214 Advanced Database Concepts eCommerce bookstore group project. The database combines relational bookstore operations with Oracle AI Vector Search.

## Files and execution order

Run the numbered SQL scripts **in ascending order**. The numbers are intentional and reflect dependencies between scripts.

| Order | File | Purpose |
|---|---|---|
| 1 | `1_COMP214_Create_Tables_v5.1.sql` | Creates the 14 bookstore tables, including primary and foreign keys, integrity constraints, `ORDERS.DELIVERED_DATE`, and the sequences used for generated identifiers. |
| 2 | `2_COMP214_Master_Seed_v5.1.sql` | Loads the initial 897 sample records, including books, authors, customers, orders, order items, returns, and reviews. Includes synthetic delivery dates for delivered orders. |
| 3 | `3_COMP214_Create_Indexes_v5.1.sql` | Creates 14 additional B-tree indexes for relational joins and searches, including composite and function-based indexes. |
| 4 | `4_COMP214_Create_Triggers_v5.1.sql` | Creates eight triggers for auditing, embedding-change tracking, inventory adjustments, and order-status enforcement. Runs **after** seeding so historical order-item inserts do not deduct inventory again. |
| 5 | `5_COMP214_Populate_Embeddings_v5.1.sql` | Generates and stores vector embeddings for book descriptions and review text using the Oracle embedding model `ALL_MINILM_L12_V2`. |
| 6 | `6_COMP214_Create_Vector_Indexes_v5.1.sql` | Creates two HNSW cosine-distance indexes on `BOOK_EMBEDDINGS` and `REVIEW_EMBEDDINGS`, after vectors have been populated. Requires sufficient vector memory. |
| 7 | `7_COMP214_Packages_v5.1.sql` | Creates the `CATALOG_PKG`, `ORDER_PKG`, and `REPORT_PKG` PL/SQL package specifications and bodies. Includes order processing, reporting, and delivery-based return handling. |
| — | `Master_Install.sql` | Optional convenience script to execute scripts 1–7 in sequence and, if configured, spool an installation log. It does not replace the individual SQL files. |

## Requirements

- Oracle database version and configuration supporting the `VECTOR` data type, `VECTOR_EMBEDDING`, and HNSW indexing (used with Oracle AI Database / Oracle 26ai in this project).
- An Oracle schema with privileges and quota sufficient to create the required objects.
- The `ALL_MINILM_L12_V2` embedding model **loaded and accessible to the installing schema** before script 5 executes.
- Adequate vector memory for HNSW index creation in script 6.
- Oracle SQL Developer or a compatible Oracle SQL script client.

## Installation

1. Connect to a **fresh or disposable project schema**. Do **not** rerun the full installation against the team's populated shared schema.
2. Open `Master_Install.sql` in Oracle SQL Developer and execute it using **F5 (Run Script)**. Alternatively, execute scripts `1` through `7` individually using F5 in the order listed above.
3. If the master script uses `@@` to include other scripts, keep all SQL files in the same folder or adjust the paths.
4. Review script output and confirm that all packages and triggers compile without errors.
5. Preserve the execution log as evidence of installation; run separate functional tests and capture the trigger screenshots required by the assignment.

> **Caution:** `CREATE`, `ALTER`, and data-modification statements affect the connected database. `SPOOL` itself only saves output, but running the installer again can conflict with existing objects or modify shared data.

## Expected project inventory

| Object/data | Expected |
|---|---:|
| Bookstore tables | 14 |
| Initial seeded rows | 897 |
| Sequences | 13 |
| Explicit B-tree indexes | 14 |
| HNSW vector indexes | 2 |
| Triggers | 8 |
| PL/SQL packages | 3 |
| Book embeddings after population | 100 |
| Review embeddings after population | 150 |

Primary-key and UNIQUE constraints may create additional supporting indexes automatically. Database system-generated objects are not included in the project inventory above.

## Verification queries

```sql
-- Package and trigger compilation status
SELECT OBJECT_NAME, OBJECT_TYPE, STATUS
FROM USER_OBJECTS
WHERE OBJECT_TYPE IN ('PACKAGE', 'PACKAGE BODY', 'TRIGGER')
ORDER BY OBJECT_TYPE, OBJECT_NAME;

-- Compilation errors (expected: no rows)
SELECT NAME, TYPE, LINE, POSITION, TEXT
FROM USER_ERRORS
ORDER BY NAME, SEQUENCE;

-- Stored embedding counts
SELECT 'BOOK_EMBEDDINGS' AS SOURCE, COUNT(*) AS ROW_COUNT
FROM BOOK_EMBEDDINGS
UNION ALL
SELECT 'REVIEW_EMBEDDINGS', COUNT(*)
FROM REVIEW_EMBEDDINGS;
```