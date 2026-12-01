IF OBJECT_ID('dbo.sp_CheckTempdb') IS NULL
  EXEC ('CREATE PROCEDURE dbo.sp_CheckTempdb AS RETURN 0;');
GO


ALTER PROCEDURE dbo.sp_CheckTempdb
    @Mode TINYINT = 99 
	, @Size CHAR(2) = 'MB'
    , @UsagePercent TINYINT = 50
	, @AvgReadStallMs INT = 100
	, @AvgWriteStallMs INT = 100
	, @VersionStorePercent TINYINT = 25
	, @Help BIT = 0
	, @VersionCheck BIT = 0

WITH RECOMPILE
AS
SET NOCOUNT ON;

SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE 
    @Version VARCHAR(10) = NULL
	, @VersionDate DATETIME = NULL

SELECT
    @Version = '2026.11.1'
    , @VersionDate = '20261130';

/* Version check */
IF @VersionCheck = 1 BEGIN

	SELECT
		@Version AS VersionNumber
		, @VersionDate AS VersionDate;

	RETURN;
	END;  

/* @Help = 1 */
IF @Help = 1 BEGIN
	PRINT '
/*
    sp_CheckTempdb from https://straightpathsql.com/

	Version: ' + @Version + ' updated ' + CONVERT(VARCHAR(10), @VersionDate, 101) + '
    
    This stored procedure checks your SQL Server tempdb database for issues and 
    provides a list of findings with action items, or if you prefer, allows you 
    to review the current status of tempdb in a few different ways if you need
    to troubleshoot.
    
    Known limitations of this version:
    - sp_CheckTempdb is designed to work with SQL Server 2016 or later.
    - sp_CheckTempdb will work with some earlier versions of SQL Server, but it 
    will skip a few checks. The results should still be valid and helpful, but you
    should really consider upgrading to a newer version.

    Permissions:
    - VIEW SERVER STATE and VIEW ANY DEFINITION are required.

    Parameters:

    @Mode  0=Show only problematic issues, unfiltered
           1=Summary data for all tempdb files
		   2=Summary results of what is currently using space in tempdb
		    (includes data and log files)
           3=Check for tempdb contention (SQL Server 2019 and later only)
           99=Show the result sets for both @Mode = 1 and @Mode = 0 (default)

    @Size ''MB'' displays sizes in megabytes for @Mode = 2
          ''GB'' displays sizes in gigabytes for @Mode = 2

    @UsagePercent
	      0-100 indicates percentage of usage of tempdb files to check for
		  50% is the default

    @AvgReadStallMs
	      0-? indicates average value in milliseconds for read stalls
		  to report on if exceeded
		  100ms is the default

    @AvgWriteStallMs
	      0-? indicates average value in milliseconds for write stalls
		  to report on if exceeded
		  100ms is the default

    @VersionStorePercent
	      0-100 indicates percentage of the tempdb data file size used by
		  the version store to report on if reached (and at least 1 GB is
		  reserved); a value of 50 or more is reported as high importance
		  25% is the default

    @VersionCheck use to check version number and date


    MIT License
    
    Copyright for portions of sp_CheckTempdb are also held by Brent Ozar Unlimited
    as part of sp_Blitz and are provided under the MIT license:
    https://github.com/BrentOzarULTD/SQL-Server-First-Responder-Kit/
    	
    All other copyrights for sp_CheckTempdb are held by Straight Path Solutions.
    
    Copyright 2026 Straight Path IT Solutions, LLC
    
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:
    
    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.
    
    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

*/';
	RETURN;
	END;  

/* SQL Server version check */	
DECLARE 
	@SQL NVARCHAR(MAX)
	, @SQLVersion NVARCHAR(128)
	, @SQLVersionMajor DECIMAL(10,2)
	, @SQLVersionMinor DECIMAL(10,2)
    , @SQLEngine NVARCHAR(128)
    , @AzureMITier NVARCHAR(128)
    , @LogMaxPages BIGINT;

SELECT @SQLEngine = CASE SERVERPROPERTY('EngineEdition')
    WHEN 8 THEN 'Azure SQL Managed Instance'
    WHEN 5 THEN 'Azure SQL Database'
    WHEN 3 THEN 'SQL Server (Enterprise)'
    WHEN 2 THEN 'SQL Server (Standard)'
    WHEN 4 THEN 'SQL Server (Express)'
    ELSE 'Other'
    END;

/* On Managed Instance, read the service tier */
IF @SQLEngine = 'Azure SQL Managed Instance' BEGIN

    SET @SQL = N'
    SELECT TOP (1) @TierOut = sku
    FROM sys.server_resource_stats
    ORDER BY start_time DESC;';

    EXEC sys.sp_executesql
          @SQL
        , N'@TierOut NVARCHAR(128) OUTPUT'
        , @TierOut = @AzureMITier OUTPUT;

    END;

IF OBJECT_ID('tempdb..#SQLVersions') IS NOT NULL
	DROP TABLE #SQLVersions;

CREATE TABLE #SQLVersions (
	VersionName VARCHAR(10)
	, VersionNumber DECIMAL(10,2)
	);

INSERT #SQLVersions
VALUES
	('2008', 10)
	, ('2008 R2', 10.5)
	, ('2012', 11)
	, ('2014', 12)
	, ('2016', 13)
	, ('2017', 14)
	, ('2019', 15)
	, ('2022', 16)
	, ('2025', 17);

/* SQL Server version */
SELECT @SQLVersion = CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(128));

SELECT 
	@SQLVersionMajor = SUBSTRING(@SQLVersion, 1,CHARINDEX('.', @SQLVersion) + 1 )
	, @SQLVersionMinor = PARSENAME(CONVERT(VARCHAR(32), @SQLVersion), 2);


/* work tables */
IF OBJECT_ID('tempdb..#Category') IS NOT NULL
	DROP TABLE #Category;

CREATE TABLE #Category (
    CategoryID TINYINT
	, CategoryName VARCHAR(50)
	);

