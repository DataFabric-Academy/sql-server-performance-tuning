-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 17_Lock_Hints_Demo.sql
-- เวิร์กช็อปซ้อม Locking Hints ทั้ง 2 กลุ่มของ Section 5.2 หัวข้อ 8
--   PART 0: ตรวจสภาพแวดล้อม (RCSI / ADR / Optimized Locking) — อ่านก่อนเริ่ม เพราะมีผลกับผลลัพธ์
--   PART 1: กลุ่ม lock mode — ROWLOCK บังคับล็อกระดับแถว ใต้/เกินเกณฑ์ escalation (session เดียว)
--   PART 2: กลุ่ม lock mode — PAGLOCK vs ROWLOCK เทียบ granularity ตอนอ่าน (session เดียว)
--   PART 3: กลุ่ม isolation — hint stacking: คู่ที่ข้ามแถวได้จริง (2 หน้าต่าง) และคู่ที่ขัดกัน (session เดียว)
--   PART 4: cleanup (session เดียว)
-- เดโมใช้ตาราง scratch ที่สร้าง/เก็บเอง — จบแล้วฐานข้อมูลกลับสภาพเดิม

USE AdventureWorks2025;
GO
SET NOCOUNT ON;

-- ===== PART 0: ตรวจสภาพแวดล้อม =====
SELECT name AS database_name,
       is_read_committed_snapshot_on AS rcsi,
       is_accelerated_database_recovery_on AS adr,
       is_optimized_locking_on AS optimized_locking
FROM sys.databases WHERE database_id = DB_ID();
-- บน DB ที่ optimized_locking = 1: UPDATE ที่จบ statement แล้วไม่ถือ KEY X ค้าง (เหลือ TID lock)
-- จึงไม่เห็น escalation คลาสสิก และคู่ READPAST + READCOMMITTEDLOCK ไม่ข้ามแถว — ใช้คู่กับ REPEATABLE READ แทน
-- บน DB ที่ optimized_locking = 0 (VM คลาสสิก): ทุกเดโมแสดงพฤติกรรมตรงตำราเต็มรูปแบบ
GO

-- ===== PART 1: ROWLOCK — บังคับ granularity ระดับแถว และขีดจำกัดต่อ escalation =====
-- ตาราง 12,000 แถว (เกินเกณฑ์ ~5,000 แน่นอน)
IF OBJECT_ID('dbo.DemoHints') IS NOT NULL DROP TABLE dbo.DemoHints;
CREATE TABLE dbo.DemoHints (ID INT PRIMARY KEY, Payload NVARCHAR(60));
INSERT dbo.DemoHints (ID, Payload)
SELECT TOP (12000)
    ROW_NUMBER() OVER (ORDER BY (SELECT NULL)),
    N'p' + CAST(ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS NVARCHAR(10))
FROM sys.all_objects AS a CROSS JOIN sys.schemas AS s;
GO

-- 1a) อ่าน 4,000 แถว (ใต้เกณฑ์) ใต้ REPEATABLE READ — hint บังคับ KEY granularity ได้จริง
BEGIN TRANSACTION;
    SELECT COUNT_BIG(*) FROM dbo.DemoHints WITH (ROWLOCK, REPEATABLEREAD) WHERE ID <= 4000;
    SELECT request_mode, resource_type, COUNT(*) AS lock_count, '1a) ROWLOCK อ่าน 4,000 แถว' AS test_case
    FROM sys.dm_tran_locks
    WHERE request_session_id = @@SPID AND resource_database_id = DB_ID()
    GROUP BY request_mode, resource_type ORDER BY lock_count DESC;
    -- คาดหวัง: KEY (S) 4,000 ก้อน + PAGE (IS) — ไม่มี OBJECT (S)
COMMIT TRANSACTION;
GO

-- 1b) อ่าน 12,000 แถว (เกินเกณฑ์) — escalation ยังมาแม้แปะ ROWLOCK
BEGIN TRANSACTION;
    SELECT COUNT_BIG(*) FROM dbo.DemoHints WITH (ROWLOCK, REPEATABLEREAD);
    SELECT request_mode, resource_type, COUNT(*) AS lock_count, '1b) ROWLOCK อ่าน 12,000 แถว' AS test_case
    FROM sys.dm_tran_locks
    WHERE request_session_id = @@SPID AND resource_database_id = DB_ID()
    GROUP BY request_mode, resource_type ORDER BY lock_count DESC;
    -- คาดหวัง: OBJECT (S) 1 ก้อน — KEY ถูกรวมหมด แม้มี hint
    -- บทเรียน: ROWLOCK คุม "ล็อกตั้งต้นที่ระดับไหน" ไม่ใช่ "ห้ามรวม" — ห้ามจริงใช้ LOCK_ESCALATION = DISABLE (หัวข้อ 4)
