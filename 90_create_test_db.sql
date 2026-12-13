/*============================================================================
  90_create_test_db.sql
  キットの動作確認用：わざと「問題のある」テストDBを作る
  ※ 開発・検証用の環境でのみ実行してください。本番では実行しないこと。

  作るもの : データベース PrecheckTest（とテスト用ログイン precheck_tmp を一時的に作成→削除）
             サーバー側にも次のテスト用オブジェクトを作ります（04 の 6. の確認用。91 で削除）
             サーバーロール precheck_role、リンクサーバー PRECHECK_LS、master の証明書 precheck_cert、
             エラーメッセージ 250001、Agent オペレーター precheck_op（作れる環境のみ）
  片付け   : 91_drop_test_db.sql
============================================================================*/
SET NOCOUNT ON;
-- sqlcmd など SSMS 以外から実行しても同じ結果になるよう、SSMS と同じ SET オプションにそろえる
-- (sqlcmd の既定は QUOTED_IDENTIFIER OFF で、FOR XML の .value() などがエラーになるため)
SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET ARITHABORT ON;
USE master;

IF DB_ID(N'PrecheckTest') IS NOT NULL
BEGIN
    ALTER DATABASE PrecheckTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE PrecheckTest;
END;

-- 照合順序をあえてサーバーと違うものに、自動拡張を%指定・小さい幅に
CREATE DATABASE PrecheckTest
    COLLATE Latin1_General_CI_AS;
ALTER DATABASE PrecheckTest MODIFY FILE (NAME = N'PrecheckTest',     FILEGROWTH = 10%);
ALTER DATABASE PrecheckTest MODIFY FILE (NAME = N'PrecheckTest_log', FILEGROWTH = 1MB);

-- 古い互換性レベル、自動圧縮・自動クローズON、ページ検証をTORN_PAGEに、完全復旧モデル（ログバックアップなし）
ALTER DATABASE PrecheckTest SET COMPATIBILITY_LEVEL = 110;
ALTER DATABASE PrecheckTest SET AUTO_SHRINK ON;
-- 自動クローズON（Express/LocalDBの既定）。閉じたDBは sys.databases の照合順序が NULL になるため、その対策の確認用
ALTER DATABASE PrecheckTest SET AUTO_CLOSE ON;
ALTER DATABASE PrecheckTest SET PAGE_VERIFY TORN_PAGE_DETECTION;
ALTER DATABASE PrecheckTest SET RECOVERY FULL;
GO

USE PrecheckTest;
GO

-- 非推奨のデータ型を含むテーブル
CREATE TABLE dbo.LegacyNote (
    NoteId   int IDENTITY(1,1) PRIMARY KEY,
    Body     text  NULL,
    BodyJ    ntext NULL,
    Picture  image NULL
);
GO

-- 非推奨の書き方を含むストアド（SQL Server 2025でもまだ作成・実行できるもの）
CREATE PROCEDURE dbo.usp_LegacyDelete
AS
BEGIN
    SET ROWCOUNT 100;
    DELETE FROM dbo.LegacyNote WHERE NoteId < 0;
    SET ROWCOUNT 0;

    SELECT name FROM sysobjects WHERE xtype = 'U';
    EXEC sp_depends N'dbo.LegacyNote';
END;
GO

CREATE PROCEDURE dbo.usp_LegacyMaintenance
AS
BEGIN
    DBCC DBREINDEX (N'dbo.LegacyNote');
    SELECT * FROM dbo.LegacyNote WITH (NOLOCK);
END;
GO

-- 孤立ユーザーを作る（ログインを作ってユーザーに紐づけ、ログインだけ消す）
USE master;
IF SUSER_ID(N'precheck_tmp') IS NULL
    CREATE LOGIN precheck_tmp WITH PASSWORD = N'Pr3check!Tmp#2026', CHECK_POLICY = OFF;
GO
USE PrecheckTest;
CREATE USER precheck_tmp FOR LOGIN precheck_tmp;
GO
USE master;
DROP LOGIN precheck_tmp;
GO

-- 03 の検索パターンの確認用：区切り文字が空白でない書き方（旧版の検索では見逃していた）
USE PrecheckTest;
GO
CREATE PROCEDURE dbo.usp_LegacyTypes @p1 int, @p2 ntext
AS
BEGIN
    DECLARE @tv TABLE (Id int,Body text,Pic image);
    SELECT CAST(N'a' AS ntext) AS c;
    SELECT NoteId FROM dbo.LegacyNote WITH(NOLOCK);
END;
GO
-- 03 の誤検知の確認用：名前に text / image を含むものは使うが、非推奨型や非推奨構文は使っていない
-- （このコメントは GO の前に置く。CREATE の直前に書くと定義の一部として保存され、コメント中の単語を拾ってしまうため）
GO
CREATE PROCEDURE dbo.usp_ModernOk
AS
BEGIN
    SELECT st.text, qs.execution_count
    FROM sys.dm_exec_query_stats qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) st;
    DECLARE @TextBox nvarchar(max) = N'', @ImageUrl varchar(200) = '';
    SELECT TOP (10) NoteId FROM dbo.LegacyNote ORDER BY NoteId;
END;
GO

-- 04 の 6. の確認用：サーバー側にあって DB のバックアップでは移らないもの
USE master;
ALTER DATABASE PrecheckTest SET ENABLE_BROKER WITH ROLLBACK IMMEDIATE;
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'precheck_role')
    CREATE SERVER ROLE precheck_role;
GRANT VIEW SERVER STATE TO precheck_role;
IF NOT EXISTS (SELECT 1 FROM sys.servers WHERE name = N'PRECHECK_LS')
BEGIN
    EXEC sp_addlinkedserver @server = N'PRECHECK_LS', @srvproduct = N'', @provider = N'SQLNCLI11', @datasrc = N'localhost';
    EXEC sp_addlinkedsrvlogin @rmtsrvname = N'PRECHECK_LS', @useself = N'False', @locallogin = NULL,
                              @rmtuser = N'precheck_rmt', @rmtpassword = N'Pr3check!Rmt#2026';
END;
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = N'precheck_cert')
    CREATE CERTIFICATE precheck_cert ENCRYPTION BY PASSWORD = N'Pr3check!Cert#2026' WITH SUBJECT = N'precheck test';
IF NOT EXISTS (SELECT 1 FROM sys.messages WHERE message_id = 250001)
    EXEC sp_addmessage @msgnum = 250001, @severity = 16, @msgtext = N'precheck test message', @lang = 'us_english';
BEGIN TRY
    -- Agent の表は環境によって無いことがあるので動的SQLで（無ければスキップ）
    EXEC (N'IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysoperators WHERE name = N''precheck_op'')
              EXEC msdb.dbo.sp_add_operator @name = N''precheck_op'', @email_address = N''precheck@example.invalid'';');
    PRINT N'オペレーター precheck_op: 作成';
END TRY
BEGIN CATCH
    PRINT N'オペレーター precheck_op: スキップ（' + ERROR_MESSAGE() + N'）';
END CATCH;
GO

-- 非推奨機能のカウンタを増やすため、非推奨の書き方を実際に何度か実行しておく
USE PrecheckTest;
EXEC dbo.usp_LegacyDelete;
EXEC dbo.usp_LegacyDelete;
GO

PRINT N'テストDB PrecheckTest を作成しました。01〜04 のスクリプトを実行して、指摘が出るか確認してください。';
