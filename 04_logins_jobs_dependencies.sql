/*============================================================================
  04_logins_jobs_dependencies.sql
  SQL Server 移行前チェックキット - 「DBのバックアップだけでは移らないもの」の棚卸し
  （ログイン、ジョブ、リンクサーバー、DBメール、サーバートリガー、孤立ユーザー）

  対象   : SQL Server 2016 以降
  権限   : sysadmin 推奨
  影響   : 読み取りのみ
============================================================================*/
SET NOCOUNT ON;
-- sqlcmd など SSMS 以外から実行しても同じ結果になるよう、SSMS と同じ SET オプションにそろえる
-- (sqlcmd の既定は QUOTED_IDENTIFIER OFF で、FOR XML の .value() などがエラーになるため)
SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET ARITHABORT ON;

PRINT N'=== 1. ログイン（移行先で作り直しが必要） ===';
SELECT
    sp.name                                  AS [ログイン名],
    sp.type_desc                             AS [種類],
    sp.is_disabled                           AS [無効],
    sp.default_database_name                 AS [既定DB],
    sl.is_policy_checked                     AS [パスワードポリシー],
    sl.is_expiration_checked                 AS [有効期限チェック],
    LOGINPROPERTY(sp.name, 'PasswordLastSetTime') AS [パスワード最終変更],
    STUFF((
        SELECT N', ' + r.name
        FROM sys.server_role_members rm
        JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id
        WHERE rm.member_principal_id = sp.principal_id
        FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'') AS [サーバーロール],
    LTRIM(
        CASE WHEN sp.type = 'S' AND sp.principal_id <> 1 THEN N'【SQL認証】SIDとパスワードハッシュを保ったまま移す必要あり（sp_help_revlogin等）。' ELSE N'' END +
        CASE WHEN sp.type = 'S' AND sl.is_policy_checked = 0 THEN N'【ポリシー】パスワードポリシー無効。' ELSE N'' END +
        CASE WHEN sp.default_database_name IS NOT NULL AND DB_ID(sp.default_database_name) IS NULL
             THEN N'【既定DB】存在しないDBが既定になっている（ログイン失敗の原因）。' ELSE N'' END
    )                                        AS [指摘事項]
FROM sys.server_principals sp
LEFT JOIN sys.sql_logins sl ON sl.principal_id = sp.principal_id
WHERE sp.type IN ('S', 'U', 'G')
  AND sp.name NOT LIKE N'##%'
  AND sp.name NOT LIKE N'NT SERVICE\%'
  AND sp.name NOT LIKE N'NT AUTHORITY\%'
ORDER BY sp.type, sp.name;

PRINT N'=== 2. SQL Server エージェントのジョブ ===';
SELECT
    j.name                                   AS [ジョブ名],
    j.enabled                                AS [有効],
    SUSER_SNAME(j.owner_sid)                 AS [所有者],
    c.name                                   AS [カテゴリ],
    (SELECT COUNT(*) FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id) AS [ステップ数],
    STUFF((
        SELECT DISTINCT N', ' + s.subsystem
        FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id
        FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'') AS [ステップ種別],
    lr.last_run                              AS [最終実行],
    lr.last_status                           AS [最終結果],
    LTRIM(
        CASE WHEN SUSER_SNAME(j.owner_sid) IS NULL THEN N'【所有者】所有者のログインが存在しない。' ELSE N'' END +
        CASE WHEN EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id
                          AND s.subsystem IN (N'CmdExec', N'PowerShell', N'SSIS'))
             THEN N'【外部依存】CmdExec/PowerShell/SSISステップあり。ファイルパスや実行環境の移行を確認。' ELSE N'' END +
        CASE WHEN lr.last_status = N'失敗' THEN N'【失敗中】直近の実行が失敗している。' ELSE N'' END
    )                                        AS [指摘事項]
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.syscategories c ON c.category_id = j.category_id
OUTER APPLY (
    SELECT TOP (1)
        msdb.dbo.agent_datetime(h.run_date, h.run_time) AS last_run,
        CASE h.run_status WHEN 0 THEN N'失敗' WHEN 1 THEN N'成功' WHEN 2 THEN N'再試行'
                          WHEN 3 THEN N'取消' ELSE N'実行中' END AS last_status
    FROM msdb.dbo.sysjobhistory h
    WHERE h.job_id = j.job_id AND h.step_id = 0
    ORDER BY h.instance_id DESC
) lr
ORDER BY j.name;

PRINT N'=== 3. リンクサーバー ===';
SELECT
    s.name                                   AS [リンクサーバー名],
    s.product                                AS [製品],
    s.provider                               AS [プロバイダ],
    s.data_source                            AS [接続先],
    CASE WHEN s.provider IN (N'SQLNCLI', N'SQLNCLI10', N'SQLNCLI11')
         THEN N'【要対処】SQL Native Clientは廃止。MSOLEDBSQLへの切り替えが必要'
         WHEN s.provider LIKE N'Microsoft.Jet%'
         THEN N'【要対処】Jetは64bitで使用不可'
         ELSE N'' END                        AS [指摘事項]
FROM sys.servers s
WHERE s.is_linked = 1
ORDER BY s.name;

PRINT N'=== 4. サーバーレベルのトリガー・DBメール・資格情報 ===';
SELECT N'サーバートリガー' AS [種類], CONVERT(nvarchar(260), name) COLLATE DATABASE_DEFAULT AS [名前],
       CONVERT(nvarchar(260), CASE is_disabled WHEN 1 THEN N'無効' ELSE N'有効' END) COLLATE DATABASE_DEFAULT AS [状態]
FROM sys.server_triggers
UNION ALL
SELECT N'DBメールのプロファイル', CONVERT(nvarchar(260), name) COLLATE DATABASE_DEFAULT, N'' COLLATE DATABASE_DEFAULT
FROM msdb.dbo.sysmail_profile
UNION ALL
SELECT N'資格情報(Credential)', CONVERT(nvarchar(260), name) COLLATE DATABASE_DEFAULT, CONVERT(nvarchar(260), credential_identity) COLLATE DATABASE_DEFAULT
FROM sys.credentials
UNION ALL
SELECT N'エンドポイント', CONVERT(nvarchar(260), name) COLLATE DATABASE_DEFAULT, CONVERT(nvarchar(260), state_desc) COLLATE DATABASE_DEFAULT
FROM sys.endpoints WHERE endpoint_id > 5
UNION ALL
SELECT N'サーバー監査', CONVERT(nvarchar(260), name) COLLATE DATABASE_DEFAULT,
       CONVERT(nvarchar(260), CASE is_state_enabled WHEN 1 THEN N'有効' ELSE N'無効' END) COLLATE DATABASE_DEFAULT
FROM sys.server_audits;

PRINT N'=== 5. 孤立ユーザー（DB側のユーザーに対応するログインがない） ===';
IF OBJECT_ID('tempdb..#orphans') IS NOT NULL DROP TABLE #orphans;
CREATE TABLE #orphans (db_name sysname, user_name sysname, type_desc nvarchar(60));
IF OBJECT_ID('tempdb..#skipped') IS NOT NULL DROP TABLE #skipped;
CREATE TABLE #skipped (db_name sysname, reason nvarchar(2000));
INSERT INTO #skipped
SELECT name,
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
    SET @sql = N'USE ' + QUOTENAME(@db) + N';
    INSERT INTO #orphans
    SELECT DB_NAME(), dp.name, dp.type_desc
    FROM sys.database_principals dp
    LEFT JOIN sys.server_principals sp ON sp.sid = dp.sid
    WHERE dp.type = ''S''
      AND dp.authentication_type = 1        -- 1 = ログインに対応するSQLユーザー（0=ログインなし、2=包含DBユーザーは除外）
      AND dp.principal_id > 4
      AND sp.sid IS NULL;';
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        PRINT N'スキップ: ' + @db + N'（' + ERROR_MESSAGE() + N'）';
        INSERT INTO #skipped VALUES (@db, ERROR_MESSAGE());
    END CATCH;
    FETCH NEXT FROM db_cur INTO @db;
END
CLOSE db_cur;
DEALLOCATE db_cur;

SELECT db_name AS [DB名], user_name AS [ユーザー名], type_desc AS [種類],
       N'ALTER USER ' + QUOTENAME(user_name) + N' WITH LOGIN = ' + QUOTENAME(user_name) + N';' AS [修正例（ログイン作成後）]
FROM #orphans
ORDER BY db_name, user_name;

IF EXISTS (SELECT 1 FROM #skipped)
BEGIN
    PRINT N'=== 警告：検査できなかったDB（孤立ユーザーの結果は不完全です） ===';
    SELECT db_name AS [DB名], reason AS [理由] FROM #skipped;
END

DROP TABLE #skipped;
DROP TABLE #orphans;