INSERT #Category (CategoryID, CategoryName)
VALUES
    (0, '')
	, (1, 'Discovery')
    , (2, 'Recoverability')
    , (3, 'Security')
    , (4, 'Availability')
    , (5, 'Integrity')
    , (6, 'Reliability')
    , (7, 'Performance');
    
IF OBJECT_ID('tempdb..#Results') IS NOT NULL
	DROP TABLE #Results;

CREATE TABLE #Results (
    CategoryID TINYINT
	, CheckID INT
    , [Importance] TINYINT
	, CheckName VARCHAR(100)
	, Issue NVARCHAR(MAX)
	, DatabaseName NVARCHAR(255)
	, Details NVARCHAR(MAX)
	, ActionStep NVARCHAR(MAX)
	, ReadMoreURL XML
	);

INSERT #Results
	SELECT
		0
		, 0
		, 0
		, 'sp_CheckTempdb'
		, 'Provided by Straight Path IT Solutions, LLC'
		, NULL
		, '(Information captured on ' + CONVERT(VARCHAR(100), GETDATE(), 101) + ' using version ' + @Version + ')'
		, 'Use this FREE tool to check your tempdb database for all sorts of issues!'
		, 'https://straightpathsql.com/tool/sp_checktempdb/'


/* check for unsupported version */
IF @SQLVersionMajor < 11 AND @SQLEngine <> 'Azure SQL Managed Instance' BEGIN
	INSERT #Results
	SELECT
		0
		, 0
		, 1
		, 'sp_CheckTempdb'
		, '*** Unsupported SQL Server Version ***'
		, NULL
		, 'sp_CheckTempdb is supported only for execution on SQL Server 2012 and later.'
		, 'For more information about the limitations of sp_CheckTempdb, execute using @Help = 1'
		, NULL;

	SELECT
		r.[Importance]
		, r.CheckName
		, r.Issue
		, r.DatabaseName
		, r.Details
		, r.ActionStep
		, r.ReadMoreURL
		, r.CheckID
	FROM #Results r
	ORDER BY
		r.[Importance]
		, r.CheckID;

	RETURN;
	END;

/* set some defaults */
SET @Size = UPPER(@Size);

IF @Size NOT IN ('MB','GB')
    SET @Size = 'MB';

IF @UsagePercent > 100
    SET @UsagePercent = 100;

IF @AvgReadStallMs < 0
    SET @AvgReadStallMs = 0;

IF @AvgWriteStallMs < 0
    SET @AvgWriteStallMs = 0;

IF @VersionStorePercent > 100
    SET @VersionStorePercent = 100;

DECLARE
    @NumberOfDataFiles INT
    , @NumberOfCPUCores INT;

SELECT @NumberOfDataFiles = COUNT([file_id])
FROM tempdb.sys.database_files
WHERE [type] = 0;

SELECT @NumberOfCPUCores = cpu_count
FROM sys.dm_os_sys_info;

SET @LogMaxPages =
    CASE
        WHEN @AzureMITier = 'GeneralPurpose' THEN 15597568 /* 121,856 MB (~119 GB): GP tempdb log tier ceiling */
        ELSE 268435456 /* 2 TB: Business Critical and on-prem log ceiling */
    END;

IF OBJECT_ID('tempdb..#TraceFlag') IS NOT NULL
    DROP TABLE #TraceFlag;

CREATE TABLE #TraceFlag (
    TraceFlag VARCHAR(10)
    , [Status] BIT
    , [Global] BIT
    , [Session] BIT
	)

INSERT INTO #TraceFlag
EXEC ( 'DBCC TRACESTATUS(-1) WITH NO_INFOMSGS');

IF @Mode IN (1,99) BEGIN
    IF OBJECT_ID('tempdb..#Properties') IS NOT NULL
    	DROP TABLE #Properties;
    
    CREATE TABLE #Properties (
        FileId INT
        , LogicalName sysname
        , FileType NVARCHAR(60)
        , [Filegroup] sysname
        , InitialSizeMB INT
        , CurrentSizeInMB INT
        , Autogrowth NVARCHAR(20)
        , [MaxSize] NVARCHAR(50)
        , PhysicalName NVARCHAR(260)
        );
    
    INSERT #Properties
    SELECT
        f.[file_id]
        , f.[name]
        , f.[type_desc]
        , COALESCE(g.[name], 'Not Applicable')
        , mf.[size]/128
        , f.[size]/128
        , CASE f.[growth]
            WHEN 0 THEN 'None'
            ELSE CASE f.[is_percent_growth]
                WHEN 0 THEN CONVERT(NVARCHAR(50), f.[growth]/128) + ' MB'
                WHEN 1 THEN CONVERT(NVARCHAR(50), f.[growth]) + ' percent'
                END
            END
        , CASE f.[growth]
            WHEN 0 THEN 'N/A'
    		ELSE CASE f.[max_size]
                WHEN 0 THEN 'No growth allowed'
                WHEN -1 THEN 'Unlimited growth'
                ELSE CONVERT(NVARCHAR(50), f.[max_size]/128) + ' MB'
                END
            END
        , f.[Physical_Name]
    FROM tempdb.sys.database_files f
    INNER JOIN master.sys.master_files mf
        ON f.[file_id] = mf.[file_id]
        AND mf.[database_id] = DB_ID('tempdb')
    LEFT JOIN tempdb.sys.filegroups g
        ON f.data_space_id = g.data_space_id;
    
    SELECT *
    FROM #Properties
    ORDER BY FileId;
    END;

IF @Mode IN (2) BEGIN

    IF @Size = 'MB' BEGIN

