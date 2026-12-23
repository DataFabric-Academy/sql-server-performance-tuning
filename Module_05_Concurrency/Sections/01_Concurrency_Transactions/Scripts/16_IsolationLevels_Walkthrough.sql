-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 16_IsolationLevels_Walkthrough.sql
-- เวิร์กช็อป session เดียว (ไม่ต้องเปิดหน้าต่างคู่): บันได Isolation Levels + เทมเพลต transaction ที่ปลอดภัย
-- ใช้ต่อยอดจากคู่เดโม 10/11, 12/13, 14/15 — ไฟล์นี้รวมกติกาทั้งหมดไว้ทบทวนเองได้ใน 1 ไฟล์

USE AdventureWorks2025;
GO

-- ===== PART 1: session นี้ใช้กติกาไหนอยู่ =====
DBCC USEROPTIONS;
-- แถว "isolation level" บน DB ที่เปิด RCSI จะบอกว่า "read committed snapshot"
-- = READ COMMITTED ที่อ่านจาก version store (optimistic) ไม่ใช่ pessimistic แบบตำราเก่า

-- ===== PART 2: เปลี่ยนระดับแล้วยืนยันด้วยตัวเอง =====
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;  DBCC USEROPTIONS;   -- read uncommitted
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;   DBCC USEROPTIONS;   -- repeatable read
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;      DBCC USEROPTIONS;   -- serializable
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;    DBCC USEROPTIONS;   -- คืน default (บน RCSI: read committed snapshot)
GO
-- สรุปบันได (อ้างจากคู่เดโม): READ UNCOMMITTED เห็น dirty | READ COMMITTED ยังเจอ non-repeatable/phantom
-- | REPEATABLE READ ยังเจอ phantom | SERIALIZABLE ปิดทุกอาการ แต่ lock หนักสุด

-- ===== PART 3: เทมเพลต transaction จริงที่ปลอดภัย — XACT_ABORT + TRY/CATCH + hint เฉพาะจุด =====
-- สถานการณ์: ตัด stock 1 รายการ — ต้องการให้ statement เป้าหมายได้ key-range lock แบบ SERIALIZABLE
--            โดยไม่ต้องเปลี่ยน isolation level ทั้ง session (hint ต่อท้ายตาราง มีผลเฉพาะ statement นี้)
IF OBJECT_ID('dbo.DemoIsoStock') IS NOT NULL DROP TABLE dbo.DemoIsoStock;
CREATE TABLE dbo.DemoIsoStock (
    ProductID   INT PRIMARY KEY,
    ProductName NVARCHAR(50) NOT NULL,
    Qty         INT NOT NULL
);
INSERT dbo.DemoIsoStock VALUES (854, N'Demo Item A', 100), (859, N'Demo Item B', 50);
GO

SET XACT_ABORT ON;   -- error ใด ๆ กลาง transaction = rollback ทั้งกองอัตโนมัติ (ไม่ทิ้ง tran ค้าง)
BEGIN TRY
    BEGIN TRANSACTION;
        UPDATE dbo.DemoIsoStock WITH (SERIALIZABLE)   -- เฉพาะ statement นี้: กัน INSERT/แก้คั่นในช่วงที่แตะ
        SET Qty = Qty - 3
        WHERE ProductID = 854;

        -- คำสั่งอื่น ๆ ของธุรกรรมเดียวกัน (เช่น INSERT ใบสั่ง) วางต่อในบล็อกนี้
        INSERT dbo.DemoIsoStock VALUES (900, N'Demo Item C', 10);   -- ทดสอบ: ทั้ง tran สำเร็จพร้อมกัน
    COMMIT TRANSACTION;
    PRINT 'Transaction committed.';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;   -- ใช้ @@TRANCOUNT กัน error ขณะไม่มี tran เปิด
    THROW;                                     -- โยน error ต่อให้ application จัดการ (เช่น retry)
END CATCH;
SET XACT_ABORT OFF;
GO

-- ===== PART 4: เก็บกวาด =====
DROP TABLE IF EXISTS dbo.DemoIsoStock;
GO
-- หมายเหตุ: ระดับ SNAPSHOT (ALLOW_SNAPSHOT_ISOLATION) เป็น database option แยกต่างหาก
-- ดูสถานะได้จาก sys.databases คอลัมน์ is_allow_snapshot_isolation_on — ฝึกเปิด/ทดสอบใน Labs Exercise 3
