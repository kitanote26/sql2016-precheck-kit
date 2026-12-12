# 検証ログ

キットが「仕込んだ問題をきちんと検出するか」「エラーで止まらないか」を、実機で確かめた記録です。
手順はすべて `tests/run_tests.cmd` で自動化しており、同じ結果を誰でも再現できます。

## 2026-12-13 v0.5

### 環境

| | SQL Server 2016 | SQL Server 2025 |
|---|---|---|
| 接続先 | `(localdb)\MSSQLLocalDB` | `localhost` |
| バージョン | 13.0.4001.0 **SP1** Express Edition (64-bit)（Visual Studio 付属の LocalDB） | 17.0.1000.7 RTM Enterprise Developer Edition (64-bit) |
| サーバー照合順序 | SQL_Latin1_General_CP1_CI_AS | Japanese_CI_AS |
| 実行方法 | sqlcmd 15.0（`-I` なし） | 同左 |

### テストDB（90_create_test_db.sql）に仕込んだ問題

互換性レベル110、サーバーと違う照合順序（Latin1_General_CI_AS）、ページ検証 TORN_PAGE_DETECTION、完全復旧モデルでログバックアップなし、
フルバックアップなし、自動圧縮ON、自動クローズON、%指定と1MBの自動拡張、CHECKDB未実行、text/ntext/image 列、
SET ROWCOUNT・sysobjects・sp_depends・DBCC DBREINDEX・NOLOCK を使うストアド、孤立ユーザー。

### 結果

| | v0.4（修正前） | v0.5（修正後） |
|---|---|---|
| SQL Server 2016 SP1 | **25 / 34 OK**（9件 NG） | **34 / 34 OK** |
| SQL Server 2025 | — | **33 / 33 OK**（2016判定の1項目は対象外） |

### 2016 実機で見つかった不具合（v0.5 で修正）

1. **sqlcmd で実行すると 04 が先頭でエラー終了する**
   `Msg 1934 ... SET options have incorrect settings: 'QUOTED_IDENTIFIER'`。
   sqlcmd は既定で QUOTED_IDENTIFIER が OFF のため、FOR XML の `.value()` が使えない。SSMS では起きないので、これまで気づけなかった。
   ログイン・ジョブ・リンクサーバー・孤立ユーザーのすべてが出力されない。2016 に限らず、sqlcmd やジョブから実行すると全バージョンで起きる。
   → 各スクリプトの先頭で `SET QUOTED_IDENTIFIER ON` などを明示。

2. **2016 SP2 未満では 02 が VLF数の所でエラーになり、その後ろが全部出ない**
   `Msg 208 Invalid object name 'sys.dm_db_log_info'`。READMEには「この項目がエラーになる」と書いていたが、
   実際にはバッチ全体が止まり、最終CHECKDB日時と「検査できなかったDB」の警告まで消えていた。
   → `sys.dm_db_log_info` が無ければ `DBCC LOGINFO` で数える。CHECKDB日時は全バージョンで `DBCC DBINFO` から取る。

3. **AUTO_CLOSE が ON のDBで、照合順序の不一致を見逃す**
   閉じているDBは `sys.databases.collation_name` が NULL になり、`DATABASEPROPERTYEX` でも NULL。
   Express / LocalDB では新しいDBの AUTO_CLOSE が既定で ON なので、小規模な2016環境ほど当たりやすい。
   → DBの中に入って照合順序を取り直す。

4. **LocalDB では非推奨機能のカウンタが1件も取れず、黙って空になる**
   `sys.dm_os_performance_counters` が0行。結果が空だと「非推奨機能は使われていない」と誤解しやすい。
   → カウンタ自体が取れない環境では警告を表示。（サービス情報が取れない場合も同様に表示）

### テストで確認している項目（34項目）

- 全スクリプト：Level 11 以上のエラーが出ないこと
- 01：最後のセクションまで実行される／2016を「延長サポート終了済み」と判定する／構成オプションが出る
- 02：互換性110・照合順序不一致・TORN_PAGE・ログバックアップなし・フルバックアップなし・自動圧縮・自動クローズ・%指定の拡張・小さい拡張幅・VLF数・CHECKDB記録なし を指摘し、検査できなかったDBがないこと
- 03：text/ntext/image列、SET ROWCOUNT、DBCC DBREINDEX、sp_depends、sysobjects、NOLOCK を検出し、スキップしたDBがないこと。非推奨カウンタは「結果あり」か「取得不可の警告」のどちらか
- 04：最後まで実行され、孤立ユーザーを検出し、sa を移行指摘に含めないこと
- 91：テストDBとテスト用ログインが残っていないこと

### まだ確認していないこと

- SQL Server 2016 **SP2 / SP3** の実機（`sys.dm_db_log_info` がある側の経路は 2025 で確認）
- Standard / Enterprise エディションの 2016、SQL Server エージェントのジョブがある環境、リンクサーバーがある環境
- 2017 / 2019 / 2022