/* Usage summary */
        SELECT 
            CONVERT(NUMERIC(10,1),(SUM(total_page_count)/128.)) AS TotalSpaceMB
            , CONVERT(NUMERIC(10,1),(SUM(allocated_extent_page_count)/128.)) AS UsedSpaceMB
            , CONVERT(NUMERIC(10,1),(SUM(unallocated_extent_page_count)/128.)) AS FreespaceMB
            , CONVERT(NUMERIC(10,1),(SUM(user_object_reserved_page_count)/128.)) AS UserObjectSpaceMB
            , CONVERT(NUMERIC(10,1),(SUM(internal_object_reserved_page_count)/128.)) AS InternalObjectSpaceMB
            , CONVERT(NUMERIC(10,1),(SUM(version_store_reserved_page_count)/128.)) AS VersionStoreSpaceMB
            , CONVERT(NUMERIC(10,1),(SELECT SUM(size)/128. FROM tempdb.sys.database_files WHERE type = 1)) AS LogFileSizeMB
            , (SELECT CONVERT(NUMERIC(10,1),(used_log_space_in_bytes/1048576.)) FROM tempdb.sys.dm_db_log_space_usage) AS LogSpaceUsedMB
        FROM tempdb.sys.dm_db_file_space_usage

/* Data usage */
      ;WITH SessionInfo AS (
			SELECT DISTINCT
				u.session_id
			FROM (
				SELECT 
					session_id
				FROM tempdb.sys.dm_db_session_space_usage ss1
				WHERE session_id <> @@SPID
					AND (user_objects_alloc_page_count > 0 OR internal_objects_alloc_page_count > 0)
				UNION
				SELECT 
					session_id
				FROM tempdb.sys.dm_db_task_space_usage ts2
				WHERE session_id <> @@SPID
					AND (user_objects_alloc_page_count > 0 OR internal_objects_alloc_page_count > 0)
				) u
			)
		SELECT
			s.session_id
			, es.login_name AS LoginName
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationMB) AS SessionSpaceMB
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationUserSpaceMB) AS SessionUserSpaceMB
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationInternalSpaceMB) AS SessionInternalSpaceMB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationMB) AS RunningSpaceMB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationUserSpaceMB) AS RunningUserSpaceMB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationInternalSpaceMB) AS RunningInternalSpaceMB
			, t.[text] AS StatementText
		FROM SessionInfo s
		INNER JOIN sys.dm_exec_sessions es
			ON s.session_id = es.session_id
		LEFT JOIN (
			SELECT
				ss.session_id
				, (ss.user_objects_alloc_page_count + ss.internal_objects_alloc_page_count 
					- ss.internal_objects_dealloc_page_count - ss.user_objects_dealloc_page_count ) / 128. AS SessionNetAllocationMB 
				, (ss.user_objects_alloc_page_count - ss.user_objects_dealloc_page_count) / 128. AS SessionNetAllocationUserSpaceMB
				, (ss.internal_objects_alloc_page_count - ss.internal_objects_dealloc_page_count) / 128. AS SessionNetAllocationInternalSpaceMB
			FROM tempdb.sys.dm_db_session_space_usage ss
			) ssu
			ON s.session_id = ssu.session_id
		LEFT JOIN (
			SELECT
				ts.session_id
				, SUM(ts.user_objects_alloc_page_count + ts.internal_objects_alloc_page_count 
					- ts.internal_objects_dealloc_page_count - ts.user_objects_dealloc_page_count ) / 128. AS RunningNetAllocationMB 
				, SUM(ts.user_objects_alloc_page_count - ts.user_objects_dealloc_page_count) / 128. AS RunningNetAllocationUserSpaceMB
				, SUM(ts.internal_objects_alloc_page_count - ts.internal_objects_dealloc_page_count) / 128. AS RunningNetAllocationInternalSpaceMB
			FROM tempdb.sys.dm_db_task_space_usage ts
			GROUP BY
				ts.session_id
			) tsu
			ON s.session_id = tsu.session_id
		LEFT JOIN sys.dm_exec_connections c
			ON c.session_id = s.session_id
		OUTER APPLY sys.dm_exec_sql_text(c.most_recent_sql_handle) t
		ORDER BY
			SessionSpaceMB DESC
			, RunningSpaceMB DESC;

/* Log usage */
       SELECT
           tst.[session_id]
           , s.[login_name] AS LoginName
           , tdt.[database_transaction_begin_time] AS TranStartTime
           , tdt.[database_transaction_log_record_count] AS LogRecords
           , CONVERT(NUMERIC(10,1), tdt.[database_transaction_log_bytes_used]/1048576.) AS LogUsedMB
           , CONVERT(NUMERIC(10,1), tdt.[database_transaction_log_bytes_reserved]/1048576.) AS LogBytesReservedMB
    	   , st.[text] AS OuterStatement
           , SUBSTRING(st.text, (r.statement_start_offset/2)+1,
                ((CASE r.statement_end_offset
                        WHEN -1 THEN DATALENGTH(st.text)
                        ELSE r.statement_end_offset
                END - r.statement_start_offset)/2) + 1) AS StatementText
           , qp.[query_plan] AS QueryPlan
        FROM sys.dm_tran_database_transactions tdt
        INNER JOIN sys.dm_tran_session_transactions tst
            ON tst.[transaction_id] = tdt.[transaction_id]
        INNER JOIN sys.dm_exec_sessions s
            ON s.[session_id] = tst.[session_id]
        INNER JOIN sys.dm_exec_connections c
            ON c.[session_id] = tst.[session_id]
        LEFT OUTER JOIN sys.dm_exec_requests r
            ON r.[session_id] = tst.[session_id]
        CROSS APPLY sys.dm_exec_sql_text (c.[most_recent_sql_handle]) AS st
        OUTER APPLY sys.dm_exec_query_plan (r.[plan_handle]) AS qp
        WHERE DB_NAME (tdt.database_id) = 'tempdb'
    	AND tdt.[database_transaction_log_bytes_used] > 0
        ORDER BY LogUsedMB DESC;

        END;

    IF @Size = 'GB' BEGIN

        SELECT 
            CONVERT(NUMERIC(10,1),(SUM(total_page_count)/131072.)) AS TotalSpaceGB
            , CONVERT(NUMERIC(10,1),(SUM(allocated_extent_page_count)/131072.)) AS UsedSpaceGB
            , CONVERT(NUMERIC(10,1),(SUM(unallocated_extent_page_count)/131072.)) AS FreespaceGB
            , CONVERT(NUMERIC(10,1),(SUM(user_object_reserved_page_count)/131072.)) AS UserObjectSpaceGB
            , CONVERT(NUMERIC(10,1),(SUM(internal_object_reserved_page_count)/131072.)) AS InternalObjectSpaceGB
            , CONVERT(NUMERIC(10,1),(SUM(version_store_reserved_page_count)/131072.)) AS VersionStoreSpaceGB
            , CONVERT(NUMERIC(10,1),(SELECT SUM(size)/131072. FROM tempdb.sys.database_files WHERE type = 1)) AS LogFileSizeGB
            , (SELECT CONVERT(NUMERIC(10,1),(used_log_space_in_bytes/1048576./1024)) FROM tempdb.sys.dm_db_log_space_usage) AS LogSpaceUsedGB
        FROM tempdb.sys.dm_db_file_space_usage

