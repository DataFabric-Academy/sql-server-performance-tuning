-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 13_NonRepeatableRead_SessionB.sql
-- เดโมอาการเสียที่ 2: Non-repeatable Read — Session B (ฝั่ง writer)
-- รันในหน้าต่างที่ 2 ทีละ STEP ตามจังหวะที่ Session A PRINT นำทาง

USE AdventureWorks2025;
GO

-- ===== STEP 1: รันระหว่าง Part 1 ของ Session A (RCSI ไม่กันการแก้คั่นกลาง) =====
UPDATE Production.Product
SET ListPrice = 150.00
WHERE ProductID = 514;
-- commit ทันที (auto-commit) — แทรกกลาง transaction ที่ Session A กำลังอ่านซ้ำอยู่

-- ===== STEP 1b: รันหลัง Session A จบ Part 1 แล้ว — คืนค่าเดิมก่อนเข้า Part 2 =====
UPDATE Production.Product
SET ListPrice = 133.34
WHERE ProductID = 514;
GO

-- ===== STEP 2: รันระหว่าง Part 2 ของ Session A (REPEATABLE READ ยังถือ S lock) =====
SET LOCK_TIMEOUT 3000;   -- จำกัดเวลารอ 3 วินาที
UPDATE Production.Product
SET ListPrice = 150.00
WHERE ProductID = 514;
-- คาดหวัง: ค้างรอ 3 วินาที (wait_type = LCK_M_X) แล้วติด Msg 1222
--          trade-off ชัดเจน: กัน non-repeatable read ได้ แต่ writer ต้องรอ
GO

-- ===== STEP 3: รันหลัง Session A COMMIT แล้ว — update ผ่านปกติ และเคลียร์ค่า =====
SET LOCK_TIMEOUT -1;   -- คืนค่า default (รอ lock ไม่จำกัด)
UPDATE Production.Product
SET ListPrice = 150.00
WHERE ProductID = 514;

UPDATE Production.Product
SET ListPrice = 133.34
WHERE ProductID = 514;   -- เคลียร์กลับสู่ค่าตั้งต้น

SELECT ProductID, ListPrice FROM Production.Product WHERE ProductID = 514;   -- ยืนยัน 133.34
