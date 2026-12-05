/* ============================================================
   Incremental load with a watermark — SQL Server / T-SQL
   ------------------------------------------------------------
   The pattern I use whenever a source table is too big to reload
   in full: keep a small control table holding the high-water mark
   (the last loaded timestamp), and on each run pull only rows
   newer than the mark. This is the same shape I build in ADF
   (Lookup + Copy with a watermark parameter) and in SSIS
   (a control-table lookup feeding a data flow); here it's the
   plain-SQL version so the logic is readable in one file.

   Assumptions:
   - Source table has a reliable, monotonically increasing
     ModifiedDate (or an identity / rowversion column).
     If the source has no such column, this pattern does not
     apply — you need a full load or a change-tracking feed.
   - Late-arriving updates are handled by re-reading a small
     overlap window (see the @OverlapMinutes parameter).
   ============================================================ */

-- 1. Control table: one row per feed. Create once.
IF OBJECT_ID('etl.LoadWatermark', 'U') IS NULL
BEGIN
    CREATE TABLE etl.LoadWatermark (
        FeedName       NVARCHAR(100) NOT NULL PRIMARY KEY,
        Watermark      DATETIME2(3)  NOT NULL,
        LastRunAt      DATETIME2(3)  NOT NULL,
        LastRowCount   INT           NOT NULL DEFAULT 0,
        LastRunStatus  NVARCHAR(20)  NOT NULL DEFAULT 'Succeeded'
    );
END
GO

-- Seed the watermark for a new feed: start from the beginning
-- (or from a chosen cutover date for a large history).
IF NOT EXISTS (SELECT 1 FROM etl.LoadWatermark WHERE FeedName = 'SalesOrders')
BEGIN
    INSERT INTO etl.LoadWatermark (FeedName, Watermark, LastRunAt)
    VALUES ('SalesOrders', '1900-01-01', SYSUTCDATETIME());
END
GO

-- 2. The load. Run this on schedule (SQL Agent, ADF, or SSIS).
DECLARE @FeedName       NVARCHAR(100) = 'SalesOrders';
DECLARE @OverlapMinutes INT           = 60;   -- re-read the last hour
                                                    -- to catch late updates
DECLARE @OldWatermark   DATETIME2(3);
DECLARE @NewWatermark   DATETIME2(3);
DECLARE @RowCount       INT;

SELECT @OldWatermark = Watermark
FROM etl.LoadWatermark
WHERE FeedName = @FeedName;

-- New high-water mark: the latest ModifiedDate in the source.
-- Computed BEFORE the load so rows arriving mid-run are picked
-- up next time instead of being skipped.
SELECT @NewWatermark = MAX(ModifiedDate)
FROM src.SalesOrders;

IF @NewWatermark IS NULL OR @NewWatermark <= @OldWatermark
BEGIN
    -- Nothing new. Still record the run so the control table
    -- shows the feed is alive, not abandoned.
    UPDATE etl.LoadWatermark
    SET LastRunAt = SYSUTCDATETIME(), LastRowCount = 0
    WHERE FeedName = @FeedName;
    RETURN;
END

BEGIN TRY
    BEGIN TRANSACTION;

    -- Pull only the delta, with the overlap window for late rows.
    -- MERGE handles both new rows and updates to existing ones.
    MERGE INTO dbo.FactSales AS tgt
    USING (
        SELECT OrderID, OrderDate, CustomerID, ProductID,
               Quantity, UnitPrice, ModifiedDate
        FROM src.SalesOrders
        WHERE ModifiedDate > DATEADD(MINUTE, -@OverlapMinutes, @OldWatermark)
          AND ModifiedDate <= @NewWatermark
    ) AS src
        ON tgt.OrderID = src.OrderID
    WHEN MATCHED THEN
        UPDATE SET OrderDate    = src.OrderDate,
                   CustomerID   = src.CustomerID,
                   ProductID    = src.ProductID,
                   Quantity     = src.Quantity,
                   UnitPrice    = src.UnitPrice,
                   ModifiedDate = src.ModifiedDate
    WHEN NOT MATCHED THEN
        INSERT (OrderID, OrderDate, CustomerID, ProductID,
                Quantity, UnitPrice, ModifiedDate)
        VALUES (src.OrderID, src.OrderDate, src.CustomerID, src.ProductID,
                src.Quantity, src.UnitPrice, src.ModifiedDate);

    SET @RowCount = @@ROWCOUNT;

    -- Advance the watermark ONLY after the load commits cleanly.
    UPDATE etl.LoadWatermark
    SET Watermark     = @NewWatermark,
        LastRunAt     = SYSUTCDATETIME(),
        LastRowCount  = @RowCount,
        LastRunStatus = 'Succeeded'
    WHERE FeedName = @FeedName;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

    -- The watermark does NOT advance on failure, so the next run
    -- retries the same window. Record the failure for monitoring.
    UPDATE etl.LoadWatermark
    SET LastRunAt     = SYSUTCDATETIME(),
        LastRowCount  = 0,
        LastRunStatus = 'Failed'
    WHERE FeedName = @FeedName;

    THROW;
END CATCH
GO

/* Notes from use:
   - The watermark must come from a column the source actually
     maintains. A "last updated" column that only some ETL jobs
     populate will silently miss rows — verify it against a full
     count the first few runs.
   - Deletes in the source are invisible to this pattern. If the
     source hard-deletes, pair this with a periodic full
     reconciliation (row counts + a checksum on keys) or use
     soft deletes.
   - Keep the overlap window honest: 60 minutes covers the usual
     late-arriving correction, but if your source system posts
     adjustments days later, widen it — the cost is re-processing
     a small slice, not a full load.
*/
