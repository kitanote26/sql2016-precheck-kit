/*============================================================================
  91_drop_test_db.sql
  90_create_test_db.sql で作ったテストDBと、サーバー側のテスト用オブジェクトを削除する
============================================================================*/
USE master;
IF DB_ID(N'PrecheckTest') IS NOT NULL
BEGIN
    ALTER DATABASE PrecheckTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE PrecheckTest;
    PRINT N'PrecheckTest を削除しました。';
END
ELSE
    PRINT N'PrecheckTest はありません。';

IF SUSER_ID(N'precheck_tmp') IS NOT NULL
    DROP LOGIN precheck_tmp;

IF EXISTS (SELECT 1 FROM sys.servers WHERE name = N'PRECHECK_LS')
    EXEC sp_dropserver @server = N'PRECHECK_LS', @droplogins = 'droplogins';
IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'precheck_role' AND type = 'R')
BEGIN
    REVOKE VIEW SERVER STATE FROM precheck_role;
    DROP SERVER ROLE precheck_role;
END;
IF EXISTS (SELECT 1 FROM master.sys.certificates WHERE name = N'precheck_cert')
    EXEC (N'USE master; DROP CERTIFICATE precheck_cert;');
IF EXISTS (SELECT 1 FROM sys.messages WHERE message_id = 250001)
    EXEC sp_dropmessage @msgnum = 250001, @lang = 'all';
BEGIN TRY
    EXEC (N'IF EXISTS (SELECT 1 FROM msdb.dbo.sysoperators WHERE name = N''precheck_op'')
              EXEC msdb.dbo.sp_delete_operator @name = N''precheck_op'';');
END TRY
BEGIN CATCH
    PRINT ERROR_MESSAGE();
END CATCH;
