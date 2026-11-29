/* ============================================================
   Data-quality checks template (T-SQL)
   The gate I run after a load and before a publish: a set of
   small, cheap checks that fail loudly instead of letting a bad
   load land on someone's dashboard at 7 AM.

   How I use it: point the checks at the staging / warehouse
   tables for the load, run it as a step in the SSIS package or
   the ADF pipeline, and fail the pipeline if any row lands in
   #dq_results with rows_failed > 0. A check that never fails is
   a check that isn't checking anything — tune the thresholds
   per table, don't just copy the defaults.

   Naming: replace dbo.YourTable / key_column with the real
   table and key for each load. The checks are written to be
   generic on purpose — the pattern is the point.
   ============================================================ */

-- One row per check. Anything with rows_failed > 0 is a failure.
CREATE TABLE #dq_results
(
    check_name    VARCHAR(100) NOT NULL,
    rows_checked  BIGINT       NOT NULL,
    rows_failed   BIGINT       NOT NULL,
    checked_at    DATETIME2    NOT NULL DEFAULT SYSUTCDATETIME()
);

-- 1. Row-count sanity: the load brought roughly what the source
--    promised. A sudden 0 or a sudden 10x both mean "stop".
--    Set @expected_min / @expected_max from the source count or
--    from the previous load's count with a tolerance band.
DECLARE @row_count BIGINT = (SELECT COUNT(*) FROM dbo.YourTable);
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'row_count_in_expected_range', @row_count,
       CASE WHEN @row_count BETWEEN 1 AND 10000000 THEN 0 ELSE 1 END;

-- 2. No NULLs in the business key. A NULL key is a row that can
--    never join to anything — it will silently vanish from every
--    report built on the fact table.
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'business_key_not_null',
       (SELECT COUNT(*) FROM dbo.YourTable),
       (SELECT COUNT(*) FROM dbo.YourTable WHERE key_column IS NULL);

-- 3. No duplicate business keys in a dimension. Two rows for the
--    same customer means every join fans out and every total
--    doubles — and the numbers still look plausible.
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'business_key_unique',
       (SELECT COUNT(*) FROM dbo.YourTable),
       (SELECT COUNT(*) FROM
           (SELECT key_column FROM dbo.YourTable
            GROUP BY key_column HAVING COUNT(*) > 1) d);

-- 4. No orphaned fact rows: every fact's foreign key resolves to
--    a dimension row. Orphans are the classic "revenue dropped
--    3% after the load and nobody knows why".
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'fact_keys_resolve_to_dimension',
       (SELECT COUNT(*) FROM dbo.YourFact),
       (SELECT COUNT(*) FROM dbo.YourFact f
        LEFT JOIN dbo.YourDimension d
          ON d.key_column = f.key_column
        WHERE d.key_column IS NULL);

-- 5. No negative amounts where negatives are impossible. A
--    negative quantity or a negative price is almost always a
--    source extract error or a sign flipped in the ETL, not a
--    real refund — refunds have their own transaction type.
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'amounts_not_negative',
       (SELECT COUNT(*) FROM dbo.YourFact),
       (SELECT COUNT(*) FROM dbo.YourFact
        WHERE quantity < 0 OR unit_price < 0);

-- 6. Freshness: the newest row in the table is as recent as the
--    load promised. A load that "succeeded" with yesterday's
--    data is worse than a load that failed — it looks fine.
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'data_is_fresh',
       1,
       CASE WHEN (SELECT MAX(load_date) FROM dbo.YourTable)
                 >= CAST(GETDATE() AS DATE) THEN 0 ELSE 1 END;

-- 7. Reconciliation: the total that matters agrees with the
--    source. Pick one number the business actually checks —
--    total revenue, total orders — and compare it, not the row
--    count. Row counts match while totals drift more often than
--    anyone admits. Set both values from the source system (or
--    the previous load) before running.
DECLARE @source_revenue_total DECIMAL(18,2) = 0;  -- from source
DECLARE @tolerance DECIMAL(18,2) = 0.01;          -- allowed drift
INSERT INTO #dq_results (check_name, rows_checked, rows_failed)
SELECT 'revenue_total_reconciles',
       1,
       CASE WHEN ABS(
           (SELECT SUM(line_total) FROM dbo.YourFact)
           - @source_revenue_total) <= @tolerance THEN 0 ELSE 1 END;

-- The verdict: fail the pipeline if anything failed.
SELECT check_name, rows_checked, rows_failed, checked_at
FROM #dq_results
ORDER BY rows_failed DESC, check_name;

IF EXISTS (SELECT 1 FROM #dq_results WHERE rows_failed > 0)
    THROW 50001, 'Data-quality gate failed: see #dq_results.', 1;

DROP TABLE #dq_results;

/* What this template deliberately leaves out:
   - Business-rule checks (valid status codes, plausible ranges
     for a specific domain). Those belong in a per-table section
     written with the business, not in a generic gate.
   - Profiling checks (distinct counts, distributions). Useful
     for investigating a failure, but too noisy as a pass/fail
     gate — a distribution can shift legitimately.
   - Alerting. The THROW fails the pipeline; what pages someone
     is the orchestrator's job (ADF alert, SSIS event handler),
     not the SQL's.
*/