/* Data usage */
      ;WITH SessionInfo AS (
			SELECT DISTINCT
				u.session_id
			FROM (
				SELECT 
					session_id
				FROM tempdb.sys.dm_db_session_space_usage ss1
				WHERE session_id <> @@SPID
					AND (user_objects_alloc_page_count > 0 OR internal_objects_alloc_page_count > 0)
				UNION
				SELECT 
					session_id
				FROM tempdb.sys.dm_db_task_space_usage ts2
				WHERE session_id <> @@SPID
					AND (user_objects_alloc_page_count > 0 OR internal_objects_alloc_page_count > 0)
				) u
			)
		SELECT
			s.session_id
			, es.login_name AS LoginName
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationGB) AS SessionSpaceGB
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationUserSpaceGB) AS SessionUserSpaceGB
			, CONVERT(NUMERIC(10,1),ssu.SessionNetAllocationInternalSpaceGB) AS SessionInternalSpaceGB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationGB) AS RunningSpaceGB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationUserSpaceGB) AS RunningUserSpaceGB
			, CONVERT(NUMERIC(10,1),tsu.RunningNetAllocationInternalSpaceGB) AS RunningInternalSpaceGB
			, t.[text] AS StatementText
		FROM SessionInfo s
		INNER JOIN sys.dm_exec_sessions es
			ON s.session_id = es.session_id
		LEFT JOIN (
			SELECT
				ss.session_id
				, (ss.user_objects_alloc_page_count + ss.internal_objects_alloc_page_count 
					- ss.internal_objects_dealloc_page_count - ss.user_objects_dealloc_page_count ) / 131072. AS SessionNetAllocationGB 
				, (ss.user_objects_alloc_page_count - ss.user_objects_dealloc_page_count) / 131072. AS SessionNetAllocationUserSpaceGB
				, (ss.internal_objects_alloc_page_count - ss.internal_objects_dealloc_page_count) / 131072. AS SessionNetAllocationInternalSpaceGB
			FROM tempdb.sys.dm_db_session_space_usage ss
			) ssu
			ON s.session_id = ssu.session_id
		LEFT JOIN (
			SELECT
				ts.session_id
				, SUM(ts.user_objects_alloc_page_count + ts.internal_objects_alloc_page_count 
					- ts.internal_objects_dealloc_page_count - ts.user_objects_dealloc_page_count ) / 131072. AS RunningNetAllocationGB 
				, SUM(ts.user_objects_alloc_page_count - ts.user_objects_dealloc_page_count) / 131072. AS RunningNetAllocationUserSpaceGB
				, SUM(ts.internal_objects_alloc_page_count - ts.internal_objects_dealloc_page_count) / 131072. AS RunningNetAllocationInternalSpaceGB
			FROM tempdb.sys.dm_db_task_space_usage ts
			GROUP BY
				ts.session_id
			) tsu
			ON s.session_id = tsu.session_id
		LEFT JOIN sys.dm_exec_connections c
			ON c.session_id = s.session_id
		OUTER APPLY sys.dm_exec_sql_text(c.most_recent_sql_handle) t
		ORDER BY
			SessionSpaceGB DESC
			, RunningSpaceGB DESC;

/* Log usage */
       SELECT
           tst.[session_id]
           , s.[login_name] AS LoginName
           , tdt.[database_transaction_begin_time] AS TranStartTime
           , tdt.[database_transaction_log_record_count] AS LogRecords
           , CONVERT(NUMERIC(10,1), tdt.[database_transaction_log_bytes_used]/1048576./1024.) AS LogUsedGB
           , CONVERT(NUMERIC(10,1), tdt.[database_transaction_log_bytes_reserved]/1048576./1024.) AS LogBytesReservedGB
    	   , st.[text] AS OuterStatement
           , SUBSTRING(st.text, (r.statement_start_offset/2)+1,
                ((CASE r.statement_end_offset
                        WHEN -1 THEN DATALENGTH(st.text)
                        ELSE r.statement_end_offset
                END - r.statement_start_offset)/2) + 1) AS StatementText
           , qp.[query_plan] AS QueryPlan
        FROM sys.dm_tran_database_transactions tdt
        INNER JOIN sys.dm_tran_session_transactions tst
            ON tst.[transaction_id] = tdt.[transaction_id]
        INNER JOIN sys.dm_exec_sessions s
            ON s.[session_id] = tst.[session_id]
        INNER JOIN sys.dm_exec_connections c
            ON c.[session_id] = tst.[session_id]
        LEFT OUTER JOIN sys.dm_exec_requests r
            ON r.[session_id] = tst.[session_id]
        CROSS APPLY sys.dm_exec_sql_text (c.[most_recent_sql_handle]) AS st
        OUTER APPLY sys.dm_exec_query_plan (r.[plan_handle]) AS qp
        WHERE DB_NAME (tdt.database_id) = 'tempdb'
    	AND tdt.[database_transaction_log_bytes_used] > 0
        ORDER BY LogUsedGB DESC;

		END;

	END;

