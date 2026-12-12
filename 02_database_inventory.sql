/*============================================================================
  02_database_inventory.sql
  SQL Server 移行前チェックキット - データベースごとの棚卸しと注意点

  対象   : SQL Server 2016 以降
  権限   : VIEW ANY DATABASE / VIEW SERVER STATE（sysadmin 推奨）
  影響   : 読み取りのみ
============================================================================*/
SET NOCOUNT ON;
-- sqlcmd など SSMS 以外から実行しても同じ結果になるよう、SSMS と同じ SET オプションにそろえる
-- (sqlcmd の既定は QUOTED_IDENTIFIER OFF で、FOR XML の .value() などがエラーになるため)
SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET ARITHABORT ON;

DECLARE @server_collation sysname = CAST(SERVERPROPERTY('Collation') AS sysname);

-- ---------------------------------------------------------------------------
-- DBごとに中に入って取る情報（照合順序・最終CHECKDB・VLF数）を先に集める
--  * AUTO_CLOSE が ON で閉じているDBは sys.databases の collation_name が NULL になる
--    （Express/LocalDB では AUTO_CLOSE ON が既定）。DBの中で取り直す
--  * LastGoodCheckDbTime と sys.dm_db_log_info は 2016 SP2 以降にしかないので、
--    それより前は DBCC DBINFO / DBCC LOGINFO で代わりに取る
-- ---------------------------------------------------------------------------
DECLARE @has_log_info bit = CASE WHEN EXISTS (SELECT 1 FROM sys.all_objects
                                  WHERE name = N'dm_db_log_info' AND schema_id = SCHEMA_ID(N'sys')) THEN 1 ELSE 0 END;
IF OBJECT_ID('tempdb..#perdb')   IS NOT NULL DROP TABLE #perdb;
IF OBJECT_ID('tempdb..#skipped') IS NOT NULL DROP TABLE #skipped;
IF OBJECT_ID('tempdb..#dbinfo')  IS NOT NULL DROP TABLE #dbinfo;
IF OBJECT_ID('tempdb..#loginfo') IS NOT NULL DROP TABLE #loginfo;
CREATE TABLE #perdb   (database_id int PRIMARY KEY, collation sysname NULL, last_good datetime NULL, vlf int NULL);
CREATE TABLE #skipped (db_name sysname, reason nvarchar(2000));
CREATE TABLE #dbinfo  (ParentObject nvarchar(255), [Object] nvarchar(255), Field nvarchar(255), [Value] nvarchar(255));
CREATE TABLE #loginfo (RecoveryUnitId int, FileId int, FileSize bigint, StartOffset bigint, FSeqNo int,
                       [Status] int, Parity int, CreateLSN numeric(25,0));

INSERT INTO #skipped
SELECT name,
       CASE WHEN state <> 0 THEN N'DBが ' + state_desc COLLATE DATABASE_DEFAULT + N' のため検査不可'
            ELSE N'このログインにDBへのアクセス権がないため検査不可' END
FROM sys.databases
WHERE database_id > 4 AND (state <> 0 OR HAS_DBACCESS(name) = 0);

DECLARE @pd_id int, @pd_name sysname, @pd_sql nvarchar(max);
DECLARE pd_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT database_id, name FROM sys.databases
    WHERE database_id > 4 AND state = 0 AND HAS_DBACCESS(name) = 1;
