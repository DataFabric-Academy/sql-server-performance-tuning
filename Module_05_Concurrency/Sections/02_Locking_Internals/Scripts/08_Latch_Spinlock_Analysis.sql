-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025

-- 08_Latch_Spinlock_Analysis.sql
-- Source: Adapted from phakkhaphong/SQL-Server-Performance/Lock
-- Purpose: Advanced troubleshooting for Latch (Memory protection) and Spinlock (Low-level structure) contention.
-- WARNING: This script uses DBCC SQLPERF to clear stats and WAITFOR DELAY. Use in Test/Lab only.

/* ================================================================================================
   PART 1: LATCH ANALYSIS
   Latches protect internal memory structures (Buffer Pages, Hash Tables).
   High latch waits often indicate "Hot Pages" (e.g., PFS/GAM contention in TempDB).
   ================================================================================================ */

PRINT 'Starting Latch Analysis...';

-- Reset stats (Optional: specific to session/lab environment)
-- DBCC SQLPERF('sys.dm_os_latch_stats', CLEAR); 

IF OBJECT_ID('tempdb..#LatchStats_Snapshot1') IS NOT NULL DROP TABLE #LatchStats_Snapshot1;

-- Snapshot 1
SELECT
	latch_class
,	waiting_requests_count
,	wait_time_ms
,	max_wait_time_ms
,	GETDATE() AS capture_time
INTO #LatchStats_Snapshot1
FROM sys.dm_os_latch_stats;

-- Wait 5 Seconds (Reduced from 5 mins for Lab purpose)
WAITFOR DELAY '00:00:05';

-- Snapshot 2 & Compare
WITH LatchStats_Snapshot2 AS (
	SELECT
		latch_class
	,	waiting_requests_count
	,	wait_time_ms
	,	max_wait_time_ms
	FROM sys.dm_os_latch_stats
)
SELECT TOP 10
	s2.latch_class
,	(s2.waiting_requests_count - s1.waiting_requests_count) AS delta_waits
,	(s2.wait_time_ms - s1.wait_time_ms) AS delta_wait_time_ms
,	CASE WHEN (s2.waiting_requests_count - s1.waiting_requests_count) > 0
		THEN (s2.wait_time_ms - s1.wait_time_ms) * 1.0 / (s2.waiting_requests_count - s1.waiting_requests_count)
		ELSE 0 END AS avg_wait_time_ms
,	s2.max_wait_time_ms AS current_max_wait_time_ms
FROM #LatchStats_Snapshot1 s1
INNER JOIN LatchStats_Snapshot2 s2 ON s1.latch_class = s2.latch_class
WHERE (s2.wait_time_ms - s1.wait_time_ms) > 0
ORDER BY delta_wait_time_ms DESC;
GO

/* ================================================================================================
   PART 2: SPINLOCK ANALYSIS
   Spinlocks are lightweight locks for CPU-level protection.
   High collisions indicate CPU pressure and hot code paths (e.g., LOCK_HASH, OPT_IDX_STATS).
   ================================================================================================ */

PRINT 'Starting Spinlock Analysis...';

IF OBJECT_ID('tempdb..#SpinlockStats_Snapshot1') IS NOT NULL DROP TABLE #SpinlockStats_Snapshot1;

-- Snapshot 1
SELECT
	name
,	collisions
,	spins
,	spins_per_collision
,	sleep_time
,	backoffs
,	GETDATE() AS capture_time
INTO #SpinlockStats_Snapshot1
FROM sys.dm_os_spinlock_stats;

-- Wait 5 Seconds
WAITFOR DELAY '00:00:05';

-- Snapshot 2 & Compare
WITH SpinlockStats_Snapshot2 AS (
	SELECT
		name
	,	collisions
	,	spins
	,	spins_per_collision
	,	sleep_time
	,	backoffs
	FROM sys.dm_os_spinlock_stats
)
SELECT TOP 10
	s2.name AS spinlock_name
,	(s2.collisions - s1.collisions) AS delta_collisions
,	(s2.spins - s1.spins) AS delta_spins
,	(s2.backoffs - s1.backoffs) AS delta_backoffs
FROM #SpinlockStats_Snapshot1 s1
INNER JOIN SpinlockStats_Snapshot2 s2 ON s1.name = s2.name
WHERE (s2.collisions - s1.collisions) > 0
ORDER BY delta_backoffs DESC, delta_collisions DESC;
GO

/* ================================================================================================
   PART 3: COLD-READ IO LATCH DEMO (PAGEIOLATCH_SH) — 2 query windows
   Purpose: catch PAGEIOLATCH_SH live while a page is being read from disk into the buffer pool.
   NOTE: DBCC DROPCLEANBUFFERS requires sysadmin — run on the lab VM / trainer server only.
   ================================================================================================ */

-- ===== Window 1 (Session A): run this whole block, then quickly switch to Window 2 =====
/*
USE AdventureWorks2025;   -- adjust DB name to your environment
GO
CHECKPOINT;               -- flush dirty pages of this DB so DROPCLEANBUFFERS can drop them
DBCC DROPCLEANBUFFERS;    -- empty the buffer pool -> next reads come from disk (cold read)
GO
-- Rescan ~30 times to keep the disk-read window open a few seconds
DECLARE @i INT = 0, @c BIGINT;
WHILE @i < 30
BEGIN
    SELECT @c = COUNT_BIG(*) FROM Sales.SalesOrderDetail;
    SET @i += 1;
END
SELECT @c AS total_rows_scanned;
*/

-- ===== Window 2 (Session B): run this WHILE Window 1 is scanning =====
/*
-- จับ wait สดระหว่างที่ Window 1 อ่านจาก disk
SELECT r.session_id, r.wait_type, r.wait_time_ms, r.wait_resource
FROM sys.dm_exec_requests AS r
WHERE r.wait_type LIKE 'PAGEIOLATCH%';
-- คาดหวัง: เห็น wait_type = PAGEIOLATCH_SH พร้อม wait_resource รูปแบบ dbid:fileid:pageid

-- ถ้าอยากจับต่อเนื่อง เปลี่ยนเป็น loop (กด Ctrl+C หยุดเมื่อพอ):
WHILE 1 = 1
    SELECT wait_type, wait_time_ms, wait_resource
    FROM sys.dm_exec_requests
    WHERE wait_type LIKE 'PAGEIOLATCH%';
*/

-- ===== Step 3: decode wait_resource "dbid:fileid:pageid" -> object name =====
-- เอาค่าจาก wait_resource ข้างบนมาแทนตัวเลข (ตัวอย่าง 5:3:12047 = dbid 5, fileid 3, pageid 12047)
/*
SELECT OBJECT_SCHEMA_NAME(p.object_id, 5) + N'.' + OBJECT_NAME(p.object_id, 5) AS object_name,
       bd.page_type, au.type_desc AS allocation_unit
FROM sys.dm_os_buffer_descriptors AS bd
JOIN sys.allocation_units AS au ON au.allocation_unit_id = bd.allocation_unit_id
LEFT JOIN sys.partitions AS p ON p.partition_id = au.container_id
WHERE bd.database_id = 5 AND bd.file_id = 3 AND bd.page_id = 12047;
*/
GO
