<#
  run_tests.ps1  移行前チェックキットの自動テスト
  使い方: powershell -ExecutionPolicy Bypass -File tests\run_tests.ps1 -Server "(localdb)\MSSQLLocalDB" -Label 2016localdb
  流れ  : 91(掃除) → 90(問題のあるテストDBを作成) → 01〜04 を sqlcmd で実行 → 期待する指摘が出たか判定 → 91(片付け)
  注意  : 90/91 はテストDB PrecheckTest を作成・削除します。検証環境でのみ実行してください。
          sqlcmd には -I を付けません（スクリプト自身が SET オプションを整えているかも確認するため）。
#>
param(
    [Parameter(Mandatory = $true)][string]$Server,
    [Parameter(Mandatory = $true)][string]$Label,
    [string]$KitDir = ''
)
$ErrorActionPreference = 'Stop'
$kit = if ($KitDir) { $KitDir } else { Split-Path -Parent $PSScriptRoot }
$out = Join-Path $PSScriptRoot ("out\" + $Label)
New-Item -ItemType Directory -Force -Path $out | Out-Null

function Invoke-Kit([string]$name) {
    $in = Join-Path $kit ($name + '.sql')
    $o  = Join-Path $out ($name + '.txt')
    & sqlcmd -S $Server -E -f 'i:65001,o:65001' -W -s '|' -w 4000 -m-1 -i $in -o $o
    return (Get-Content -LiteralPath $o -Encoding UTF8)
}
function Invoke-Query([string]$q) {
    $r = & sqlcmd -S $Server -E -h -1 -W -Q ("SET NOCOUNT ON; " + $q)
    return (($r | Where-Object { $_ -ne '' }) -join '').Trim()
}

if ($Server -like '(localdb)*') { & sqllocaldb start ($Server -replace '^\(localdb\)\\', '') | Out-Null }

$version = Invoke-Query "SELECT CONVERT(varchar(20), SERVERPROPERTY('ProductVersion')) + ' ' + CONVERT(varchar(20), SERVERPROPERTY('ProductLevel')) + ' ' + CONVERT(varchar(60), SERVERPROPERTY('Edition'))"
$major   = [int](Invoke-Query "SELECT CONVERT(int, SERVERPROPERTY('ProductMajorVersion'))")

$o = @{}
Invoke-Kit '91_drop_test_db' | Out-Null
$o['90'] = Invoke-Kit '90_create_test_db'
$o['01'] = Invoke-Kit '01_server_inventory'
$o['02'] = Invoke-Kit '02_database_inventory'
$o['03'] = Invoke-Kit '03_deprecated_features'
$o['04'] = Invoke-Kit '04_logins_jobs_dependencies'
Invoke-Kit '91_drop_test_db' | Out-Null
$leftover = Invoke-Query "SELECT CASE WHEN DB_ID(N'PrecheckTest') IS NULL AND SUSER_ID(N'precheck_tmp') IS NULL AND NOT EXISTS (SELECT 1 FROM sys.servers WHERE name = N'PRECHECK_LS') AND NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'precheck_role') AND NOT EXISTS (SELECT 1 FROM master.sys.certificates WHERE name = N'precheck_cert') AND NOT EXISTS (SELECT 1 FROM sys.messages WHERE message_id = 250001) THEN 'clean' ELSE 'left' END"

$results = New-Object System.Collections.Generic.List[object]
function Check([string]$file, [string]$desc, [bool]$ok) {
    $results.Add([pscustomobject]@{ File = $file; Check = $desc; Result = $(if ($ok) { 'OK' } else { 'NG' }) })
}
function Has([string]$file, [string]$text, [string]$desc) {
    Check $file $desc ([bool]($o[$file] | Where-Object { $_.Contains($text) }))
}
function HasRe([string]$file, [string]$re, [string]$desc) {
    Check $file $desc ([bool]($o[$file] | Where-Object { $_ -match $re }))
}
function NotRe([string]$file, [string]$re, [string]$desc) {
    Check $file $desc (-not ($o[$file] | Where-Object { $_ -match $re }))
}

# 共通: エラー(レベル11以上)が1件もないこと
foreach ($k in '90','01','02','03','04') { NotRe $k 'Msg \d+, Level (1[1-9]|2\d)' 'エラー(Level 11以上)なし' }

# 01
Has '01' '=== 5. サービスアカウント ===' '最後のセクションまで実行された'
if ($major -eq 13) { Has '01' 'SQL Server 2016（2026/7/14 延長サポート終了済み）' '2016を判定' }
HasRe '01' '^max server memory \(MB\)\|' '構成オプションが出る'

# 02
Has '02' 'PrecheckTest|【互換性】110。' '互換性レベル110を指摘'
HasRe '02' '^PrecheckTest\|【照合順序】Latin1_General_CI_AS。サーバー\(' '照合順序の不一致を指摘(AUTO_CLOSEで閉じていても)'
Has '02' 'PrecheckTest|【ページ検証】TORN_PAGE_DETECTION。' 'TORN_PAGEを指摘'
Has '02' 'PrecheckTest|【ログ】完全復旧モデルなのにログバックアップ履歴なし' 'ログバックアップなしを指摘'
Has '02' 'PrecheckTest|【バックアップ】7日以上フルバックアップなし。' 'フルバックアップなしを指摘'
Has '02' 'PrecheckTest|【自動圧縮】ON' '自動圧縮ONを指摘'
Has '02' 'PrecheckTest|【自動クローズ】ON' '自動クローズONを指摘'
Has '02' '要確認：%指定の自動拡張' '%指定の自動拡張を指摘'
Has '02' '要確認：拡張幅が小さい' '小さい拡張幅を指摘'
HasRe '02' '^PrecheckTest\|\d+\|' 'VLF数が出る(2016 SP2未満でも)'
Has '02' 'PrecheckTest|NULL|要対処：CHECKDBの実行記録なし' 'CHECKDB記録なしを指摘'
Has '02' '全DBを検査しました（スキップなし）。' '検査できなかったDBなし'

# 03
foreach ($t in 'text','ntext','image') { Has '03' ("|TABLE COLUMN|" + $t + "型の列|") ($t + '型の列を検出') }
Has '03' 'usp_LegacyDelete|SQL_STORED_PROCEDURE|SET ROWCOUNT|' 'SET ROWCOUNTを検出'
Has '03' '|DBCC DBREINDEX|' 'DBCC DBREINDEXを検出'
Has '03' '|sp_depends|' 'sp_dependsを検出'
Has '03' '|旧システムテーブル参照|' 'sysobjects参照を検出'
Has '03' '|NOLOCKヒント|' 'NOLOCKを検出'
Has '03' '全DBを検査しました（スキップなし）。' '検査できなかったDBなし'
# 区切り文字が空白でない書き方も拾えること（v0.6）
Has '03' 'usp_LegacyTypes(@p2)|SQL_STORED_PROCEDURE|ntext型のパラメータ|' 'ntext型のパラメータを検出(カタログから)'
Has '03' 'usp_LegacyTypes|SQL_STORED_PROCEDURE|text型|' 'text型を検出(Body text, の形)'
Has '03' 'usp_LegacyTypes|SQL_STORED_PROCEDURE|image型|' 'image型を検出(Pic image) の形)'
Has '03' 'usp_LegacyTypes|SQL_STORED_PROCEDURE|ntext型|' 'ntext型を検出(AS ntext) の形)'
Has '03' 'usp_LegacyTypes|SQL_STORED_PROCEDURE|NOLOCKヒント|' 'NOLOCKを検出(WITH(NOLOCK) の形)'
# 誤検知しないこと
NotRe '03' '\|usp_ModernOk\|' '誤検知なし(st.text / dm_exec_sql_text / @TextBox / @ImageUrl)'
# 1. の非推奨カウンタ：行が出るか、取れない環境なら警告が出ること（黙って空はNG）
$sec = $false; $rows = 0
foreach ($l in $o['03']) {
    if ($l.StartsWith('=== 1.')) { $sec = $true; continue }
    if ($l.StartsWith('=== 2.')) { break }
    if ($sec -and $l -match '\|\d+$') { $rows++ }
}
$warned = [bool]($o['03'] | Where-Object { $_.Contains('パフォーマンスカウンタを取得できません') })
Check '03' '非推奨カウンタ：結果あり、または取得不可の警告' (($rows -gt 0) -or $warned)

# 04
Has '04' '=== 6. その他' '最後のセクションまで実行された'
HasRe '04' '^PRECHECK_LS\|.*SQL Native Client' 'リンクサーバーの旧プロバイダ(SQLNCLI)を指摘'
Has '04' 'ユーザー定義サーバーロール|precheck_role|' 'ユーザー定義サーバーロールを検出'
Has '04' 'サーバーレベルの権限|precheck_role|GRANT VIEW SERVER STATE|' 'サーバーレベルの権限を検出'
Has '04' 'リンクサーバーのログイン対応|PRECHECK_LS|' 'リンクサーバーのログイン対応を検出'
HasRe '04' '^証明書\(master\)\|precheck_cert\|' 'masterの証明書を検出'
HasRe '04' '^ユーザー定義エラーメッセージ\|250001 ' 'ユーザー定義エラーメッセージを検出'
Has '04' 'Service Broker|PrecheckTest|' 'Service Brokerを検出'
if ($o['90'] | Where-Object { $_.Contains('precheck_op: 作成') }) { Has '04' 'Agentのオペレーター|precheck_op|' 'Agentのオペレーターを検出' }
Has '04' '6. の全項目を確認しました（スキップなし）。' '6. で確認できなかった項目なし'
NotRe '04' 'Data Collector\\' '誤検知なし(標準のData Collectorパッケージ)'
NotRe '04' 'MS_SQLEnableSystemAssemblyLoadingKey' '誤検知なし(SQL Server が作る非対称キー)'
Has '04' 'PrecheckTest|precheck_tmp|SQL_USER|' '孤立ユーザーを検出'
NotRe '04' '^sa\|SQL_LOGIN\|.*【SQL認証】' 'saを移行指摘に含めない'

# 片付け
Check '91' 'テスト用のDB・ログイン・サーバーオブジェクトが残っていない' ($leftover -eq 'clean')

# 結果
$ng = @($results | Where-Object { $_.Result -eq 'NG' }).Count
$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
$md = New-Object System.Collections.Generic.List[string]
$md.Add("# テスト結果: $Label")
$md.Add("")
$md.Add("- 実行日時: $stamp")
$md.Add("- 接続先: $Server")
$md.Add("- バージョン: $version")
$md.Add("- 結果: $($results.Count - $ng) / $($results.Count) OK")
$md.Add("")
$md.Add("| スクリプト | 確認内容 | 結果 |")
$md.Add("|---|---|---|")
foreach ($r in $results) { $md.Add("| $($r.File) | $($r.Check) | $($r.Result) |") }
[System.IO.File]::WriteAllLines((Join-Path $out 'test_result.md'), $md, (New-Object System.Text.UTF8Encoding($false)))
$md | ForEach-Object { Write-Output $_ }
if ($ng -gt 0) { exit 1 } else { exit 0 }
