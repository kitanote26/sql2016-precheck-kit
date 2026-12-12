/*============================================================================
  03_deprecated_features.sql
  SQL Server 移行前チェックキット - 非推奨機能の「実際の使用回数」と
                                     ストアド等のコード内の要注意パターン

  対象   : SQL Server 2016 以降
  権限   : VIEW SERVER STATE、各DBの VIEW DEFINITION（sysadmin 推奨）
  影響   : 読み取りのみ

  注意   : 1. の回数は SQL Server の起動以降の累計です。
           起動直後だと 0 が多くなるので、通常業務を数日回したあとに実行してください。
============================================================================*/
SET NOCOUNT ON;
-- sqlcmd など SSMS 以外から実行しても同じ結果になるよう、SSMS と同じ SET オプションにそろえる
-- (sqlcmd の既定は QUOTED_IDENTIFIER OFF で、FOR XML の .value() などがエラーになるため)
SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET ARITHABORT ON;

PRINT N'=== 1. 起動以降に実際に使われた非推奨機能（パフォーマンスカウンタ） ===';
SELECT
    RTRIM(instance_name)                     AS [非推奨機能],
    cntr_value                               AS [使用回数（起動以降）]
FROM sys.dm_os_performance_counters
WHERE object_name LIKE N'%:Deprecated Features%'
  AND cntr_value > 0
ORDER BY cntr_value DESC;
IF NOT EXISTS (SELECT 1 FROM sys.dm_os_performance_counters WHERE object_name LIKE N'%:Deprecated Features%')
    PRINT N'警告：非推奨機能のパフォーマンスカウンタを取得できません（LocalDB やカウンタ無効の環境）。1. の結果は空でも「使用なし」とは言えません。2. のコード検査の結果で判断してください。';

PRINT N'=== 2. 全ユーザーDBのコードに含まれる要注意パターン ===';
IF OBJECT_ID('tempdb..#patterns') IS NOT NULL DROP TABLE #patterns;
IF OBJECT_ID('tempdb..#hits')     IS NOT NULL DROP TABLE #hits;

CREATE TABLE #patterns (
    pattern   nvarchar(200) NOT NULL,   -- LIKE で使う検索パターン
    label     nvarchar(100) NOT NULL,
    severity  nvarchar(10)  NOT NULL,   -- 高 / 中 / 低
    advice    nvarchar(400) NOT NULL
);

