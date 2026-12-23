-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 12_NonRepeatableRead_SessionA.sql
-- เดโมอาการเสียที่ 2: Non-repeatable Read — Session A (ฝั่ง reader อ่านซ้ำใน transaction เดียว)
-- Part 1: READ COMMITTED (บน RCSI) → อ่านแถวเดิม 2 ครั้งได้ค่าต่างกัน = non-repeatable read เกิดได้
-- Part 2: REPEATABLE READ → อ่านซ้ำได้ค่าเดิมเสมอ แต่แลกกับ writer ต้องรอ lock
-- ลำดับการรัน (สลับกับ 13_NonRepeatableRead_SessionB.sql):
--   1) รัน Part 1 แล้วรีบรัน 13_... STEP 1 ในอีกหน้าต่าง
--   2) Session A จบ Part 1 แล้ว → ให้ Session B รัน STEP 1b (คืนค่า)
--   3) รัน Part 2 แล้วรีบรัน 13_... STEP 2 → B จะติด Msg 1222
--   4) Session A จบ Part 2 แล้ว → ให้ Session B รัน STEP 3 (ยืนยัน + เคลียร์ค่า)

USE AdventureWorks2025;
GO
SET NOCOUNT ON;

-- ===== Part 1: READ COMMITTED (RCSI) — consistency ระดับ statement เท่านั้น =====
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
BEGIN TRANSACTION;
    SELECT ProductID, ListPrice FROM Production.Product WHERE ProductID = 514;   -- ครั้งที่ 1: 133.34
    PRINT 'Part 1: รอ 6 วินาที — รีบรัน 13_NonRepeatableRead_SessionB.sql STEP 1 ตอนนี้';
    WAITFOR DELAY '00:00:06';
    SELECT ProductID, ListPrice FROM Production.Product WHERE ProductID = 514;   -- ครั้งที่ 2: 150.00 <- ค่าเปลี่ยน!
COMMIT TRANSACTION;
-- คาดหวัง: สอง SELECT ใน tran เดียวได้ค่าต่างกัน (133.34 -> 150.00) = Non-repeatable Read เกิดได้แม้เปิด RCSI
--          เพราะ RCSI ให้ snapshot ใหม่ต่อ 1 statement ไม่ใช่ต่อ 1 transaction

-- ===== Part 2: REPEATABLE READ — ถือ S lock ตลอด transaction =====
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN TRANSACTION;
    SELECT ProductID, ListPrice FROM Production.Product WHERE ProductID = 514;   -- 133.34 (ถือ S lock ค้างไว้)
    PRINT 'Part 2: รอ 8 วินาที — รัน 13_NonRepeatableRead_SessionB.sql STEP 2 ตอนนี้ (ฝั่ง B จะติด Msg 1222)';
    WAITFOR DELAY '00:00:08';
    SELECT ProductID, ListPrice FROM Production.Product WHERE ProductID = 514;   -- 133.34 เสมอ (repeatable จริง)
COMMIT TRANSACTION;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- คืน default ของ session
