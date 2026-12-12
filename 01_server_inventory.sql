/*============================================================================
  01_server_inventory.sql
  SQL Server 移行前チェックキット - サーバー全体の棚卸し

  対象   : SQL Server 2016 以降（2016 SP1 と 2025 で実機確認済み）
  権限   : VIEW SERVER STATE（sysadmin なら問題なし）
  影響   : 読み取りのみ。設定やデータは一切変更しません。
============================================================================*/
SET NOCOUNT ON;
-- sqlcmd など SSMS 以外から実行しても同じ結果になるよう、SSMS と同じ SET オプションにそろえる
-- (sqlcmd の既定は QUOTED_IDENTIFIER OFF で、FOR XML の .value() などがエラーになるため)
SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET ARITHABORT ON;

PRINT N'=== 1. バージョン・エディション ===';
SELECT
    SERVERPROPERTY('MachineName')            AS [マシン名],
    SERVERPROPERTY('ServerName')             AS [サーバー名],
    SERVERPROPERTY('ProductVersion')         AS [製品バージョン],
    SERVERPROPERTY('ProductLevel')           AS [SP/RTM],
    SERVERPROPERTY('ProductUpdateLevel')     AS [CU],
    SERVERPROPERTY('Edition')                AS [エディション],
    SERVERPROPERTY('Collation')              AS [サーバー照合順序],
    SERVERPROPERTY('IsClustered')            AS [クラスタ構成],
    SERVERPROPERTY('IsHadrEnabled')          AS [AlwaysOn有効],
    CASE CAST(SERVERPROPERTY('ProductMajorVersion') AS int)
        WHEN 13 THEN N'SQL Server 2016（2026/7/14 延長サポート終了済み）'
        WHEN 14 THEN N'SQL Server 2017'
        WHEN 15 THEN N'SQL Server 2019'
        WHEN 16 THEN N'SQL Server 2022'
        WHEN 17 THEN N'SQL Server 2025'
        ELSE N'その他・不明'
    END                                      AS [判定];

PRINT N'=== 2. OS・ハードウェア ===';
SELECT
    cpu_count                                AS [論理CPU数],
    hyperthread_ratio                        AS [HT比],
    physical_memory_kb / 1024                AS [物理メモリMB],
    sqlserver_start_time                     AS [SQL起動日時],
    DATEDIFF(DAY, sqlserver_start_time, GETDATE()) AS [連続稼働日数],
    virtual_machine_type_desc                AS [仮想化]
FROM sys.dm_os_sys_info;

-- sys.dm_os_host_info は 2017 以降にしかないため、2016 では Windows のバージョンだけ表示
IF CAST(SERVERPROPERTY('ProductMajorVersion') AS int) >= 14
    EXEC (N'SELECT host_platform AS [プラットフォーム], host_distribution AS [OS], host_release AS [OSリリース] FROM sys.dm_os_host_info;');
ELSE
    SELECT windows_release AS [Windowsリリース], windows_service_pack_level AS [SP]
    FROM sys.dm_os_windows_info;

PRINT N'=== 3. 主要な構成オプション（既定値と違うもの） ===';
;WITH defaults AS (
    SELECT * FROM (VALUES
        (N'max server memory (MB)',        2147483647),
        (N'min server memory (MB)',        0),
        (N'max degree of parallelism',     0),
        (N'cost threshold for parallelism',5),
        (N'optimize for ad hoc workloads', 0),
        (N'backup compression default',    0),
        (N'xp_cmdshell',                   0),
        (N'clr enabled',                   0),
        (N'Ole Automation Procedures',     0),
        (N'remote admin connections',      0),
        (N'Database Mail XPs',             0)
    ) v(name, default_value)
)
SELECT
    c.name                                   AS [オプション],
    CAST(c.value_in_use AS bigint)           AS [現在値],
    d.default_value                          AS [既定値],
    CASE
        WHEN c.name = N'max server memory (MB)' AND CAST(c.value_in_use AS bigint) = 2147483647
            THEN N'要確認：上限未設定。移行先では物理メモリに合わせて設定を'
        WHEN c.name = N'xp_cmdshell' AND CAST(c.value_in_use AS int) = 1
            THEN N'要確認：有効。移行先で必要か、セキュリティ上の扱いを確認'
        WHEN c.name = N'clr enabled' AND CAST(c.value_in_use AS int) = 1
            THEN N'要確認：CLR使用。2017以降は clr strict security の影響あり'
        WHEN CAST(c.value_in_use AS bigint) <> d.default_value
            THEN N'既定値から変更あり（移行先にも同じ設定が必要か確認）'
        ELSE N''
    END                                      AS [メモ]
FROM sys.configurations c
JOIN defaults d ON d.name = c.name
ORDER BY c.name;

PRINT N'=== 4. 有効なトレースフラグ ===';
DBCC TRACESTATUS(-1) WITH NO_INFOMSGS;

PRINT N'=== 5. サービスアカウント ===';
SELECT
    servicename                              AS [サービス],
    service_account                          AS [実行アカウント],
    startup_type_desc                        AS [スタートアップ],
    status_desc                              AS [状態]
FROM sys.dm_server_services;
IF NOT EXISTS (SELECT 1 FROM sys.dm_server_services)
    PRINT N'（サービス情報を取得できませんでした。LocalDB や権限不足の場合は空になります。サービス管理ツールで確認してください）';