INSERT INTO #patterns (pattern, label, severity, advice) VALUES
 (N'%RAISERROR [0-9]%',          N'旧形式のRAISERROR',     N'高', N'「RAISERROR 50001 ''msg''」形式は2012で廃止済み。RAISERROR(...)かTHROWへ'),
 (N'%SET ROWCOUNT%',             N'SET ROWCOUNT',          N'中', N'INSERT/UPDATE/DELETEへの効果は将来廃止予定。TOP句へ置き換え'),
 (N'% text %',                   N'text型',                N'中', N'非推奨。varchar(max) へ'),
 (N'% ntext %',                  N'ntext型',               N'中', N'非推奨。nvarchar(max) へ'),
 (N'% image %',                  N'image型',               N'中', N'非推奨。varbinary(max) へ（誤検知が多いので目視確認）'),
 (N'%READTEXT%',                 N'READTEXT',              N'中', N'非推奨。SUBSTRING へ'),
 (N'%WRITETEXT%',                N'WRITETEXT',             N'中', N'非推奨。.WRITE句付きUPDATEへ'),
 (N'%UPDATETEXT%',               N'UPDATETEXT',            N'中', N'非推奨。.WRITE句付きUPDATEへ'),
 (N'%TEXTPTR%',                  N'TEXTPTR',               N'中', N'非推奨'),
 (N'%FASTFIRSTROW%',             N'FASTFIRSTROW ヒント',    N'高', N'廃止済み。OPTION (FAST n) へ'),
 (N'%sp_dboption%',              N'sp_dboption',           N'高', N'廃止済み。ALTER DATABASE へ'),
 (N'%sp_addlogin%',              N'sp_addlogin',           N'中', N'非推奨。CREATE LOGIN へ'),
 (N'%sp_adduser%',               N'sp_adduser',            N'中', N'非推奨。CREATE USER へ'),
 (N'%sp_addrole%',               N'sp_addrole',            N'中', N'非推奨。CREATE ROLE へ'),
 (N'%sp_change_users_login%',    N'sp_change_users_login', N'低', N'非推奨。ALTER USER ... WITH LOGIN へ'),
 (N'%sp_depends%',               N'sp_depends',            N'低', N'非推奨。sys.dm_sql_referencing_entities へ'),
 (N'%sysobjects%',               N'旧システムテーブル参照',   N'低', N'互換ビュー。sys.objects 等へ（動作はする）'),
 (N'%sysindexes%',               N'sysindexes参照',         N'低', N'互換ビュー。sys.indexes へ'),
 (N'%syscolumns%',               N'syscolumns参照',         N'低', N'互換ビュー。sys.columns へ'),
 (N'%xp_cmdshell%',              N'xp_cmdshell',           N'中', N'移行先で有効化が必要。セキュリティ上の確認を'),
 (N'%sp_OACreate%',              N'OLEオートメーション',     N'中', N'移行先で有効化が必要。代替手段の検討を'),
 (N'%OPENROWSET%',               N'OPENROWSET',            N'低', N'移行先でプロバイダとアドホック分散クエリ設定の確認を'),
 (N'%OPENDATASOURCE%',           N'OPENDATASOURCE',        N'低', N'同上'),
 (N'%Microsoft.Jet.OLEDB%',      N'Jetプロバイダ',          N'高', N'64bit環境では使えない。ACE.OLEDB 等へ'),
 (N'%SQLNCLI%',                  N'SQL Native Client',     N'高', N'SQLNCLIは廃止。MSOLEDBSQL へ'),
 (N'%WITH (NOLOCK%',             N'NOLOCKヒント',           N'低', N'移行と直接関係しないが、不整合データの読み取りリスクの棚卸しに'),
 (N'%HOLDLOCK%',                 N'HOLDLOCKヒント',         N'低', N'動作はする。意図の確認を'),
 (N'%COMPUTE BY%',               N'COMPUTE BY',            N'高', N'2012で廃止済み。GROUP BY ROLLUP へ'),
 (N'%DBCC DBREINDEX%',           N'DBCC DBREINDEX',        N'中', N'非推奨。ALTER INDEX REBUILD へ'),
 (N'%DBCC INDEXDEFRAG%',         N'DBCC INDEXDEFRAG',      N'中', N'非推奨。ALTER INDEX REORGANIZE へ'),
 (N'%DBCC SHOWCONTIG%',          N'DBCC SHOWCONTIG',       N'中', N'非推奨。sys.dm_db_index_physical_stats へ');

CREATE TABLE #hits (
    db_name     sysname,
    schema_name sysname,
    object_name sysname,
    object_type nvarchar(60),
    label       nvarchar(100),
    severity    nvarchar(10),
    advice      nvarchar(400)
);

-- スキップしたDBの記録（結果の最後に表で出す。ここに行があれば検査が不完全という意味）
IF OBJECT_ID('tempdb..#skipped') IS NOT NULL DROP TABLE #skipped;
CREATE TABLE #skipped (db_name sysname, step nvarchar(40), reason nvarchar(2000));
-- オフライン・アクセス権なしのDBは検査対象外になるので、最初に警告として記録する
INSERT INTO #skipped
SELECT name, N'全項目',
       CASE WHEN state <> 0 THEN N'DBが ' + state_desc COLLATE DATABASE_DEFAULT + N' のため検査不可'
            ELSE N'このログインにDBへのアクセス権がないため検査不可' END
FROM sys.databases
WHERE database_id > 4 AND (state <> 0 OR HAS_DBACCESS(name) = 0);

