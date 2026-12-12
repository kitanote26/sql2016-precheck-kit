/*============================================================================
  90_create_test_db.sql
  キットの動作確認用：わざと「問題のある」テストDBを作る
  ※ 開発・検証用の環境でのみ実行してください。本番では実行しないこと。

  作るもの : データベース PrecheckTest（とテスト用ログイン precheck_tmp を一時的に作成→削除）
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

-- 非推奨機能のカウンタを増やすため、非推奨の書き方を実際に何度か実行しておく
USE PrecheckTest;
EXEC dbo.usp_LegacyDelete;
EXEC dbo.usp_LegacyDelete;
GO

PRINT N'テストDB PrecheckTest を作成しました。01〜04 のスクリプトを実行して、指摘が出るか確認してください。';