IF @Mode IN (3) BEGIN

    /* Runs only on SQL Server 2019 or later, or Azure Managed Instance */
    IF @SQLEngine <> 'Azure SQL Managed Instance' AND @SQLVersionMajor < 15 BEGIN
        PRINT '
    /*
        *** Unsupported SQL Server Version ***

        @Mode = 3 is supported only for execution on SQL Server 2019 and later.
	
        Sorry, but we can''t check for tempdb contention with this version.
    
        *** EXECUTION ABORTED *** 
    */';
        RETURN;
        END;

    /* 
    Check for allocation or metadata contention in tempdb
    Query modified from original written by Haripriya Naidu: https://gohigh.substack.com/p/query-to-check-tempdb-contention
    */
    SET @SQL = N'
    SELECT 
        er.session_id
        , er.wait_type AS WaitType
        , er.wait_resource AS WaitResource
        , OBJECT_NAME(page_info.[object_id],page_info.database_id) AS ObjectName
        , er.blocking_session_id AS BlockingSessionID
        , er.command AS Command
        , SUBSTRING(st.text, (er.statement_start_offset/2)+1,
            ((CASE er.statement_end_offset
                    WHEN -1 THEN DATALENGTH(st.text)
                    ELSE er.statement_end_offset
                    END - er.statement_start_offset)/2) + 1) AS StatementText
        , page_info.database_id AS DatabaseID
        , page_info.[file_id] AS FileID
        , page_info.page_id AS PageID
        , page_info.[object_id] AS ObjectID
        , page_info.index_id AS IndexID
        , page_info.page_type_desc AS PageTypeDesc
        , CASE 
            WHEN page_info.page_type_desc IN (''SGAM_PAGE'',''GAM_PAGE'',''PFS_PAGE'') 
                AND wait_type IN (''PAGELATCH_SH'',''PAGELATCH_UP'',''PAGELATCH_EX'')
                THEN ''ALLOCATION CONTENTION''
            WHEN page_info.page_type_desc IN (''DATA_PAGE'',''INDEX_PAGE'') 
                AND wait_type IN (''PAGELATCH_SH'',''PAGELATCH_UP'',''PAGELATCH_EX'')
                THEN ''METADATA CONTENTION''
            END AS AllocationType
    FROM master.sys.dm_exec_requests AS er
    CROSS APPLY master.sys.dm_exec_sql_text(er.sql_handle) AS st 
    CROSS APPLY master.sys.fn_PageResCracker (er.page_resource) AS r
    CROSS APPLY master.sys.dm_db_page_info(r.[db_id], r.[file_id], r.page_id, ''DETAILED'') AS page_info
    WHERE er.wait_type LIKE ''PAGELATCH%''
        AND er.wait_resource LIKE ''2:%'';';

    EXEC sys.sp_executesql @SQL;

    END;

IF @Mode IN (0,99) BEGIN

/* tempdb encrypted */
IF (
    SELECT is_encrypted
    FROM sys.databases
    WHERE name = 'tempdb'
    )  = 1

    INSERT #Results
    SELECT
        3
        , 356
        , 3
		, 'tempdb encrypted'
        , 'The tempdb database is currently encrypted.'
	    , 'tempdb'
	    , 'The tempdb database is automatically encrypted when any user database has Transparent Data Encryption (TDE) enabled.'
	    , 'This isn''t necessarily a problem, but encryption can potentially impact performance.'
	    , 'https://straightpathsql.com/check/tempdb-encrypted';


/* Instance online over 180 days */
    IF (
        SELECT create_date 
        FROM sys.databases 
        WHERE database_id = 2
        ) < (
        SELECT DATEADD(dd, -180, CURRENT_TIMESTAMP)
        )

    INSERT #Results
    SELECT
        6
        , 603
        , 3
		, 'Instance online over 180 days'
        , 'Over 180 days since last SQL Server restart.'
	    , NULL
	    , 'Your SQL Server instance hasn''t been restarted since ' + CONVERT(VARCHAR(20), create_date, 101) + '. You are probably missing some important updates.'
	    , 'Schedule a time to update your SQL Server instance, and maybe the operating system as well.'
	    , 'https://straightpathsql.com/check/instance-uptime'
    FROM sys.databases
    WHERE database_id = 2;

/* tempdb files on the C drive */
    INSERT #Results
    SELECT
        6
        , 604
        , 1
		, 'tempdb files on the C drive'
        , 'The file ' + [name] + ' is on the C drive.'
		, 'tempdb'
		, 'One poorly written query can cause all space on the C drive to be used, which could cause the operating system to freeze.'
		, 'When possible, create tempdb files on drives other than the C drive.'
		, 'https://straightpathsql.com/check/tempdb-files-on-c-drive'
    FROM tempdb.sys.database_files
    WHERE [Physical_Name] LIKE 'C:\%'
	    AND (SELECT COUNT(DISTINCT SUBSTRING ([Physical_Name], 1, 1)) FROM tempdb.sys.database_files) > 1;

/* tempdb files with no growth allowed */
    INSERT #Results
    SELECT
        6
        , 605
        , 2
		, 'tempdb file with no growth allowed'
        , 'The file ' + [name] + ' is not allowed to grow beyond its current size'
		, 'tempdb'
		, 'If you need more space than the current file size, your transactions may freeze or fail.'
		, 'Review the current file size and usage to see if you want to allow for growth.'
		, 'https://straightpathsql.com/check/tempdb-no-growth-allowed'
    FROM tempdb.sys.database_files
	WHERE [growth] = 0;


/* tempdb files with max size set */
    INSERT #Results
    SELECT
        6
        , 619
        , 1
        , 'tempdb file with max size set'
        , 'The file ' + [name] + ' is not allowed to grow beyond ' + CONVERT(NVARCHAR(50), [max_size]/128) + ' MB.'
        , 'tempdb'
        , 'If this file grows to the max size, your transactions may freeze or fail.'
        , 'If tempdb files are isolated on their own drive(s), change the file growth settings to allow for unlimited growth.'
        , 'https://straightpathsql.com/check/tempdb-max-file-size'
    FROM tempdb.sys.database_files
    WHERE [growth] > 0
        AND [max_size] NOT IN (0, -1)
        AND ( [type] = 0 /* data files: flag any max size set */
            OR ([type] = 1 AND [max_size] < @LogMaxPages)  /* log files: flag only if below the tier ceiling */
            );


