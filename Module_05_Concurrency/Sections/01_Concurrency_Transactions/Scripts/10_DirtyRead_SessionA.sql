-- MinVersion: SQL Server 2019 (15.x) · Database: AdventureWorks2025
-- หมายเหตุ: บน SQL Server 2019/2022 หรือ VM ที่ DB ชื่อ AdventureWorks ให้แก้ USE ให้ตรงกับชื่อจริงก่อนรัน

-- 10_DirtyRead_SessionA.sql
-- เดโมอาการเสียที่ 1: Dirty Read — Session A (ฝั่ง writer เปิด transaction ค้าง)
-- ลำดับการรัน: รันไฟล์นี้ในหน้าต่างที่ 1 (Session A) แล้วรีบรัน 11_DirtyRead_SessionB.sql ในหน้าต่างที่ 2 (Session B)
--              ช่วงที่ Session A ค้างอยู่ใน WAITFOR (15 วินาที) คือช่วงที่ Session B ต้องรัน
-- จุดสอน: Session A จบด้วย ROLLBACK — ค่า 123.45 ที่ Session B เห็นไป จึงเป็น "ค่าที่ไม่เคยมีอยู่จริง"
-- เดโมใช้แถวทดสอบของหลักสูตร (Production.Product ProductID = 514) — จบเดโมข้อมูลกลับค่าเดิมเสมอ

USE AdventureWorks2025;
GO

SET NOCOUNT ON;

-- ค่าตั้งต้นของแถวเดโม: ProductID = 514, ListPrice = 133.34
SELECT ProductID, ListPrice
FROM Production.Product
WHERE ProductID = 514;

BEGIN TRANSACTION;
    UPDATE Production.Product
    SET ListPrice = 123.45
    WHERE ProductID = 514;

    PRINT 'Session A: ถือ X lock ค้างไว้ 15 วินาที — รีบรัน 11_DirtyRead_SessionB.sql ในอีกหน้าต่างตอนนี้';
    WAITFOR DELAY '00:00:15';
ROLLBACK TRANSACTION;   -- ปิดด้วย ROLLBACK เสมอ: ข้อมูลกลับค่าเดิม และพิสูจน์ว่าค่าที่ Session B อ่านไปไม่เคยมีอยู่จริง

-- ยืนยันว่า ListPrice กลับมาเป็น 133.34
SELECT ProductID, ListPrice
FROM Production.Product
WHERE ProductID = 514;
