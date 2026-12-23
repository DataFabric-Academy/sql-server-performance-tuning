-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 08_Filtered_Statistics.sql
-- LAB: Filtered Statistics — สถิติเฉพาะ subset ที่ histogram 200 ช่วงของทั้งตารางมองไม่เห็น
-- เทียบ EstimatedRows ของ query เดียวกัน ก่อน/หลังสร้าง filtered statistics
-- เดโมใช้ตาราง scratch ที่สร้าง/เก็บเอง — จบแล้วฐานข้อมูลกลับสภาพเดิม

USE AdventureWorks2025;
GO
SET NOCOUNT ON;

-- ===== PART 1: SETUP — สร้างตารางยุคที่ยังมีแต่ CLOSED แล้วสร้าง statistics FULLSCAN =====
IF OBJECT_ID('dbo.DemoFilteredStats') IS NOT NULL DROP TABLE dbo.DemoFilteredStats;
CREATE TABLE dbo.DemoFilteredStats (ID INT IDENTITY PRIMARY KEY, Status NVARCHAR(10) NOT NULL, Amount MONEY);
INSERT dbo.DemoFilteredStats (Status, Amount)
SELECT TOP (100000) 'CLOSED', 1.0 FROM sys.all_objects AS a CROSS JOIN sys.schemas AS s;

CREATE STATISTICS st_Status_Full ON dbo.DemoFilteredStats (Status) WITH FULLSCAN;
-- ยุคนี้ histogram ถูกต้องสมบูรณ์ (มีแต่ CLOSED)
GO

-- ===== PART 2: เวลาผ่านไป — app เพิ่ม subset OPEN 50 แถว (น้อยกว่าเกณฑ์ auto-update มาก) =====
INSERT dbo.DemoFilteredStats (Status, Amount)
SELECT TOP (50) 'OPEN', 1.0 FROM sys.all_objects;
GO

-- ===== PART 3: BASELINE — query ของ app ถาม subset ใหม่ เปิด STATISTICS PROFILE ดู EstimateRows =====
-- (ก) ระบบเก่าที่ยังใช้ Legacy CE (compatibility level < 120) — เดา 1 แถวสำหรับค่านอก histogram (หัวข้อ 5.1)
SET STATISTICS PROFILE ON;
SELECT COUNT_BIG(*) FROM dbo.DemoFilteredStats WHERE Status = 'OPEN'
OPTION (USE HINT('FORCE_LEGACY_CARDINALITY_ESTIMATION'));
SET STATISTICS PROFILE OFF;
-- (ข) New CE (default รุ่นใหม่) — อาจเดาได้ใกล้เคียงจาก heuristic แถวที่เพี้ยนล่าสุด
SET STATISTICS PROFILE ON;
SELECT COUNT_BIG(*) FROM dbo.DemoFilteredStats WHERE Status = 'OPEN';
SET STATISTICS PROFILE OFF;
-- คาดหวัง: (ก) EstimateRows = 1 ทั้งที่ ActualRows = 50 — นี่คือเคสที่ filtered statistics เข้ามาแก้
--          (ข) อาจ ~50 จาก heuristic — เคสจริงที่พลาดโหดคือ subset มีมาก่อนแล้วโตภายหลัง (แล็บ Ex3)
GO

-- ===== PART 4: ทางแก้ — filtered statistics อ่านครบเฉพาะ subset =====
CREATE STATISTICS st_Status_Open ON dbo.DemoFilteredStats (Status)
    WHERE Status = 'OPEN' WITH FULLSCAN;
GO

SET STATISTICS PROFILE ON;
SELECT COUNT_BIG(*) FROM dbo.DemoFilteredStats WHERE Status = 'OPEN'
OPTION (USE HINT('FORCE_LEGACY_CARDINALITY_ESTIMATION'));
SET STATISTICS PROFILE OFF;
-- คาดหวัง: EstimateRows = 50 ตรงเป๊ะ แม้คุมอยู่บน Legacy CE — เพราะ histogram ของ filtered stats
--          มี OPEN อยู่จริง ไม่ต้องพึ่ง heuristic — optimizer ใช้ filtered stats เมื่อ predicate
--          ของ query อยู่ภายใต้ filter
GO

-- ===== PART 5: ตรวจ metadata — filter ถูกจดไว้ใน sys.stats =====
SELECT s.name, s.filter_definition, sp.rows AS stats_rows, sp.last_updated
FROM sys.stats AS s
CROSS APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
WHERE s.object_id = OBJECT_ID('dbo.DemoFilteredStats');
-- คาดหวัง 2 แถว:
--   st_Status_Full : stats_rows = 100,050 (ทั้งตาราง)
--   st_Status_Open : stats_rows = 50 (เฉพาะ subset), filter_definition = ([Status]='OPEN')
GO

-- ===== PART 5: (โบนัส) คู่กับ Filtered Index — สร้าง index แล้วได้ filtered statistics อัตโนมัติ =====
CREATE INDEX IX_DemoFilteredStats_Open ON dbo.DemoFilteredStats (Amount) WHERE Status = 'OPEN';
GO

-- ตรวจ: engine สร้าง filtered statistics ให้อัตโนมัติ ชื่อ = ชื่อ index, filter เดียวกัน, FULLSCAN เฉพาะ subset
SELECT s.name, s.filter_definition, sp.rows AS stats_rows, sp.rows_sampled,
       CASE WHEN sp.rows = sp.rows_sampled THEN 'FULLSCAN' ELSE 'SAMPLED' END AS scan_type
FROM sys.stats AS s
CROSS APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS sp
WHERE s.object_id = OBJECT_ID('dbo.DemoFilteredStats');
-- คาดหวัง: แถวใหม่ IX_DemoFilteredStats_Open — filter ([Status]='OPEN'), rows = 50 = rows_sampled
GO

SET STATISTICS PROFILE ON;
SELECT COUNT_BIG(*) FROM dbo.DemoFilteredStats WITH (INDEX(IX_DemoFilteredStats_Open)) WHERE Status = 'OPEN' OPTION (RECOMPILE);
SET STATISTICS PROFILE OFF;
-- คาดหวัง: plan อ่านจาก filtered index (เล็กมาก) ด้วย estimate ที่แม่นจาก filtered statistics
--          (ลอง DROP STATISTICS st_Status_Open แล้วรันซ้ำเทียบ — index ยังมี auto filtered stats ของตัวเองให้)
GO

-- ===== PART 6: CLEANUP (DROP STATISTICS ไม่รองรับ IF EXISTS — ตรวจด้วย sys.stats ก่อน) =====
IF EXISTS (SELECT 1 FROM sys.stats WHERE object_id = OBJECT_ID('dbo.DemoFilteredStats') AND name = 'st_Status_Open')
    DROP STATISTICS dbo.DemoFilteredStats.st_Status_Open;
DROP TABLE IF EXISTS dbo.DemoFilteredStats;
GO
-- อ่านต่อ: [Section 6.1 หัวข้อ 7.3](../README.md) — ที่มา ข้อจำกัด และกรณีใช้จริง