/* Number of data files not recommended */
    IF @NumberOfCPUCores < 8 AND @SQLEngine <> 'Azure SQL Managed Instance'  /* Excluding Azure MI since it defaults to 12 data files */
    
            INSERT #Results
            SELECT
                7
                , 707
                , 1
				, 'Number of tempdb data files not recommended'
                , 'There are ' + CONVERT(VARCHAR(3), @NumberOfDataFiles) + ' tempdb data files on a server with ' + CONVERT(VARCHAR(3), @NumberOfCPUCores) + ' CPU cores.'
    			, 'tempdb'
    			, 'Microsoft recommends having the same number of data files as CPU cores (up to 8) to reduce file contention.'
    			, 'Configure tempdb to have ' + CONVERT(VARCHAR(3), @NumberOfCPUCores) + ' evenly sized data files.'
    			, 'https://straightpathsql.com/check/tempdb-data-file-growth'
            WHERE @NumberOfDataFiles <> @NumberOfCPUCores;
    
    IF @NumberOfCPUCores >= 8 AND @SQLEngine <> 'Azure SQL Managed Instance'  /* Excluding Azure MI since it defaults to 12 data files */
    
            INSERT #Results
            SELECT
                7
				, 707
                , 1
				, 'Number of tempdb data files not recommended'
                , 'There are ' + CONVERT(VARCHAR(3), @NumberOfDataFiles) + ' tempdb data files on a server with ' + CONVERT(VARCHAR(3), @NumberOfCPUCores) + ' CPU cores.'
    			, 'tempdb'
    			, 'Microsoft recommends having the same number of data files as CPU cores (up to 8) to reduce file contention.'
    			, 'If this configuration was not intentional, configure tempdb to have 8 evenly sized data files.'
    			, 'https://straightpathsql.com/check/tempdb-data-file-growth'
            WHERE @NumberOfDataFiles <> 8;

/* number of data files exceeds Microsoft recommendations */
    IF @NumberOfDataFiles > 16

            INSERT #Results
            SELECT
                7
				, 730
                , 1
				, 'More than 16 tempdb data files'
                , 'There are ' + CONVERT(VARCHAR(3), @NumberOfDataFiles) + ' tempdb data files.'
    			, 'tempdb'
    			, 'Microsoft recommends not having more than 16 data files.'
    			, 'If this configuration was not intentional, configure tempdb to have 16 or fewer evenly sized data files.'
    			, 'https://straightpathsql.com/check/tempdb-data-file-growth';

/* Unevenly sized data files */
	IF (
        SELECT COUNT(DISTINCT([size]))
        FROM tempdb.sys.database_files
        WHERE [type] = 0
        ) > 1

        INSERT #Results
        SELECT
            7
			, 708
            , 1
			, 'Unequally sized tempdb data files'
            , 'tempdb has unequally sized data files'
			, 'tempdb'
			, 'Unequally sized data files result in an uneven distribution of usage among the data files.'
			, 'Make sure all tempdb data files are sized equally and have the same growth settings.'
			, 'https://straightpathsql.com/check/tempdb-data-file-size';

/* Uneven growth settings */
	IF (
    SELECT COUNT(DISTINCT CAST(growth AS VARCHAR(20)) + '_' + CAST(is_percent_growth AS CHAR(1)))
    FROM tempdb.sys.database_files
    WHERE [type] = 0
        ) > 1

        INSERT #Results
        SELECT
            7
			, 709
            , 1
			, 'Uneven tempdb growth rates'
            , 'tempdb data files have uneven growth rates'
			, 'tempdb'
			, 'Uneven growth rates result in uneven sized data files, which result in an uneven distribution of usage among the data files.'
			, 'Make sure all tempdb data files are sized equally and have the same growth settings.'
			, 'https://straightpathsql.com/check/tempdb-data-file-growth';

/* Log file larger than data files */
     IF (
         SELECT SUM(CAST([size] AS BIGINT))
         FROM sys.master_files
         WHERE [database_id] = 2
         AND [type] = 1
         ) > (
         SELECT SUM(CAST([size] AS BIGINT))
         FROM sys.master_files
         WHERE [database_id] = 2
         AND [type] = 0
		 )

        INSERT #Results
        SELECT
            7
			, 710
            , 2
			, 'tempdb log file larger than data files'
            , 'tempdb has a log file larger than the data file'
			, 'tempdb'
			, 'This may indicate you have or had a very large transaction.'
			, 'Use a tool like sp_WhoIsActive to make sure you don''t have any runaway transactions in tempdb.'
			, 'https://straightpathsql.com/check/tempdb-log-file-size';


/* Files with percentage growth rates */
    INSERT #Results
    SELECT
        7
		, 711
        , 1
		, 'tempdb file with percentage growth rates'
        , 'The file ' + [name] + ' has a percentage growth rate'
		, 'tempdb'
		, 'Percentage growth rates will lead to a high number of growth events.'
		, 'This can lead to slow performance during growths, so we recommend using a fixed growth rate of 64 MB or greater.'
		, 'https://straightpathsql.com/check/tempdb-data-file-growth'
    FROM tempdb.sys.database_files
    WHERE [is_percent_growth] = 1;

/* Files with growth rates less than 64 MB */
    INSERT #Results
    SELECT
        7
		, 712
        , 1
		, 'tempdb file with growth rates less than 64 MB'
        , 'The file ' + [name] + ' has a growth rate of only ' + CONVERT(NVARCHAR(50), [growth]/128) + ' MB'
		, 'tempdb'
		, 'Small growth rates can lead to a high number of growth events.'
		, 'Microsoft sets default growth rates of 64 MB, so we recommend that as a minimum.'
		, 'https://straightpathsql.com/check/tempdb-data-file-growth'
    FROM tempdb.sys.database_files
    WHERE [is_percent_growth] = 0
    AND [growth] BETWEEN 1 AND 8191;