COMMIT TRANSACTION;
GO

-- ===== PART 2: PAGLOCK vs ROWLOCK — เทียบ granularity ตอนอ่าน (ใต้ REPEATABLE READ) =====
BEGIN TRANSACTION;
    SELECT COUNT_BIG(*) FROM dbo.DemoHints WITH (ROWLOCK, REPEATABLEREAD);
    SELECT request_mode, resource_type, COUNT(*) AS lock_count, '2a) ROWLOCK' AS test_case
    FROM sys.dm_tran_locks
    WHERE request_session_id = @@SPID AND resource_database_id = DB_ID()
      AND resource_type IN ('KEY', 'PAGE', 'OBJECT')
    GROUP BY request_mode, resource_type;
    -- คาดหวัง: KEY (S) จำนวนมาก (หรือ OBJECT (S) ถ้าถูก escalation รวมเมื่อยังไม่ครบ statement)

    SELECT COUNT_BIG(*) FROM dbo.DemoHints WITH (PAGLOCK, REPEATABLEREAD);
    SELECT request_mode, resource_type, COUNT(*) AS lock_count, '2b) PAGLOCK' AS test_case
    FROM sys.dm_tran_locks
    WHERE request_session_id = @@SPID AND resource_database_id = DB_ID()
      AND resource_type IN ('KEY', 'PAGE', 'OBJECT')
    GROUP BY request_mode, resource_type;
    -- คาดหวัง: PAGE (S) ไม่กี่สิบก้อน แทน KEY หลายพัน — จำนวน lock object ลดฮวบ
    --          (รันจริง: 62 ก้อนบนตาราง 12,000 แถว) แต่แถวที่ไม่ได้อ่านก็ถูกล็อกไปด้วย
COMMIT TRANSACTION;
GO

-- ===== PART 3: hint stacking =====
-- 3a) คู่ที่ข้ามแถวได้จริง — ใช้ 2 หน้าต่าง (Session A ถือ lock, Session B อ่านแบบข้าม)
--     หน้าต่าง 1 (Session A): รันบล็อกนี้แล้วปล่อยค้างไว้
BEGIN TRANSACTION;
    SELECT ID FROM dbo.DemoHints WITH (XLOCK, READCOMMITTEDLOCK) WHERE ID = 1;
    -- X lock แถว 1 ค้างจนจบ tran (hint บน SELECT ไม่โดน LAQ แปลงเป็น TID) — อย่าเพิ่ง ROLLBACK
--     หน้าต่าง 2 (Session B): รันบล็อกนี้ระหว่างที่ A ค้าง
BEGIN TRANSACTION;
    SELECT COUNT(*) AS rows_past_locked FROM dbo.DemoHints WITH (READPAST, REPEATABLEREAD);
    -- คาดหวัง: 11,999 — ข้ามแถว 1 ที่ถูก X lock (บน DB เปิด Optimized Locking ต้องใช้คู่ REPEATABLE READ
    --          เท่านั้น — คู่ READCOMMITTEDLOCK ไม่ skip ตามหมายเหตุ PART 0)
ROLLBACK TRANSACTION;
--     กลับหน้าต่าง 1: ปิด tran
-- ROLLBACK TRANSACTION;

-- 3b) คู่ขัดกันในกลุ่มเดียวกัน — engine ปัดทิ้งทันที (session เดียว)
BEGIN TRY
    SELECT TOP (1) ID FROM dbo.DemoHints WITH (NOLOCK, HOLDLOCK);
    PRINT '3b) no error (unexpected)';
END TRY
BEGIN CATCH
    PRINT '3b) incompatible hints rejected: #' + CAST(ERROR_NUMBER() AS NVARCHAR(10))
        + N' — ' + ERROR_MESSAGE();
END CATCH;
-- คาดหวัง: Msg 1047 "Conflicting locking hints specified." (Level 16)
GO

-- ===== PART 4: cleanup =====
DROP TABLE IF EXISTS dbo.DemoHints;
GO
-- ทบทวน: กลุ่ม lock mode ตัดสิน "ล็อกที่ไหน/แบบไหน" (แต่ไม่ใช่เครื่องมือห้าม escalation)
-- กลุ่ม isolation ตัดสิน "กติกาการอ่าน" และบน DB ที่เปิด Optimized Locking ให้เลือกคู่ READPAST ให้ถูก
-- รายละเอียดครบทั้ง 2 กลุ่มอยู่ใน Section 5.2 หัวข้อ 8 (README คู่ไฟล์นี้)
