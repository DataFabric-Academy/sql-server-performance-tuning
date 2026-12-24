-- MinVersion: SQL Server 2016 (13.x) · Database: AdventureWorks5 (adventureworksN ของห้องแล็บ)
-- ประกอบ README Section 8.3 หัวข้อ 4.1 — Load generator: เห็น plan ใหม่ที่ถดถอย รอบต่อรอบ
-- รันทีละ batch (SSMS: เลือก batch แล้ว F5, หรือรันไล่จากบนลงล่าง) — ไม่มีการ ALTER DATABASE ใด ๆ
-- Kill-switch: จาก session อื่นรัน CREATE TABLE ##stopload (id INT); แล้ว loop ที่กำลังวิ่งจะจบตัวเอง

USE AdventureWorks5;
GO

-- ===== [Setup] ข้อมูลเบ้: ลูกค้า 100 = 1 แถว, ลูกค้า 101 = 200,000 แถว =====
DROP PROCEDURE IF EXISTS dbo.usp_QS3_GetByCustomer;
DROP TABLE IF EXISTS dbo.QS3_LoadOrders;
GO

CREATE TABLE dbo.QS3_LoadOrders (
    OrderID    INT IDENTITY PRIMARY KEY,
    CustomerID INT NOT NULL,
    Amount     DECIMAL(10, 2) NOT NULL,
    Payload    CHAR(50) NOT NULL DEFAULT 'x'
);
INSERT INTO dbo.QS3_LoadOrders (CustomerID, Amount) VALUES (100, 500.00);
INSERT INTO dbo.QS3_LoadOrders (CustomerID, Amount)
SELECT TOP (200000) 101, 100.00 FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;
CREATE INDEX IX_QS3_Load_Customer ON dbo.QS3_LoadOrders (CustomerID);
GO

-- proc แบบ parameterized — statement ข้างในคือสิ่งที่ Query Store เก็บเป็น query_id เดียว
-- ใช้ COUNT_BIG/SUM รวมผล แทน SELECT รายแถว เพื่อไม่ให้รอบ compile จากข้อมูลพองตัวใน Phase 2 ส่งแถวเป็นแสนกลับ client
CREATE OR ALTER PROCEDURE dbo.usp_QS3_GetByCustomer @CustomerID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT COUNT_BIG(*) AS cnt, SUM(Amount) AS total_amount
    FROM dbo.QS3_LoadOrders
    WHERE CustomerID = @CustomerID;
END;
GO

-- ===== [Phase 1 — Golden] compile ครั้งแรกจากค่าหายาก (100) → NCI Seek + Key Lookup =====
DECLARE @i INT = 0, @t0 DATETIME2 = SYSDATETIME();
WHILE @i < 200 AND OBJECT_ID('tempdb..##stopload') IS NULL
BEGIN
    EXEC dbo.usp_QS3_GetByCustomer @CustomerID = 100;
    SET @i += 1;
END
SELECT CONCAT(N'Phase 1 (golden, param=100): ', @i, N' execs, ', DATEDIFF(MILLISECOND, @t0, SYSDATETIME()), N' ms') AS phase_summary;
GO

-- ===== [Phase 2 — Chaos] จำลอง batch job ยกใหญ่: ข้อมูลชั่วคราว + stats สด + compile ใหม่ =====
-- เพิ่ม CustomerID = 100 จาก 1 แถวเป็น 150,001 แถว แล้ว UPDATE STATISTICS FULLSCAN
-- → compile ใหม่เห็น est 150,001 แถว → เลือก Clustered Index Scan และ cache เป็น plan ใหม่
-- หลังจากนั้นคืนข้อมูลเดิมทันที (เหมือน batch job จบ) — แต่ stats ยังเก่าและ plan ยังค้าง
-- หมายเหตุ: บน compat 170 PSPO จะกันกรณี parameter sniffing ที่ skew รุนแรงไว้ก่อนแล้ว
-- (ทดลองจริง: compile จากค่าถี่ตรง ๆ ได้ dispatcher plan และไม่เกิด regression) —
-- แต่มันไม่กัน "plan ที่ compile จาก snapshot ข้อมูลชั่วคราว" กรณีนี้
INSERT INTO dbo.QS3_LoadOrders (CustomerID, Amount)
SELECT TOP (150000) 100, 50.00 FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;
UPDATE STATISTICS dbo.QS3_LoadOrders IX_QS3_Load_Customer WITH FULLSCAN;
EXEC sp_recompile 'dbo.usp_QS3_GetByCustomer';
EXEC dbo.usp_QS3_GetByCustomer @CustomerID = 100;
DELETE FROM dbo.QS3_LoadOrders WHERE CustomerID = 100 AND OrderID > 1;
GO

-- ===== [Phase 3 — Regressed] generator กลับมาวิ่งค่าหายาก (100) ด้วย plan ใหม่ (Scan ทุกรอบ) =====
-- ตอนนี้ CustomerID = 100 กลับมามีแถวเดียวจริง ๆ แต่ plan ที่ cache ไว้คือ Scan ทั้งตาราง
DECLARE @i INT = 0, @t0 DATETIME2 = SYSDATETIME();
WHILE @i < 200 AND OBJECT_ID('tempdb..##stopload') IS NULL
BEGIN
    EXEC dbo.usp_QS3_GetByCustomer @CustomerID = 100;
    SET @i += 1;
END
SELECT CONCAT(N'Phase 3 (regressed, param=100): ', @i, N' execs, ', DATEDIFF(MILLISECOND, @t0, SYSDATETIME()), N' ms') AS phase_summary;
GO

-- ===== [Flush + วิเคราะห์] query เดียว 2 plans — plan ใหม่ (plan_id มากกว่า) ช้ากว่าหลายร้อยถึงพันเท่า =====
EXEC sp_query_store_flush_db;
GO
DECLARE @qid BIGINT;
SELECT TOP (1) @qid = q.query_id
FROM sys.query_store_query AS q
JOIN sys.query_store_query_text AS qt ON q.query_text_id = qt.query_text_id
WHERE qt.query_sql_text LIKE '%QS3_LoadOrders%'
  AND qt.query_sql_text LIKE '%WHERE CustomerID = @CustomerID%'
  AND qt.query_sql_text NOT LIKE '%query_store%'
ORDER BY q.query_id DESC;  -- อันล่าสุด = ของ proc ที่เพิ่งสร้าง (สร้างใหม่ได้ object_id ใหม่ = query_id ใหม่)

SELECT q.query_id, p.plan_id, p.is_forced_plan,
       p.last_compile_start_time,
       SUM(rs.count_executions) AS execs,
       CAST(SUM(rs.avg_duration * rs.count_executions) / SUM(rs.count_executions) AS DECIMAL(12, 1)) AS avg_duration_us,
       CAST(SUM(rs.avg_logical_io_reads * rs.count_executions) / SUM(rs.count_executions) AS DECIMAL(12, 1)) AS avg_reads
FROM sys.query_store_query AS q
JOIN sys.query_store_plan AS p ON q.query_id = p.query_id
JOIN sys.query_store_runtime_stats AS rs ON p.plan_id = rs.plan_id
WHERE q.query_id = @qid
GROUP BY q.query_id, p.plan_id, p.is_forced_plan, p.last_compile_start_time
ORDER BY p.plan_id;
GO

-- ===== [Cleanup — รันเมื่อจบคลาส] =====
-- DROP PROCEDURE IF EXISTS dbo.usp_QS3_GetByCustomer;
-- DROP TABLE IF EXISTS dbo.QS3_LoadOrders;
