-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 14_PhantomRead_SessionA.sql
-- เดโมอาการเสียที่ 3: Phantom Read — Session A (ฝั่ง reader นับแถวซ้ำใน transaction เดียว)
-- Part 1: REPEATABLE READ → กัน "ค่าแถวเดิมเปลี่ยน" ได้ แต่ยังกัน "แถวใหม่หลุดเข้าผลลัพธ์" ไม่ได้ = phantom
-- Part 2: SERIALIZABLE → ถือ Key-Range Lock คลุมช่วงเงื่อนไขทั้งหมด จึงกัน INSERT คั่นได้
-- ลำดับการรัน (สลับกับ 15_PhantomRead_SessionB.sql):
--   1) รัน Part 1 แล้วรีบรัน 15_... STEP 1 ในอีกหน้าต่าง
--   2) รัน Part 2 แล้วรีบรัน 15_... STEP 2 → B จะติด Msg 1222
--   3) Session A จบ Part 2 แล้ว → ให้ Session B รัน STEP 3 (insert ผ่านปกติ)
--   4) รัน Cleanup ท้ายไฟล์นี้เมื่อจบเดโมทั้งหมด

USE AdventureWorks2025;
GO
SET NOCOUNT ON;

-- ตาราง scratch ของเดโม — สร้างใหม่ทุกครั้งเพื่อให้ผลการทดลองคงที่ (seed 3 แถวที่ราคา >= 100)
IF OBJECT_ID('dbo.DemoPhantomProducts') IS NOT NULL DROP TABLE dbo.DemoPhantomProducts;
CREATE TABLE dbo.DemoPhantomProducts (
    ProductID   INT IDENTITY PRIMARY KEY,
    ProductName NVARCHAR(50) NOT NULL,
    ListPrice   MONEY NOT NULL
);
INSERT dbo.DemoPhantomProducts (ProductName, ListPrice) VALUES
    (N'Demo Road Frame',    539.99),   -- >= 100
    (N'Demo Touring Pedal',  80.99),
    (N'Demo HL Crankset',   179.99),   -- >= 100
    (N'Demo Water Bottle',    4.99),
    (N'Demo Race Helmet',   129.99);   -- >= 100
GO

-- ===== Part 1: REPEATABLE READ — ยังเกิด phantom read ได้ =====
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
BEGIN TRANSACTION;
    SELECT COUNT(*) AS PriceyCount, SUM(ListPrice) AS PriceySum
    FROM dbo.DemoPhantomProducts
    WHERE ListPrice >= 100;   -- ครั้งที่ 1: 3 แถว / 849.97 — ถือ S lock เฉพาะแถวที่อ่าน ไม่กัน INSERT
    PRINT 'Part 1: รอ 6 วินาที — รีบรัน 15_PhantomRead_SessionB.sql STEP 1 ตอนนี้';
    WAITFOR DELAY '00:00:06';
    SELECT COUNT(*) AS PriceyCount, SUM(ListPrice) AS PriceySum
    FROM dbo.DemoPhantomProducts
    WHERE ListPrice >= 100;   -- ครั้งที่ 2: 4 แถว / 998.97 <- มี "ผี" แถวใหม่หลุดเข้าผลลัพธ์เดิม
COMMIT TRANSACTION;
-- คาดหวัง: จำนวนแถวเปลี่ยนจาก 3 เป็น 4 = Phantom Read เกิดได้แม้ REPEATABLE READ
--          เพราะ S lock ป้องกันเฉพาะแถวที่อ่านแล้ว ไม่ได้ล็อก "ช่วง" ที่แถวใหม่จะหลุดเข้ามา

-- ===== Part 2: SERIALIZABLE — ปิดทาง phantom ด้วย Key-Range Lock =====
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN TRANSACTION;
    SELECT COUNT(*) AS PriceyCount, SUM(ListPrice) AS PriceySum
    FROM dbo.DemoPhantomProducts
    WHERE ListPrice >= 100;   -- 4 แถว / 998.97 — คราวนี้ถือ key-range lock คลุมช่วงราคาทั้งเงื่อนไข
    PRINT 'Part 2: รอ 8 วินาที — รัน 15_PhantomRead_SessionB.sql STEP 2 ตอนนี้ (ฝั่ง B จะติด Msg 1222)';
    WAITFOR DELAY '00:00:08';
    SELECT COUNT(*) AS PriceyCount, SUM(ListPrice) AS PriceySum
    FROM dbo.DemoPhantomProducts
    WHERE ListPrice >= 100;   -- ยัง 4 แถว / 998.97 เท่าเดิม — ไม่มี phantom
COMMIT TRANSACTION;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- คืน default ของ session
GO

-- ===== Cleanup: รันเมื่อจบเดโมทั้งหมดแล้ว (หลัง Session B ทำ STEP 3 เสร็จ) =====
DROP TABLE IF EXISTS dbo.DemoPhantomProducts;