OPEN pd_cur;
FETCH NEXT FROM pd_cur INTO @pd_id, @pd_name;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        -- 照合順序：DBの中で取ると AUTO_CLOSE で閉じていたDBでも値が入る
        SET @pd_sql = N'USE ' + QUOTENAME(@pd_name) + N';
            INSERT INTO #perdb (database_id, collation)
            SELECT DB_ID(), CONVERT(sysname, DATABASEPROPERTYEX(DB_NAME(), ''Collation''));';
        EXEC sys.sp_executesql @pd_sql;

        -- 最終CHECKDB成功日時：全バージョンで使える DBCC DBINFO から取る（読み取りのみ）
        TRUNCATE TABLE #dbinfo;
        SET @pd_sql = N'DBCC DBINFO(' + QUOTENAME(@pd_name, '''') + N') WITH TABLERESULTS, NO_INFOMSGS';
        INSERT INTO #dbinfo EXEC (@pd_sql);
        UPDATE #perdb SET last_good = (SELECT MAX(TRY_CONVERT(datetime, [Value])) FROM #dbinfo
                                       WHERE Field = N'dbi_dbccLastKnownGood')
        WHERE database_id = @pd_id;

        -- VLF数
        IF @has_log_info = 1
        BEGIN
            SET @pd_sql = N'UPDATE #perdb SET vlf = (SELECT COUNT(*) FROM sys.dm_db_log_info(@id)) WHERE database_id = @id;';
            EXEC sys.sp_executesql @pd_sql, N'@id int', @id = @pd_id;
        END
        ELSE
        BEGIN
            TRUNCATE TABLE #loginfo;
            SET @pd_sql = N'USE ' + QUOTENAME(@pd_name) + N'; DBCC LOGINFO WITH NO_INFOMSGS;';
            INSERT INTO #loginfo EXEC (@pd_sql);
            UPDATE #perdb SET vlf = (SELECT COUNT(*) FROM #loginfo) WHERE database_id = @pd_id;
        END
    END TRY
    BEGIN CATCH
        INSERT INTO #skipped VALUES (@pd_name, N'DB内の情報取得に失敗：' + ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM pd_cur INTO @pd_id, @pd_name;
END
CLOSE pd_cur;
DEALLOCATE pd_cur;

PRINT N'=== 1. データベース一覧と注意点 ===';
;WITH sizes AS (
    SELECT
        database_id,
        SUM(CASE WHEN type = 0 THEN CAST(size AS bigint) END) * 8 / 1024 AS data_mb,
        SUM(CASE WHEN type = 1 THEN CAST(size AS bigint) END) * 8 / 1024 AS log_mb
    FROM sys.master_files
    GROUP BY database_id
),
last_backup AS (
    SELECT
        database_name,
        MAX(CASE WHEN type = 'D' THEN backup_finish_date END) AS last_full,
        MAX(CASE WHEN type = 'I' THEN backup_finish_date END) AS last_diff,
        MAX(CASE WHEN type = 'L' THEN backup_finish_date END) AS last_log
    FROM msdb.dbo.backupset
    GROUP BY database_name
)
SELECT
    d.name                                   AS [DB名],
    d.state_desc                             AS [状態],
    d.compatibility_level                    AS [互換性レベル],
    d.recovery_model_desc                    AS [復旧モデル],
    COALESCE(d.collation_name COLLATE DATABASE_DEFAULT, pd.collation COLLATE DATABASE_DEFAULT)                         AS [照合順序],
    SUSER_SNAME(d.owner_sid)                 AS [所有者],
    d.page_verify_option_desc                AS [ページ検証],
    s.data_mb                                AS [データMB],
    s.log_mb                                 AS [ログMB],
    b.last_full                              AS [最終フルバックアップ],
    b.last_log                               AS [最終ログバックアップ],
    d.is_auto_shrink_on                      AS [自動圧縮],
    d.is_auto_close_on                       AS [自動クローズ],
    d.is_trustworthy_on                      AS [TRUSTWORTHY],
    d.is_encrypted                           AS [TDE],
    d.is_query_store_on                      AS [クエリストア],
    LTRIM(
        CASE WHEN d.compatibility_level < 130
             THEN N'【互換性】130未満。移行先で上げる際はクエリ性能の検証が必要。' ELSE N'' END +
        CASE WHEN COALESCE(d.collation_name COLLATE DATABASE_DEFAULT, pd.collation COLLATE DATABASE_DEFAULT) COLLATE DATABASE_DEFAULT <> @server_collation COLLATE DATABASE_DEFAULT
             THEN N'【照合順序】サーバーと不一致。tempdbとの結合で照合順序エラーの可能性。' ELSE N'' END +
        CASE WHEN SUSER_SNAME(d.owner_sid) IS NULL
             THEN N'【所有者】所有者のログインが存在しない（孤立）。' ELSE N'' END +
        CASE WHEN d.page_verify_option_desc <> N'CHECKSUM'
             THEN N'【ページ検証】CHECKSUMでない。' ELSE N'' END +
        CASE WHEN d.recovery_model_desc = N'FULL' AND b.last_log IS NULL
             THEN N'【ログ】完全復旧モデルなのにログバックアップ履歴なし（ログ肥大の原因）。' ELSE N'' END +
        CASE WHEN b.last_full IS NULL OR b.last_full < DATEADD(DAY, -7, GETDATE())
             THEN N'【バックアップ】7日以上フルバックアップなし。' ELSE N'' END +
        CASE WHEN d.is_auto_shrink_on = 1
             THEN N'【自動圧縮】ON。断片化の原因になるためOFF推奨。' ELSE N'' END +
        CASE WHEN d.is_auto_close_on = 1
             THEN N'【自動クローズ】ON。性能低下の原因になるためOFF推奨。' ELSE N'' END +
        CASE WHEN d.is_trustworthy_on = 1 AND d.name <> N'msdb'
             THEN N'【TRUSTWORTHY】ON。移行先で必要か確認（セキュリティ上の注意点）。' ELSE N'' END +
        CASE WHEN d.is_encrypted = 1
             THEN N'【TDE】暗号化あり。移行先に証明書の移行が必須。' ELSE N'' END
    )                                        AS [指摘事項]
FROM sys.databases d
LEFT JOIN sizes s       ON s.database_id = d.database_id
LEFT JOIN last_backup b ON b.database_name = d.name
LEFT JOIN #perdb pd      ON pd.database_id = d.database_id
WHERE d.database_id > 4          -- システムDB（master, tempdb, model, msdb）は除外
ORDER BY d.name;

PRINT N'=== 1b. 指摘事項を1行ずつに展開（上の表の指摘事項は長いので、こちらで読むと楽です） ===';
;WITH last_backup AS (
    SELECT database_name,
           MAX(CASE WHEN type = 'D' THEN backup_finish_date END) AS last_full,
           MAX(CASE WHEN type = 'L' THEN backup_finish_date END) AS last_log
    FROM msdb.dbo.backupset GROUP BY database_name
)
SELECT d.name AS [DB名], f.finding AS [指摘事項]
FROM sys.databases d
LEFT JOIN last_backup b ON b.database_name = d.name
LEFT JOIN #perdb pd ON pd.database_id = d.database_id
CROSS APPLY (VALUES
    (CASE WHEN d.compatibility_level < 130 THEN N'【互換性】' + CAST(d.compatibility_level AS nvarchar(5)) + N'。130未満。移行先で上げる際はクエリ性能の検証が必要。' END),
    (CASE WHEN COALESCE(d.collation_name COLLATE DATABASE_DEFAULT, pd.collation COLLATE DATABASE_DEFAULT) COLLATE DATABASE_DEFAULT <> @server_collation COLLATE DATABASE_DEFAULT THEN N'【照合順序】' + CONVERT(nvarchar(128), COALESCE(d.collation_name COLLATE DATABASE_DEFAULT, pd.collation COLLATE DATABASE_DEFAULT)) COLLATE DATABASE_DEFAULT + N'。サーバー(' + CONVERT(nvarchar(128), @server_collation) COLLATE DATABASE_DEFAULT + N')と不一致。tempdbとの結合で照合順序エラーの可能性。' END),
    (CASE WHEN SUSER_SNAME(d.owner_sid) IS NULL THEN N'【所有者】所有者のログインが存在しない（孤立）。' END),
    (CASE WHEN d.page_verify_option_desc <> N'CHECKSUM' THEN N'【ページ検証】' + CONVERT(nvarchar(60), d.page_verify_option_desc) COLLATE DATABASE_DEFAULT + N'。CHECKSUMでない。' END),
    (CASE WHEN d.recovery_model_desc = N'FULL' AND b.last_log IS NULL THEN N'【ログ】完全復旧モデルなのにログバックアップ履歴なし（ログ肥大の原因）。' END),
    (CASE WHEN b.last_full IS NULL OR b.last_full < DATEADD(DAY, -7, GETDATE()) THEN N'【バックアップ】7日以上フルバックアップなし。' END),
    (CASE WHEN d.is_auto_shrink_on = 1 THEN N'【自動圧縮】ON。断片化の原因になるためOFF推奨。' END),
    (CASE WHEN d.is_auto_close_on = 1 THEN N'【自動クローズ】ON。性能低下の原因になるためOFF推奨。' END),
    (CASE WHEN d.is_trustworthy_on = 1 AND d.name <> N'msdb' THEN N'【TRUSTWORTHY】ON。移行先で必要か確認（セキュリティ上の注意点）。' END),
    (CASE WHEN d.is_encrypted = 1 THEN N'【TDE】暗号化あり。移行先に証明書の移行が必須。' END)
) f(finding)
WHERE d.database_id > 4 AND f.finding IS NOT NULL
ORDER BY d.name;

PRINT N'=== 2. ファイルの自動拡張設定 ===';
SELECT
    DB_NAME(mf.database_id)                  AS [DB名],
    mf.name                                  AS [論理名],
    mf.type_desc                             AS [種類],
    mf.physical_name                         AS [物理パス],
    CAST(mf.size AS bigint) * 8 / 1024                       AS [サイズMB],
    CASE WHEN mf.is_percent_growth = 1
         THEN CAST(mf.growth AS varchar(10)) + '%'
         ELSE CAST(CAST(mf.growth AS bigint) * 8 / 1024 AS varchar(20)) + ' MB' END AS [自動拡張],
    CASE mf.max_size WHEN -1 THEN N'無制限' WHEN 0 THEN N'拡張不可'
         ELSE CAST(CAST(mf.max_size AS bigint) * 8 / 1024 AS nvarchar(20)) + N' MB' END AS [上限],
    CASE
        WHEN mf.is_percent_growth = 1 THEN N'要確認：%指定の自動拡張。大きなDBでは1回の拡張が巨大になる'
        WHEN mf.growth = 0            THEN N'要確認：自動拡張OFF'
        WHEN mf.growth * 8 / 1024 < 64 THEN N'要確認：拡張幅が小さい（断片化・VLF増加の原因）'
        ELSE N''
    END                                      AS [メモ]
FROM sys.master_files mf
WHERE mf.database_id > 4
ORDER BY [DB名], mf.type, mf.file_id;

PRINT N'=== 3. ログのVLF数（多すぎると起動・復旧が遅くなる） ===';
-- 2016 SP2 以降は sys.dm_db_log_info、それより前は DBCC LOGINFO で数えた値
SELECT
    d.name                                   AS [DB名],
    pd.vlf                                   AS [VLF数],
    CASE WHEN pd.vlf > 1000 THEN N'要対処：VLFが多すぎる'
         WHEN pd.vlf > 300  THEN N'要確認：VLFがやや多い'
         ELSE N'' END                        AS [メモ]
FROM sys.databases d
JOIN #perdb pd ON pd.database_id = d.database_id
WHERE pd.vlf IS NOT NULL
ORDER BY pd.vlf DESC;

PRINT N'=== 4. 最後に整合性チェック(DBCC CHECKDB)が正常終了した日時 ===';
-- DBCC DBINFO の dbi_dbccLastKnownGood から取得（2016 SP2 未満でも取れる）。未実行は 1900-01-01。
SELECT
    d.name                                   AS [DB名],
    NULLIF(pd.last_good, '19000101')         AS [最終CHECKDB成功],
    CASE
        WHEN pd.last_good IS NULL OR pd.last_good < '19010101'
            THEN N'要対処：CHECKDBの実行記録なし。移行前に必ず実行を'
        WHEN pd.last_good < DATEADD(DAY, -30, GETDATE())
            THEN N'要確認：30日以上CHECKDBなし'
        ELSE N''
    END                                      AS [メモ]
FROM sys.databases d
JOIN #perdb pd ON pd.database_id = d.database_id
ORDER BY d.name;

IF EXISTS (SELECT 1 FROM #skipped)
BEGIN
    PRINT N'=== 警告：検査できなかったDB（照合順序・VLF数・CHECKDB日時は下記DBを含みません） ===';
    SELECT db_name AS [DB名], reason AS [理由] FROM #skipped;
END
ELSE
    PRINT N'全DBを検査しました（スキップなし）。';

DROP TABLE #perdb;
DROP TABLE #skipped;
DROP TABLE #dbinfo;
DROP TABLE #loginfo;