/* Multiple log files */
	IF (
        SELECT COUNT([file_id])
        FROM tempdb.sys.database_files
        WHERE [type] = 1
        ) > 1

        INSERT #Results
        SELECT
            7
			, 713
            , 1
			, 'Multiple log files'
            , 'tempdb has multiple log files'
			, 'tempdb'
			, 'You don''t need (or want) multiple log files in a SQL Server database.'
			, 'Empty and remove any extra log files.'
			, 'https://straightpathsql.com/check/tempdb-multiple-log-files';

/* Files with high usage */
    INSERT #Results
    SELECT
        7
		, 714
        , 1
		, 'tempdb file with high usage'
        , 'The file ' + [name] + ' has more than ' + CONVERT(VARCHAR(3), @UsagePercent) + ' percent usage.'
		, 'tempdb'
		, 'Is this amount of tempdb activity expected?'
		, 'Use @Mode = 2 to see what kinds of data is in tempdb, and what sessions are using tempdb.'
		, 'https://straightpathsql.com/check/tempdb-files-with-high-usage'
    FROM tempdb.sys.database_files
    WHERE ((CAST(FILEPROPERTY(name, 'SpaceUsed') AS INT) * 1.)/([size]* 1.) * 100) > @UsagePercent;

/* Trace Flag 1117 and 1118 */
    IF @SQLVersionMajor < 13  AND @SQLEngine <> 'Azure SQL Managed Instance' /* Excluding Azure MI */ BEGIN
    
        IF NOT EXISTS (SELECT * FROM #TraceFlag WHERE TraceFlag = '1117')    
                INSERT #Results
                SELECT
                    7
					, 715
                    , 2
					, 'Trace Flag 1117'
                    , 'Trace flag 1117 not enabled globally.'
        			, 'tempdb'
        			, 'For this version of SQL Server, we recommend enabling trace flag 1117 to grow all files in a filegroup at the same time.'
        			, 'Enable this trace flag in the startup parameters of the SQL Server instance.'
        			, 'https://straightpathsql.com/check/trace-flag-1117';
    
        IF NOT EXISTS (SELECT * FROM #TraceFlag WHERE TraceFlag = '1118')    
                INSERT #Results
                SELECT
                    7
					, 716
                    , 2
					, 'Trace Flag 1118'
                    , 'Trace flag 1118 not enabled globally.'
        			, 'tempdb'
        			, 'For this version of SQL Server, we recommend enabling trace flag 1118 to reduce SGAM (allocation page) waits.'
        			, 'Enable this trace flag in the startup parameters of the SQL Server instance.'
        			, 'https://straightpathsql.com/check/trace-flag-1118';
    
        END;

/* Memory-optimized tempdb metadata */
    IF @SQLVersionMajor >= 15 BEGIN
    
        IF (SELECT value_in_use FROM sys.configurations WHERE [name] = 'tempdb metadata memory-optimized') = 1   
                INSERT #Results
                SELECT
                    7
					, 717
                    , 2
					, 'Memory-optimized tempdb metadata'
                    , 'Memory-optimized tempdb metadata is enabled.'
        			, 'tempdb'
        			, 'This feature moves some of the most commonly used system tables in tempdb to memory-optimized tables.'
        			, 'Please be sure you meant to enable this feature.'
        			, 'https://straightpathsql.com/check/tempdb-memory-optimized';
        END;

/* Slow reads and writes to files */
    IF OBJECT_ID('tempdb..#AvgStall') IS NOT NULL
    	DROP TABLE #AvgStall; 

    CREATE TABLE #AvgStall (
        FileId INT
        , LogicalName sysname
        , FileType NVARCHAR(60)
        , AvgReadStallMs INT
        , AvgWriteStallMs INT
		);

    INSERT #AvgStall
    SELECT
        f.[file_id]
        , f.[name]
        , f.[type_desc]
        , CAST(s.io_stall_read_ms / NULLIF(1.0 * s.num_of_reads, 0) AS INT)
        , CAST(s.io_stall_write_ms / NULLIF(1.0 * s.num_of_writes, 0) AS INT)
    FROM sys.dm_io_virtual_file_stats(NULL, NULL) s
    INNER JOIN sys.master_files f
        ON s.file_id = f.file_id
        AND s.database_id = f.database_id
    WHERE s.database_id = 2
        AND (s.num_of_reads > 0 OR s.num_of_writes > 0);

    INSERT #Results
    SELECT
        7
		, 718
        , 1
		, 'Slow reads'
        , 'The file ' + LogicalName + ' has an average read stall time of ' + CONVERT(VARCHAR(10), AvgReadStallMs) + 'ms.'
        , 'tempdb'
        , 'This may be an indicator of issues with your I/O subsystem, or that you have queries requiring too many reads.'
        , 'Review your I/O performance and SQL Server''s wait statistics, as this may not actually be a problem.'
        , 'https://straightpathsql.com/check/tempdb-slow-reads-and-writes'
    FROM #AvgStall
    WHERE AvgReadStallMs > @AvgReadStallMs;

    INSERT #Results
    SELECT
        7
		, 719
        , 1
		, 'Slow writes'
        , 'The file ' + LogicalName + ' has an average write stall time of ' + CONVERT(VARCHAR(10), AvgWriteStallMs) + 'ms.'
        , 'tempdb'
        , 'This may be an indicator of issues with your I/O subsystem, or that you have queries requiring too many writes.'
        , 'Review your I/O performance and SQL Server''s wait statistics, as this may not actually be a problem.'
        , 'https://straightpathsql.com/check/tempdb-slow-reads-and-writes'
    FROM #AvgStall
    WHERE AvgWriteStallMs > @AvgWriteStallMs;

IF @SQLVersionMajor >= 17 BEGIN

    /* Resource Governor limitations enabled for tempdb */
    SET @SQL = N'
        IF (SELECT is_enabled FROM sys.resource_governor_configuration) = 1
            SELECT
                7
                , 727
                , 2
                , ''Resource Governor limits used for tempdb''
                , ''The workload group ['' + wg.[name] + ''] in resource pool ['' + rp.[name] + ''] has a fixed limit of '' + CONVERT(VARCHAR(10), wg.[group_max_tempdb_data_mb]) + '' MB.''
                , ''tempdb''
                , ''Resource Governor limitations on tempdb can break legitimate workloads with error 1138.''
                , ''Review any Resource Governor limits with your team to verify their purpose.''
                , ''https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/tempdb-space-resource-governance?view=sql-server-ver17''
            FROM sys.resource_governor_workload_groups AS wg
            JOIN sys.resource_governor_resource_pools AS rp
                ON wg.pool_id = rp.pool_id
            WHERE wg.[group_max_tempdb_data_mb] IS NOT NULL;'

	INSERT #Results
	EXEC sp_executesql @SQL;

    SET @SQL = N'
        IF (SELECT is_enabled FROM sys.resource_governor_configuration) = 1
            SELECT
                7
                , 727
                , 2
                , ''Resource Governor limits used for tempdb''
                , ''The workload group ['' + wg.[name] + ''] in resource pool ['' + rp.[name] + ''] has a fixed limit of '' + CONVERT(VARCHAR(10), wg.[group_max_tempdb_data_percent]) + '' percent.''
                , ''tempdb''
                , ''Resource Governor limitations on tempdb can break legitimate workloads with error 1138.''
                , ''Review any Resource Governor limits with your team to verify their purpose.''
                , ''https://learn.microsoft.com/en-us/sql/relational-databases/resource-governor/tempdb-space-resource-governance?view=sql-server-ver17''
            FROM sys.resource_governor_workload_groups AS wg
            JOIN sys.resource_governor_resource_pools AS rp
                ON wg.pool_id = rp.pool_id
            WHERE wg.[group_max_tempdb_data_percent] IS NOT NULL;';

	INSERT #Results
	EXEC sp_executesql @SQL;

    
    /* Accelerated Database Recovery(ADR) for tempdb */
    SET @SQL = N'
    SELECT
        7
        , 741
        , 2
        , ''Accelerated Database Recovery''
        , ''The tempdb database has Accelerated Database Recovery (ADR) enabled.''
        , ''tempdb''
        , ''ADR can improve performance for certain workloads, but for others it can create excessive overhead that affects performance.''
        , ''Review the size of the Persistent Version Store (PSV) with your team to verify ADR is not doing more harm than good.''
        , ''https://learn.microsoft.com/en-us/sql/relational-databases/accelerated-database-recovery-management?view=sql-server-ver17''
    FROM sys.databases
    WHERE database_id = 2
        AND is_accelerated_database_recovery_on = 1;';

	INSERT #Results
    EXEC sys.sp_executesql @SQL;

    END;


    /* large version store */
    DECLARE
        @VersionStoreMB DECIMAL(19,1)
        , @TempdbDataMB DECIMAL(19,1)
        , @VersionStorePct DECIMAL(5,1)
        , @OldestSnapshotSessionID SMALLINT
        , @OldestSnapshotSeconds BIGINT;

    SELECT @VersionStoreMB = SUM(version_store_reserved_page_count) / 128.
    FROM tempdb.sys.dm_db_file_space_usage;

    SELECT @TempdbDataMB = SUM([size]) / 128.
    FROM tempdb.sys.database_files
    WHERE [type] = 0;

    SET @VersionStorePct = (@VersionStoreMB * 100.) / NULLIF(@TempdbDataMB, 0);

    /* the longest open snapshot transaction is the usual reason the version store cannot be cleaned up */
    SELECT TOP (1)
        @OldestSnapshotSessionID = session_id
        , @OldestSnapshotSeconds = elapsed_time_seconds
    FROM sys.dm_tran_active_snapshot_database_transactions
    ORDER BY elapsed_time_seconds DESC;

    IF @VersionStorePct >= @VersionStorePercent
        AND @VersionStoreMB >= 1024 /* at least 1 GB, so a small tempdb does not trigger on trivial space */
        INSERT #Results
        SELECT
            7
            , 743
            , CASE
                WHEN @VersionStorePct >= 50 THEN 1
                ELSE 2
                END
            , 'Large version store'
            , 'The version store is using ' + CONVERT(VARCHAR(20), @VersionStorePct) + ' percent of the tempdb data file size.'
            , 'tempdb'
            , 'The version store is holding ' + CONVERT(VARCHAR(20), @VersionStoreMB) + ' MB of ' + CONVERT(VARCHAR(20), @TempdbDataMB) + ' MB of tempdb data file space. '
                + COALESCE('The oldest open snapshot transaction is session ' + CONVERT(VARCHAR(10), @OldestSnapshotSessionID) + ', which has been open for ' + CONVERT(VARCHAR(20), @OldestSnapshotSeconds) + ' seconds. ', 'No open snapshot transaction was found, so look for other long-running transactions. ')
                + 'Row versions cannot be removed while an older transaction that might need them is still open, so a large version store can fill tempdb.'
            , 'Find and resolve the long-running transaction preventing version cleanup, for example with sys.dm_tran_active_snapshot_database_transactions or DBCC OPENTRAN. We recommend reviewing applications that leave transactions open, and verifying that snapshot isolation or read committed snapshot isolation is needed where it is enabled.'
            , 'https://straightpathsql.com/check/tempdb-version-store';

/* Return Results */
	SELECT
		r.[Importance]
		, r.CheckName
		, r.Issue
		, r.DatabaseName
		, r.Details
		, r.ActionStep    
		, r.ReadMoreURL
		, r.CheckID
	FROM #Results r
	INNER JOIN #Category c
		ON r.CategoryID = c.CategoryID
	WHERE r.CategoryID <> 1
	ORDER BY
		r.[Importance]
		, c.CategoryID
		, r.CheckID
		, r.Issue
		, r.DatabaseName;

    END;

GO
