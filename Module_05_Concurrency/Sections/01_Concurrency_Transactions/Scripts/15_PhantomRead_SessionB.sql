-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 15_PhantomRead_SessionB.sql
-- เดโมอาการเสียที่ 3: Phantom Read — Session B (ฝั่ง writer INSERT แถวใหม่)
-- รันในหน้าต่างที่ 2 ทีละ STEP ตามจังหวะที่ Session A PRINT นำทาง

USE AdventureWorks2025;
GO
SET LOCK_TIMEOUT 3000;   -- จำกัดเวลารอ lock สูงสุด 3 วินาที

-- ===== STEP 1: รันระหว่าง Part 1 ของ Session A (REPEATABLE READ) =====
INSERT dbo.DemoPhantomProducts (ProductName, ListPrice)
VALUES (N'Demo Safety Goggles', 149.00);
-- คาดหวัง: ผ่านทันที — REPEATABLE READ ถือ S lock เฉพาะแถวที่อ่านแล้ว ไม่ได้ล็อกช่วง จึง INSERT คั่นได้
--          (แถวนี้คือ "ผี" ที่ทำให้ Session A นับครั้งที่สองได้ 4 แถว)

-- ===== STEP 2: รันระหว่าง Part 2 ของ Session A (SERIALIZABLE) =====
INSERT dbo.DemoPhantomProducts (ProductName, ListPrice)
VALUES (N'Demo Gift Set', 199.00);
-- คาดหวัง: ค้างรอ 3 วินาที แล้วติด Msg 1222 — key-range lock ของ SERIALIZABLE ล็อกช่วงราคา >= 100 ไว้ทั้งช่วง
GO

-- ===== STEP 3: รันหลัง Session A COMMIT แล้ว — INSERT ผ่านปกติ =====
INSERT dbo.DemoPhantomProducts (ProductName, ListPrice)
VALUES (N'Demo Gift Set', 199.00);

SELECT COUNT(*) AS PriceyCount
FROM dbo.DemoPhantomProducts
WHERE ListPrice >= 100;   -- คาดหวัง: 5 แถว (3 เดิม + Safety Goggles + Gift Set)

-- เคลียร์: รัน DROP TABLE ท้าย 14_PhantomRead_SessionA.sql เพื่อเก็บตาราง scratch