DECLARE @db sysname, @sql nvarchar(max);
DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases
    WHERE database_id > 4 AND state = 0 AND HAS_DBACCESS(name) = 1;

OPEN db_cur;
FETCH NEXT FROM db_cur INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'
    USE ' + QUOTENAME(@db) + N';
    INSERT INTO #hits
    SELECT DB_NAME(), SCHEMA_NAME(o.schema_id), o.name, o.type_desc,
           p.label, p.severity, p.advice
    FROM sys.sql_modules m
    JOIN sys.objects o ON o.object_id = m.object_id
    JOIN #patterns p   ON m.definition COLLATE Latin1_General_100_CI_AS
                          LIKE p.pattern COLLATE Latin1_General_100_CI_AS
    WHERE o.is_ms_shipped = 0;';
    -- 照合順序を明示するのは、DBの照合順序と tempdb（一時テーブル）の照合順序が
    -- 違うと照合順序エラーでそのDBが丸ごとスキップされるため。大文字小文字も区別しない。
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        PRINT N'スキップ: ' + @db + N'（' + ERROR_MESSAGE() + N'）';
        INSERT INTO #skipped VALUES (@db, N'コード内パターン検索', ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM db_cur INTO @db;
END
CLOSE db_cur;
DEALLOCATE db_cur;

-- 3. 非推奨のデータ型を使っている列（コードではなくテーブル定義）
DECLARE col_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases
    WHERE database_id > 4 AND state = 0 AND HAS_DBACCESS(name) = 1;
OPEN col_cur;
FETCH NEXT FROM col_cur INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'
    USE ' + QUOTENAME(@db) + N';
    INSERT INTO #hits
    SELECT DB_NAME(), SCHEMA_NAME(t.schema_id), t.name + N''.'' + c.name, N''TABLE COLUMN'',
           ty.name + N''型の列'', N''中'',
           CASE ty.name WHEN N''text'' THEN N''varchar(max) へ''
                        WHEN N''ntext'' THEN N''nvarchar(max) へ''
                        ELSE N''varbinary(max) へ'' END
    FROM sys.columns c
    JOIN sys.tables t  ON t.object_id = c.object_id
    JOIN sys.types ty  ON ty.user_type_id = c.user_type_id
    WHERE ty.name IN (N''text'', N''ntext'', N''image'') AND t.is_ms_shipped = 0;';
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        PRINT N'スキップ: ' + @db + N'（' + ERROR_MESSAGE() + N'）';
        INSERT INTO #skipped VALUES (@db, N'非推奨データ型の列', ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM col_cur INTO @db;
END
CLOSE col_cur;
DEALLOCATE col_cur;

PRINT N'=== 結果（重要度順） ===';
SELECT
    severity     AS [重要度],
    db_name      AS [DB名],
    schema_name  AS [スキーマ],
    object_name  AS [オブジェクト],
    object_type  AS [種類],
    label        AS [検出内容],
    advice       AS [対応の目安]
FROM #hits
ORDER BY CASE severity WHEN N'高' THEN 1 WHEN N'中' THEN 2 ELSE 3 END,
         db_name, schema_name, object_name;

PRINT N'=== 集計 ===';
SELECT severity AS [重要度], label AS [検出内容], COUNT(*) AS [件数]
FROM #hits
GROUP BY severity, label
ORDER BY CASE severity WHEN N'高' THEN 1 WHEN N'中' THEN 2 ELSE 3 END, [件数] DESC;

IF EXISTS (SELECT 1 FROM #skipped)
BEGIN
    PRINT N'=== 警告：検査できなかったDB（この結果は不完全です） ===';
    SELECT db_name AS [DB名], step AS [検査項目], reason AS [理由] FROM #skipped;
END
ELSE
    PRINT N'全DBを検査しました（スキップなし）。';

DROP TABLE #skipped;
DROP TABLE #hits;
DROP TABLE #patterns;
