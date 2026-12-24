-- Module 07 / Section 7.1 หัวข้อ 2.1 — อนุมาน Search stage ต่อคิวรี (Trivial Plan / Search 0 / Search 1 / Search 2)
-- วิธีใช้: รัน batch 1-4 เพื่อเติม plan cache ด้วยคิวรี 4 ระดับ แล้วรัน batch 5-7 เพื่ออ่านหลักฐาน
-- ผลที่คาดหวัง (รันจริง 2026-12-24 บน adventureworks5, SQL Server 2025 17.0.1165.4): ดูตาราง Expected ใน README หัวข้อ 2.1
-- ข้อควรระวัง: เขียนบน AdventureWorks schema (Person/Sales/Production) — ปรับชื่อตารางถ้าใช้ DB อื่น

-- (1) Trivial: ทางเลือก implementation เดียว — จบก่อนเข้า search stages
SET NOCOUNT ON;
/*demo-trivial*/ SELECT BusinessEntityID, FirstName
FROM Person.Person
WHERE BusinessEntityID = 1;
GO

-- (2) Simple: join 2 ตาราง + GROUP BY — cost ต่ำ
SET NOCOUNT ON;
/*demo-simple*/ SELECT soh.SalesOrderID, SUM(sd.OrderQty) AS total_qty
FROM Sales.SalesOrderHeader AS soh
JOIN Sales.SalesOrderDetail AS sd ON sd.SalesOrderID = soh.SalesOrderID
WHERE soh.OrderDate >= '2013-01-01'
GROUP BY soh.SalesOrderID;
GO

-- (3) Medium: join 3 ตาราง + COUNT(DISTINCT) — cost ข้าม Cost Threshold for Parallelism (default 5)
SET NOCOUNT ON;
/*demo-medium*/ SELECT p.FirstName, p.LastName, COUNT(DISTINCT soh.SalesOrderID) AS cnt
FROM Person.Person AS p
JOIN Sales.Customer AS c ON c.PersonID = p.BusinessEntityID
JOIN Sales.SalesOrderHeader AS soh ON soh.CustomerID = c.CustomerID
WHERE soh.OrderDate >= '2012-01-01'
GROUP BY p.FirstName, p.LastName
ORDER BY cnt DESC;
GO

-- (4) Complex: join 7 ตาราง + OR + HAVING — ดูว่า optimizer จบที่ early abort หรือเดินครบ
SET NOCOUNT ON;
/*demo-complex*/ SELECT TOP (50) p.FirstName, p.LastName, a.City, COUNT(*) AS cnt, SUM(sd.LineTotal) AS total
FROM Person.Person AS p
JOIN Sales.Customer AS c ON c.PersonID = p.BusinessEntityID
JOIN Sales.SalesOrderHeader AS soh ON soh.CustomerID = c.CustomerID
JOIN Sales.SalesOrderDetail AS sd ON sd.SalesOrderID = soh.SalesOrderID
JOIN Production.Product AS pr ON pr.ProductID = sd.ProductID
JOIN Person.Address AS a ON a.AddressID = soh.ShipToAddressID
JOIN Person.StateProvince AS sp ON sp.StateProvinceID = a.StateProvinceID
WHERE soh.OrderDate BETWEEN '2012-01-01' AND '2014-12-31'
  AND (pr.Color IN ('Black', 'Red') OR pr.ListPrice > 1000)
  AND sp.CountryRegionCode = 'US'
GROUP BY p.FirstName, p.LastName, a.City
HAVING COUNT(*) > 2
ORDER BY total DESC;
GO

-- (5) อ่าน attribute จาก plan cache — อนุมาน stage ของแต่ละคิวรี
--     จุดพลาดที่เจอจริง: CompileTime/CompileCPU/CompileMemory อยู่บน <QueryPlan> ไม่ใช่ <StmtSimple>
--     และ SET NOCOUNT ON กลายเป็น <StmtSimple StatementType="SET ON/OFF"> ตัวแรกของ batch
--     (NOT LIKE '%XMLNAMESPACES%' ใช้ตัด plan ของคิวรี evidence เองออกจากผล)
WITH XMLNAMESPACES (DEFAULT 'http://schemas.microsoft.com/sqlserver/2004/07/showplan')
SELECT
  CASE WHEN st.text LIKE '%/*demo-trivial*/%'  THEN 'demo-trivial'
       WHEN st.text LIKE '%/*demo-simple*/%'   THEN 'demo-simple'
       WHEN st.text LIKE '%/*demo-medium*/%'   THEN 'demo-medium'
       WHEN st.text LIKE '%/*demo-complex*/%'  THEN 'demo-complex' END AS marker,
  qp.query_plan.value('(/ShowPlanXML/BatchSequence/Batch/Statements/StmtSimple/@StatementOptmLevel)[1]','varchar(20)')            AS optm_level,
  qp.query_plan.value('(/ShowPlanXML/BatchSequence/Batch/Statements/StmtSimple/@StatementOptmEarlyAbortReason)[1]','varchar(30)') AS early_abort,
  qp.query_plan.value('(/ShowPlanXML/BatchSequence/Batch/Statements/StmtSimple/QueryPlan/@CompileTime)[1]','int')                 AS compile_ms,
  qp.query_plan.value('(/ShowPlanXML/BatchSequence/Batch/Statements/StmtSimple/@StatementSubTreeCost)[1]','float')                AS est_cost
FROM sys.dm_exec_cached_plans AS cp
CROSS APPLY sys.dm_exec_query_plan(cp.plan_handle) AS qp
CROSS APPLY sys.dm_exec_sql_text(cp.plan_handle) AS st
WHERE st.text LIKE '%/*demo-%' AND st.text NOT LIKE '%XMLNAMESPACES%';
GO

-- (6) พิสูจน์ข้อจำกัด: trivial plan ไม่ถูกเก็บใน sys.dm_exec_query_stats
--     ผลที่คาดหวัง: demo-trivial ไม่ปรากฏในตารางนี้ แต่ปรากฏใน batch 5
WITH XMLNAMESPACES (DEFAULT 'http://schemas.microsoft.com/sqlserver/2004/07/showplan')
SELECT LEFT(st.text, 30) AS marker,
  qp.query_plan.value('(/ShowPlanXML/BatchSequence/Batch/Statements/StmtSimple/@StatementOptmLevel)[1]','varchar(20)') AS optm_level
FROM sys.dm_exec_query_stats AS qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS st
CROSS APPLY sys.dm_exec_query_plan(qs.plan_handle) AS qp
WHERE st.text LIKE '%/*demo-%' AND st.text NOT LIKE '%XMLNAMESPACES%';
GO

-- (7) stage counters ระดับ instance — สะสมตั้งแต่ restart อ่านแบบ delta เทียบสองจุดเวลา
--     เช็คความสอดคล้อง: optimizations = trivial plan + search 0 + search 1 + search 2
SELECT counter, occurrence, value
FROM sys.dm_exec_query_optimizer_info
WHERE counter IN ('optimizations','elapsed time','trivial plan',
                  'search 0','search 0 time','search 0 tasks',
                  'search 1','search 1 time','search 1 tasks',
                  'search 2','search 2 time','search 2 tasks',
                  'timeout','gain stage 0 to stage 1','gain stage 1 to stage 2')
ORDER BY counter;
GO
