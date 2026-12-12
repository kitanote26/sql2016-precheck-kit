/*============================================================================
  91_drop_test_db.sql
  90_create_test_db.sql で作ったテストDBを削除する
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
