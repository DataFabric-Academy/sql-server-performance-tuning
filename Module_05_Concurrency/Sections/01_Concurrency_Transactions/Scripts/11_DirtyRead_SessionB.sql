-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 11_DirtyRead_SessionB.sql
-- เดโมอาการเสียที่ 1: Dirty Read — Session B (ฝั่ง reader)
-- รันในหน้าต่างที่ 2 (New Query) "ระหว่างที่ Session A ยังค้าง WAITFOR อยู่" (ประมาณ 3 วินาทีหลังเริ่ม Session A)
-- รันทีละ STEP (ลากเลือกบล็อกคำสั่งแล้วกด F5) เพื่อเห็นผลทีละคำสั่ง

USE AdventureWorks2025;
GO
SET LOCK_TIMEOUT 3000;   -- จำกัดเวลารอ lock สูงสุด 3 วินาที/คำสั่ง กันหน้าต่างค้างนาน

-- ===== STEP 1: READ UNCOMMITTED — ไม่ขอ Shared lock เลย =====
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
SELECT ProductID, ListPrice
FROM Production.Product
WHERE ProductID = 514;
-- คาดหวัง: เห็น 123.45 ทันที = Dirty Read (เทียบเท่าการใช้ hint WITH (NOLOCK))

-- ===== STEP 2: READ COMMITTED บน DB ที่เปิด RCSI =====
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT ProductID, ListPrice
FROM Production.Product
WHERE ProductID = 514;
-- คาดหวัง: เห็น 133.34 ทันที (ค่า commit ล่าสุด) — RCSI อ่านจาก version store แทนการรอ lock

-- ===== STEP 3: จำลอง READ COMMITTED แบบ pessimistic (พฤติกรรมก่อนยุค RCSI) =====
SELECT ProductID, ListPrice
FROM Production.Product WITH (READCOMMITTEDLOCK)
WHERE ProductID = 514;
-- คาดหวัง: ค้างรอ 3 วินาที (wait_type = LCK_M_S ถ้าส่องจาก session ที่สาม) แล้วติด
--          Msg 1222 "Lock request time out period exceeded" — เพราะต้องรอ X lock ของ Session A

SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- คืน default ของ session
