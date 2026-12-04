# 資材整合性チェック

## 概要

Gitから取得したローカル資材と、各環境のリリース資材を比較します。対象はSQL ServerのDDL・登録済みデータ、Linuxのファイル、S3オブジェクトです。

Linux上のファイルは中身をSHA-256でハッシュ化し、資材ごとに比較します。

S3はオブジェクトの中身をSHA-256でハッシュ化して比較し、0byteでキーの末尾が `/` のオブジェクトの有無も確認します。

DBはGitのDDL・DMLを適用したローカルの比較専用DBを用意し、対象環境と同じ形式で定義・登録済みデータを出力してハッシュを比較します。

比較した結果をExcelに出力します。

## 全体構成

機能フォルダを最上位に置いています。機能の実行は、各機能フォルダ配下の `実行.cmd` をダブルクリックして行います。PS1・SH・TTL・SQLの各ファイルは、`実行.cmd` から呼び出される処理で使用します。`6_共通処理` は各機能の共通ライブラリで、直接実行する入口や出力はありません。

プログラムは `scripts`、生成物は同じ機能の `outputs` に置きます。`outputs` は実行時に自動作成し、Git管理から除外します。

### 利用の流れ

Git資材を取得し、DBを比較する場合は比較専用DBを最新化します。各環境で収集したアーカイブを比較用Windowsに配置し、比較レポートを作成します。既存のGitリポジトリを使用する場合は2を省略でき、収集済み環境同士だけで比較する場合は2・3の実行は不要です。

2・3・4・5は、それぞれの `実行.cmd` で起動します。3は設定したリポジトリのSQL、4はLOCALの収集設定を参照します。5は必要な資材・DB・実行記録・収集アーカイブを読み取ります。

```mermaid
flowchart LR
    GIT["2_Git資材の取得<br/>比較用Windows"]
    SOURCE["Git資材のフォルダ"]
    UPDATE["3_ローカルDB最新化<br/>比較用Windows"]
    DB[("SQL Server内の<br/>比較専用DB")]
    COLLECT["4_環境情報の収集<br/>各環境の踏み台から<br/>DB・FILE・S3を収集"]
    ARCHIVE["踏み台Windowsに出力<br/>環境の収集アーカイブ<br/>ZIP／tar.gz"]
    COMPARE["5_比較レポート作成<br/>比較用Windows"]
    REPORT["5_比較レポート作成/outputs/<br/>comparison.xlsx・差分詳細ファイル"]
    GIT -->|取得・同期| SOURCE
    SOURCE -->|指定したDDL・DML| UPDATE
    UPDATE -->|DB再作成・適用| DB
    SOURCE -.->|FILE・S3の比較元に指定した場合| COMPARE
    DB -.->|ローカルDBも比較する場合| COMPARE
    COLLECT -->|収集・圧縮| ARCHIVE
    ARCHIVE ==>|比較用Windowsへ手動コピーして入力| COMPARE
    COMPARE -->|比較結果を出力| REPORT
    linkStyle 6 stroke:#d97706,stroke-width:3px
```

<a id="outputs"></a>

### 出力一覧

ツール内のパスは最上位フォルダからの相対パスです。Linuxの一時フォルダとSQL Server内のDBは、各欄に記載した場所に作成します。

| 区分 | 作成元（実行場所） | 出力物 | 出力場所 | 参照元・用途 |
|---|---|---|---|---|
| 生成物 | 2_Git資材の取得<br>（比較用Windows） | Git資材のフォルダ | `2_Git資材の取得/outputs/<Folder>/` | 2の再取得、3のSQL適用、5のFILE・S3比較元として参照 |
| 生成物 | 2_Git資材の取得<br>（比較用Windows） | Git取得記録（git-sync.json） | `2_Git資材の取得/outputs/git-sync.json` | 5が取得日時・ブランチ・コミット等をレポートに記録 |
| 生成物 | 3_ローカルDB最新化<br>（比較用Windows） | 比較専用DB | LOCALの `Common_Server` で指定したSQL Server内の、`Common_Database` で指定したDB | 5が比較元のDDL・登録済みデータを取得 |
| 生成物 | 3_ローカルDB最新化<br>（比較用Windows） | DB最新化記録（db-update.json） | `3_ローカルDB最新化/outputs/db-update.json` | 5がローカルDBの最新化状態・適用コミット・設定を確認 |
| 生成物 | 4_環境情報の収集<br>（踏み台Windowsから起動） | 環境の収集アーカイブ（ZIP／tar.gz） | `4_環境情報の収集/outputs/<環境ID>/<環境ID>-yyyyMMdd-HHmmss-fff.zip`（Windows）<br>`4_環境情報の収集/outputs/<環境ID>/<環境ID>-yyyyMMdd-HHmmss-fff.tar.gz`（Linux） | 今回使用する1つを比較用Windowsの同じ相対パスへコピーし、5が読み取る |
| 一時資材 | 4のLinuxBridge.ps1<br>（踏み台Windows） | 転送用一時フォルダ（Windows） | `4_環境情報の収集/outputs/<環境ID>/runtime-<GUID>/` | SQL・SH・環境設定・ログイン情報を含む生成マクロ、二段階SSH用のpayload.b64等を使用。LinuxBridge.ps1の終了処理で削除 |
| 一時資材 | 4のlinux-session.sh<br>（Linux。マクロからメモリ上で起動） | Linux収集の一時フォルダ | `/tmp/asset-integrity-check/`（実行識別用の `.session` を含む） | 転送・展開・収集作業を集約。正常・異常終了時にフォルダごと削除し、削除確認後に収集完了を通知 |
| 一時資材 | 4のcollect-linux.ttl<br>（踏み台WindowsからLinuxへ転送） | 転送アーカイブ（Linux） | `/tmp/asset-integrity-check/payload.tar.gz` | Linuxへの転送・展開に使用。linux-session.shが一時フォルダごと削除 |
| 一時資材 | 4のlinux-session.sh<br>（最終接続先Linux） | 端末転送用Base64ファイル（Linux） | `/tmp/asset-integrity-check/payload.b64`（二段階SSHの場合） | 二段階SSHの端末経由で受信した資材をアーカイブへ復元。終了時に一時フォルダごと削除 |
| 一時資材 | 4のlinux-session.sh<br>（Linux） | 展開用一時フォルダ（Linux） | `/tmp/asset-integrity-check/payload/` | 転送したSQL・SH・環境設定の展開・実行に使用。終了時に一時フォルダごと削除 |
| 一時資材 | 4のcollect-linux.sh<br>（Linux） | 収集作業用一時フォルダ（Linux） | `/tmp/asset-integrity-check/work/`（外部コマンドの `TMPDIR` はその配下の `tmp/`） | SQL結果・取得ファイル・生成アーカイブを一時保存。linux-session.shが収集プロセスの停止後に一時フォルダごと削除 |
| 生成物 | 5_比較レポート作成<br>（比較用Windows） | 比較レポート（comparison.xlsx） | `5_比較レポート作成/outputs/comparison.xlsx` | 比較結果・差分詳細・日時・入力情報をExcelで確認 |
| 生成物 | 5_比較レポート作成<br>（比較用Windows。ローカル資材を収集する場合） | ローカル資材の収集結果（baseline一式・sources.json） | `5_比較レポート作成/outputs/1_ローカル資材の収集結果/` 内の `baseline.txt`・`baseline.sha256`・`baseline.json`・`sources.json` | 5が同じ実行内で比較・入力情報の記録に使用 |
| 生成物 | 5_比較レポート作成<br>（比較用Windows） | 差分詳細の参照ファイル（2_差分詳細） | `5_比較レポート作成/outputs/2_差分詳細/<実行ID>/index.csv`<br>`5_比較レポート作成/outputs/2_差分詳細/<実行ID>/<環境ID>/` 内の定義・データ・テキスト本文・参照案内 | 差分詳細シートのリンクから確認。5が次回成功時に前回分を削除 |
| 一時資材 | 5のCompare-Results.ps1<br>（比較用Windows） | 比較処理のロックファイル | `5_比較レポート作成/outputs/.comparison.lock` | 同じ出力先での二重実行を防止。比較処理終了時に自動削除 |
| 生成物 | 7_開発・検証<br>（開発用Windows） | 開発・検証結果（テストデータ・レポート・ログ） | `7_開発・検証/outputs/` 配下の検証用フォルダ | 7のテスト・Excel検証処理で使用 |
| 生成物 | 2・3、およびローカル資材を収集する5<br>（比較用Windows） | DDL比較対象テーブル一覧（ddl-targets.json） | `1_設定/outputs/ddl-targets.json` | `LocalDb_UpdateScripts.DDL` のSQLから生成。4・5がDDL対象を決定し、収集先へは `1_設定` と一緒にコピー |
| 一時資材 | 3・4・5のSQL実行処理<br>（Windows） | SQL実行用一時ファイル（Windows） | Windowsの一時フォルダ（`[IO.Path]::GetTempPath()`）内に `GetTempFileName()` で作成するファイル | sqlcmdの入力SQL・収集結果に使用。各SQL実行処理の終了時に削除 |
| 一時資材 | 2・3・4・5の各出力処理 | 確定前の出力ファイル（*.partial） | `2_Git資材の取得/outputs/git-sync.json.partial`<br>`3_ローカルDB最新化/outputs/db-update.json.partial`<br>`4_環境情報の収集/outputs/<環境ID>/` 内の `*.zip.partial`・`*.tar.gz.partial`・`*.tar.gz.b64.partial`<br>`5_比較レポート作成/outputs/comparison.xlsx.partial`<br>`5_比較レポート作成/outputs/1_ローカル資材の収集結果/` 内の `baseline.txt.partial`・`baseline.json.partial` | 完了後に正式名へ切り替えるか削除。比較には使用しない |

`4_環境情報の収集/outputs/<環境ID>/` は、踏み台Windowsでは収集結果の出力先、比較用Windowsでは5の入力置き場です。

3のSQL参照元は `LocalDb_GitRoot`、5のFILE・S3比較元は `Compare_FileSets`・`Compare_S3Sets` の比較IDごとのパスで指定します。2の出力場所以外にある既存リポジトリ・フォルダも指定できます。

### 再実行・削除時の扱い

| 出力物 | 再実行時の動作 | 削除した場合の影響 |
|---|---|---|
| Git資材のフォルダ | 取得済みなら同期し、ローカル変更・未追跡・Git無視ファイルを破棄 | 3・5で参照する場合は再取得が必要。以前の内容が必要ならコミットを指定して取得 |
| Git取得記録（git-sync.json） | Git取得成功時に上書き。失敗時は前回の記録が残る場合がある | 取得記録・取得日時をレポートへ載せられなくなる。2の再実行で新しい記録を作成 |
| DDL比較対象テーブル一覧（ddl-targets.json） | `LocalDb_UpdateScripts.DDL` の確定コミットから再抽出し、上書き。指定変更後の古い一覧は使用できない | DDLのSQLを指定している収集・比較には再生成が必要。対象環境にも更新した一覧をコピー |
| 比較専用DB | 既存DBを削除・再作成し、DDL→DMLの順で適用 | ローカルDBの比較には3で再作成が必要 |
| DB最新化記録（db-update.json） | DB再作成前に処理中を記録し、成功時に成功記録へ更新。処理中に失敗した場合は成功記録にならない | DB本体が残っていても、5ではローカルDBを未収集として扱う。ローカルDBも比較する場合は3の再実行が必要 |
| 環境の収集アーカイブ（ZIP／tar.gz） | 日時付きの別ファイルを追加 | その時点の収集結果を使用できなくなる。比較用Windowsには今回使用するものを1環境につき1つだけ配置し、過去分は別の場所に保管 |
| 比較レポート（comparison.xlsx） | レポート生成完了時に上書き。途中で失敗すると以前のレポートが残る場合がある | 5で再作成できる。過去の結果を残す場合は再実行前に別の場所へ保存 |
| ローカル資材の収集結果（baseline一式・sources.json） | ローカル資材を収集したときに同名で更新。収集無効時は更新せず、残っている過去分も使用しない | 5でローカル資材を収集する際に再作成。過去時点の入力を残す場合はExcelと合わせて別の場所へ保存 |
| 差分詳細の参照ファイル（2_差分詳細） | 比較時に自動生成。Excel更新成功後に前回の生成分を削除し、生成途中の失敗時は前回分を保持 | 5で再作成。Excelのリンク先になるため、保管・移動時はExcelとこのフォルダを一緒に扱う |
| 開発・検証結果（テストデータ・レポート・ログ） | 検証用フォルダへ出力。ログ等の上書きは実行方法による | 必要な検証記録を保管して削除。通常の収集・比較には影響しない |
| 一時資材（出力一覧で区分が「一時資材」のもの） | 処理完了時に削除、または正式名に切り替え。異常終了等で残る場合がある | 実行中には削除しない。処理終了後に残存を確認して削除し、正式な出力がなければ再実行 |

### 用語

| 用語 | このREADMEでの意味 |
|---|---|
| 比較用Windows（ローカルPC） | Git取得・ローカルDB最新化・比較レポート作成を実行するWindows |
| 踏み台Windows | 各環境へRDPで接続し、収集を起動するWindows。Linuxの収集はここからTera TermでSSH接続して実行 |
| LOCAL・Reference | LOCALは比較元専用の環境ID。役割はLOCALをReference、それ以外をTargetとして自動設定 |
| 環境ID・環境名 | configのファイル名と一致する `Common_Name`。Excelの対象環境名にも同じ値を使用 |
| 比較ID（Id） | FILE・S3の比較元と配置先を対応付ける設定値。同じ比較IDと、起点からの相対パスで同一資材を識別 |
| Git正本・比較基準 | Git正本はGit資材を元にする比較元。Excelの比較基準は、その区分でLOCALを比較できればLOCAL、なければ列順で最初の収集済み環境 |
| 共通収集範囲（共通計画） | LOCALで指定したDDLのスキーマ、DMLのテーブル・除外列、FILE・S3の比較ID。収集・比較の条件が一致しているかを識別ハッシュで確認 |
| 起点 | FILEのフォルダ、S3のバケット・プレフィックス、ローカルの比較元フォルダ。資材名はこの起点からの相対パス |
| マーカー | S3に実在する、サイズが0byteでキー末尾が `/` のオブジェクト。通常のディレクトリとは別に存在を比較 |
| 環境の収集アーカイブ・ローカル資材の収集結果 | 前者は4が出力するZIP／tar.gz。後者は5が比較時点で作成するbaseline一式で、環境のアーカイブとは別の出力物 |

### 参照先

[1_設定](#settings) ／ [2_Git資材の取得](#git) ／ [3_ローカルDB最新化](#localdb) ／ [4_環境情報の収集](#collect) ／ [5_比較レポート作成](#compare) ／ [6_共通処理](#common) ／ [7_開発・検証](#development) ／ [scriptsの依存関係](#dependencies) ／ [詳細な依存関係図](#dependency-diagrams)

<a id="settings"></a>

## 1_設定

省略可否は、その設定を使う機能・収集対象を実行する場合の条件です。「条件付き可」の条件は内容欄に記載しています。デフォルト値は省略時の値・動作で、「—」は既定値なしを表します。

<a id="config-common"></a>

### 共通設定（Common_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Common_Name` | 全環境 | 不可 | — | ファイル名と一致する環境ID。Excelの対象環境名にも使用。LOCALは比較元、それ以外は収集対象として自動判定。※1 | `'LOCAL'`、`'CICD'`、`'IT1'`、`'IT2'` |
| `Common_Platform` | 全環境 | 不可 | — | Windows収集かLinux収集かを指定。LOCALはWindows。 | CICD：`'Windows'`、IT1・IT2：`'Linux'` |
| `Common_Server` | 全環境 | 不可 | — | SQL Serverの接続先。LOCALは自PC、対象環境は収集実行先から接続できるサーバを指定。 | `'localhost'`、`'ci-sql'`、`'it1-sql'` |
| `Common_Database` | 全環境 | 不可 | — | 対象DB名。LOCALは最新化のたびに削除・再作成する比較専用DB。 | LOCAL：`'AppDb_Reference'`、対象環境：`'AppDb'` |
| `Common_User` | 全環境 | 不可 | — | SQL認証のユーザー名。統合認証では空文字を指定。※2 | `''`、`'app_user'` |
| `Common_Password` | 全環境 | 不可 | — | SQL認証のパスワード。統合認証では空文字を指定。※2 | `''`、`'REPLACE_WITH_DB_PASSWORD'` を実際の値へ変更 |

<a id="config-git"></a>

### Git資材の取得（Git_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Git_Sources` | LOCAL | 不可 | — | 取得するリポジトリの配列。1件以上指定。管理先のローカル変更・未追跡・Git無視ファイルは同期時に破棄。 | 下表の項目を持つ連想配列を `@(...)` に列挙 |

| Git_Sources内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Folder` | 不可 | — | `2_Git資材の取得/outputs/<Folder>` の取得先フォルダ名。英数字始まりの英数字・`.`・`_`・`-`による1階層の名前。同じ名前の重複と `git-sync.json` は不可。 | `'database'`、`'shell'`、`'python'` |
| `Url` | 不可 | — | GitリポジトリのURL。 | `'https://example.com/team/database.git'` |
| `Branch` | 不可 | — | 取得するブランチ名。 | `'main'`、`'release'` |
| `Commit` | 可 | `'HEAD'` | 指定ブランチの最新コミットを使用。空文字も最新として扱う。指定ブランチに含まれるコミットハッシュで固定することも可能。 | `''`、`'HEAD'`、7〜64桁の16進コミットハッシュ |

<a id="config-localdb"></a>

### ローカルDB最新化（LocalDb_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `LocalDb_GitRoot` | LOCAL | 不可 | — | DBに適用するSQL資材と、DDL比較対象の抽出元となるGitルート。※3 | `'../2_Git資材の取得/outputs/database'` |
| `LocalDb_DatabaseCollation` | LOCAL | 可 | `''`（自動） | DBの照合順序。空文字は既存DBの設定を維持し、初回はSQL Server既定値を使用。 | `''`、`'Japanese_CI_AS'` |
| `LocalDb_UpdateScripts` | LOCAL | 不可 | — | DB再作成後に適用するSQLファイルのパス・パターン。DDL→DMLの順に適用し、合計1件以上のSQLを指定。 | 下表の `DDL`・`DML` を持つ連想配列 |

| LocalDb_UpdateScripts内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `DDL` | 条件付き可 | `@()` | Gitルート起点の相対パス。ファイル名に `*`・`?` を指定可能。配列の定義順に展開し、1指定内ではファイル名の文字コード順に適用。このSQLの `CREATE TABLE` からDDL比較対象も抽出。DMLにSQLを指定する場合は省略可。 | `@('database/ddl/00_*.sql', 'database/ddl/10_*.sql')` |
| `DML` | 条件付き可 | `@()` | 指定方法・適用順はDDLと同じ。DDLにSQLを指定する場合は省略可。DDL・DMLの両方が空の設定は不可。 | `@('database/dml/*.sql')`、`@()` |

<a id="config-collect"></a>

### 環境情報の収集（Collect_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Collect_Schemas` | LOCAL | 不可 | — | DDL収集対象のスキーマ名。1件以上指定。※4 | `@('dbo')` |
| `Collect_DmlTables` | LOCAL | 不可 | — | 登録済みデータを収集するテーブルの配列。1件以上指定。※4 | 下表の項目を持つ連想配列を `@(...)` に列挙 |
| `Collect_FileRoots` | 対象環境 | 可 | `@{}`（対象外） | 比較IDをキーにしたFILEの起点フォルダ。Linuxの絶対パスで指定。※5・※6 | `@{ app=@{ Path='/opt/app'; Recursive=$false } }` |
| `Collect_S3Roots` | 対象環境 | 可 | `@{}`（対象外） | 比較IDをキーにしたS3起点。URI末尾に `/` を付ける。※5・※6 | `@{ assets=@{ Path='s3://example-it1/assets/'; Recursive=$false } }` |
| `Collect_TeraTermPath` | Linux環境 | 可 | 標準インストール先の自動検索 | 踏み台Windows上の `ttermpro.exe` のパス。 | `''`、`'C:/Program Files/teraterm5/ttermpro.exe'` |
| `Collect_SshHost` | Linux環境 | 不可 | — | 1段目SSH接続先。二段階SSHでは中継Linuxを指定。ホスト名またはIPアドレスで記載。 | `'it1.example.internal'`、`'gateway.example.internal'` |
| `Collect_SshPort` | Linux環境 | 可 | `22` | 1段目のSSHポート。1～65535。 | `22` |
| `Collect_SshUser` | Linux環境 | 条件付き可 | `''` | 1段目のSSHユーザー名。パスワードを設定する場合は必須。空文字はTera Termの認証画面で指定。 | `'app_user'`、`''` |
| `Collect_SshPassword` | Linux環境 | 可 | `''` | 1段目のSSHパスワード。ユーザー名と両方設定すれば自動入力。空文字はTera Termの認証画面で入力・公開鍵等を選択。 | `'REPLACE_WITH_SSH_PASSWORD'`、`''` |
| `Collect_SshPrompt` | Linux環境 | 可 | `'[#$>] ?$'` | 1段目のログイン後に待つシェルプロンプトの正規表現。 | `'[#$>] ?$'` |
| `Collect_SecondSshHost` | 二段階SSHのLinux環境 | 条件付き可 | `''`（追加接続なし） | 1段目Linuxから追加でSSHする収集先。二段階SSHを行う場合は必須。ユーザー名・パスワードを設定する場合も接続先を指定。 | `''`、`'it1.example.internal'` |
| `Collect_SecondSshPort` | 二段階SSHのLinux環境 | 可 | `22` | 2段目のSSHポート。1～65535。 | `22` |
| `Collect_SecondSshUser` | 二段階SSHのLinux環境 | 条件付き可 | `''` | 2段目のSSHユーザー名。パスワードを設定する場合は必須。空文字はLinuxのSSHの標準動作を使用。 | `''`、`'app_user'` |
| `Collect_SecondSshPassword` | 二段階SSHのLinux環境 | 可 | `''` | 2段目のSSHパスワード。設定すればパスワード要求時に自動入力。空文字はLinuxのSSH設定や手入力で認証。 | `''`、`'REPLACE_WITH_SSH_PASSWORD'` |
| `Collect_SecondSshPrompt` | 二段階SSHのLinux環境 | 可 | `'[#$>] ?$'` | 2段目のログイン後に待つシェルプロンプトの正規表現。 | `'[#$>] ?$'` |

| Collect_FileRoots・Collect_S3Rootsの各IDの値 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Path` | 条件付き可 | — | この環境・比較IDの起点。FILEはLinuxの絶対パス、S3はバケット・プレフィックスのURI。値を連想配列で指定する場合は必須。パスだけなら文字列形式を使用可。 | `'/opt/app'`、`'s3://example-it1/assets/'` |
| `Recursive` | 可 | `$true` | この環境・比較IDで再帰検索するか。falseは直下のみ。ほかの環境・IDへは適用しない。 | `$true`、`$false` |

| Collect_DmlTables内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Schema` | 条件付き可 | `Collect_Schemas` の唯一の値 | テーブルのスキーマ名。`Collect_Schemas` が複数の場合は各テーブルに明示。 | `'dbo'` |
| `Table` | 不可 | — | テーブル名。 | `'CodeMaster'` |
| `ExcludeColumns` | 可 | `@()`（全列比較） | 比較から除外する列名。列名は大文字小文字まで一致させる。 | `@('UpdatedAt', 'UpdatedBy')`、`@()` |

<a id="config-compare"></a>

### 比較レポート作成（Compare_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Compare_CollectLocal` | LOCAL | 可 | `$true` | 比較時にローカルDB・比較元フォルダも収集するかを指定。`$false` は収集済みの対象環境間で比較。 | `$true`、`$false` |
| `Compare_DiffMaxLines` | LOCAL | 可 | `200` | 差分詳細シートの表示上限。1資材・比較先あたりの削除行＋追加行で数え、超過時は参照ファイルを案内。1～2000。 | `200` |
| `Compare_FileSets` | LOCAL | 可 | 空（比較IDなし） | 比較IDをキーにしたFILEの比較元フォルダ。値はパス文字列、または下表の `Path`・追加項目を持つ連想配列。※6 | `@{ app='C:/source/shell/scripts' }` |
| `Compare_S3Sets` | LOCAL | 可 | 空（比較IDなし） | 比較IDをキーにしたS3の比較元ローカルフォルダ。追加指定がある場合は下表の形式を使用。※6 | `@{ assets=@{ Path='C:/source/static'; Markers=@('logs/') } }` |
| `Compare_ArchiveFiles` | LOCAL | 可 | `@()` | 内部も比較するJAR・ZIPの配列。収集時にも参照。空配列はアーカイブ全体のハッシュのみ比較。 | 下表の `Type`・`Id`・`Path`・`UseReference` を持つ連想配列を `@(...)` に列挙 |
| `Compare_ReportOrder` | 対象環境 | 可 | `0` | Excelの環境列の順序。整数で指定し、小さい順。同値なら環境ID順。 | `10`、`20`、`30` |

| Compare_FileSets・Compare_S3Setsの指定方法 | 対象 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| 比較ID（連想配列のキー） | FILE・S3 | 不可 | — | 環境側の起点と対応付ける比較ID。値の中にIdを重複記載する必要はない。※6 | `'app'`、`'assets'` |
| `Path` | FILE・S3 | 条件付き可 | — | ローカルの比較元フォルダ。Git管理・コミット済みかに関係なく実ファイルを比較。値を連想配列で指定する場合は必須。パスだけなら文字列形式を使用可。※3 | `'../2_Git資材の取得/outputs/shell/scripts'`、`'C:/source/static'` |
| `Recursive` | FILE・S3 | 可 | `$true` | LOCALの比較元フォルダで再帰検索するか。このIDにだけ適用。対象環境は各 `Collect_FileRoots / Collect_S3Roots` で独立して指定。 | `$true`、`$false` |
| `Markers` | S3 | 可 | `@()`（マーカーなし） | 期待する0byte・末尾 `/` オブジェクトをS3起点からの相対パスで指定。空文字は起点自体。 | `@()`、`@('', 'logs/')` |

| Compare_ArchiveFiles内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Type` | 不可 | — | 配置場所の種別。FILE・S3のいずれか。 | `'FILE'`、`'S3'` |
| `Id` | 不可 | — | `Compare_FileSets / Compare_S3Sets` の比較ID。対象区分に存在するIDを指定。 | `'app'`、`'assets'` |
| `Path` | 不可 | — | 各起点からアーカイブ本体までの相対パス。`/` 区切りで `.jar`・`.zip` を指定。ワイルドカードは使用しない。 | `'lib/app.jar'`、`'release.zip'` |
| `UseReference` | 可 | `$true` | Git正本と比較するか。Gitに比較元がないJAR等はfalseにして環境間で比較。アーカイブ本体と内部ファイルの両方に適用。 | `$true`、`$false` |

### 共通の記述ルール

FILE・S3は、LOCALと対象環境で比較IDをキーにした同じ書式を使います。パスだけなら文字列、再帰設定やマーカーを追加する場合は連想配列で指定します。

```powershell
# LOCAL：比較元。文字列の指定は再帰検索します。
Compare_FileSets = @{ app='C:/source/shell/scripts' }
Compare_S3Sets = @{ assets=@{ Path='C:/source/static'; Markers=@('logs/') } }

# IT1：同じ比較IDで配置先を指定。FILEは直下のみ、S3は再帰検索。
Collect_FileRoots = @{ app=@{ Path='/opt/app'; Recursive=$false } }
Collect_S3Roots = @{ assets='s3://example-it1/assets/' }

# CICD：起点が空なのでFILE・S3は点検対象外。
Collect_FileRoots = @{}
Collect_S3Roots = @{}
```

`Collect_Schemas=@('dbo')` のようにスキーマが1件なら、DMLは `@{ Table='CodeMaster' }` だけで全列を比較できます。除外列があるテーブルには `ExcludeColumns` を追加し、複数スキーマの場合は `Schema` も指定します。

設定例では既定値を省略し、二段階SSH等の追加設定をコメント例にまとめています。省略時の値は各設定表に記載しています。既存の `Id`・`SourcePath` を使った配列形式も読み込み可能です。既存configの `Collect_FileEnabled`・`Collect_S3Enabled` を併記した場合は、そのフラグを起点の有無より優先します。既存の `Common_Role` は、Common_Nameから決まる役割と一致する場合に読み込めます。

※1 **設定ファイル・環境ID**：`1_設定` の `.example.psd1` を同じ場所へ `LOCAL.psd1`・`CICD.psd1`・`IT1.psd1`・`IT2.psd1` としてコピーし、環境ごとに1ファイルを編集します。表の「対象環境」はCICD・IT1・IT2等の収集先です。環境IDはファイル名と一致させ、半角英字始まりの英数字・`_`・`-`を使用します。LOCALは比較元専用です。環境追加は同じ方式のconfigをコピーし、ファイル名・環境ID・接続先等を変更するとExcelにも環境列を追加します。対象環境は最大60環境です。

※2 **DB認証**：SQL認証は `Common_User`・`Common_Password` を両方指定し、統合認証は両方空文字にします。Linuxでの統合認証にはKerberos設定が必要です。DB認証情報は各環境のCommon_に一度だけ記載します。SSH認証はCollect_のSSH設定を使用します。実configはGit管理対象外で、Excelには認証情報を載せません。対象環境のconfigとLOCALのconfigを踏み台Windowsにコピーするため、LOCALに記載したDB接続先・認証情報・Git URLも配置されます。環境収集ではLOCALのDB・Gitには接続しません。

※3 **ローカルパスの起点**：`LocalDb_GitRoot` と `Compare_FileSets / Compare_S3Sets` のパスはconfigのあるフォルダを起点とする相対パス、または絶対パスで指定します。SQLファイルのパスは `LocalDb_GitRoot` 起点です。比較元はリポジトリごとに別のフォルダを指定できます。

※4 **共通収集範囲**：各環境の収集では、同じ `1_設定` 配下にある `LOCAL.psd1` の `Collect_Schemas`・`LocalDb_UpdateScripts.DDL` から生成したテーブル一覧・`Collect_DmlTables`・比較ID・`Compare_ArchiveFiles` を参照します。収集用の3フォルダには、LOCALと対象環境のconfigの両方を含めてください。DDLのSQLを指定している場合は `1_設定/outputs/ddl-targets.json` も含めます。

※5 **収集範囲**：DDL・DMLは常に収集します。FILE・S3は各起点が設定されていれば収集し、空の `@{}` または省略した区分はExcelで点検対象外（グレー）にします。Windows収集はDBのみのため、両方空にします。空でない起点に誤ったパスを指定した場合は収集エラーにします。

※6 **比較IDの対応付け**：FILEは `Compare_FileSets` と `Collect_FileRoots` のキー、S3は `Compare_S3Sets` と `Collect_S3Roots` のキーを一致させます。比較IDは英小文字始まりの英小文字・数字・`_`で、同一区分内の重複は不可です。比較名は「Id＋指定起点からの相対パス」です。 環境間だけで比較する場合も、LOCALに比較IDを定義してください。比較元フォルダの存在確認は、ローカル収集が有効な場合だけ行います。

<a id="git"></a>

## 2_Git資材の取得（機能ID：Git）

### 機能説明

`Git_Sources` に指定したリポジトリを `2_Git資材の取得/outputs/<Folder>` に取得します。未取得ならcloneし、取得済みならfetch・ブランチ切り替え・pullを実行します。Commitが未指定・空・HEADならブランチ最新、ハッシュ指定ならそのブランチ内の指定コミットへ切り替えます。Git認証は既存のGit認証設定を使います。

同期時は、検証済み管理先のローカル変更・未追跡・Git無視ファイルを破棄します。異なるorigin・非Gitフォルダ・リンク・外部worktree・範囲外パスは拒否します。Folderは英数字始まりの英数字・`.`・`_`・`-`による一階層の名前です。取得記録名 `git-sync.json` は使用できません。

取得記録は `2_Git資材の取得/outputs/git-sync.json` に保存します。DB最新化・収集・比較はそれぞれの機能で実行します。既存フォルダを直接比較元に指定する場合、Git取得は省略できます。シェル・Python・SQLでリポジトリが別でも指定できます。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` を作成・編集し、次の項目を設定します。

   | 「1_設定」の参照先 | 設定する項目 |
   |---|---|
   | [共通設定（Common_）](#config-common) | `Common_Name='LOCAL'`、`Common_Platform='Windows'` |
   | [Git資材の取得（Git_）](#config-git) | `Git_Sources` 内の `Folder`・`Url`・`Branch`・`Commit` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_GitRoot`、`LocalDb_UpdateScripts.DDL`（取得後にDDL比較対象一覧を生成するSQL） |

2. `2_Git資材の取得/実行.cmd` をダブルクリックします。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `2_Git資材の取得/実行.cmd` → `2_Git資材の取得/scripts/Sync-GitSources.ps1` | LOCALのconfigを読み込み、Git同期処理を起動して取得記録を保存 |
| `2_Git資材の取得/scripts/GitSync.ps1` | 取得先を検証し、clone・fetch・pull・指定コミットへの切り替えを実行 |
| `6_共通処理/scripts/Common.ps1` | configの読み込みと共通入出力 |
| `6_共通処理/scripts/Paths.ps1` | 出力先の解決とGit取得記録の保存 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | 取得後に `LocalDb_UpdateScripts.DDL` のSQLからDDL比較対象の一覧を生成。DB接続は行わない |

<a id="localdb"></a>

## 3_ローカルDB最新化（機能ID：LocalDb）

### 機能説明

取得済みのGitリポジトリにあるDDL・DMLを、ローカルの比較専用DBへ適用します。実行のたびに既存DBを削除・再作成し、DDL→DMLの順に、それぞれ設定したSQLファイルの順番で適用します。既存テーブル・データはすべて削除されます。DBを再作成するため、CREATE・INSERTを含むSQLを繰り返し実行できます。

`LocalDb_UpdateScripts.DDL`・`DML` は、ファイル名のワイルドカードに対応します。配列に記載した順で展開し、1つの指定に複数ファイルが一致した場合はファイル名の文字コード順（Ordinal）で適用します。たとえば `@('database/ddl/00_*.sql', 'database/ddl/10_*.sql')` なら、`00_*.sql` に一致する全ファイルを名前順に適用した後、`10_*.sql` を同様に適用します。連番は `01`・`02` のように桁をそろえてください。

使用できるワイルドカードは `*`（0文字以上）・`?`（1文字）で、`[]` は通常の文字として扱います。大文字小文字を区別し、指定フォルダ直下のファイル名だけを照合します。フォルダ名にはワイルドカードを使えず、指定は `.sql` で終わる必要があります。ファイル名をそのまま指定することもできます。一致0件や、複数の指定で同じSQLが重複した場合は、DBを再作成する前にエラーにします。

SQLはGitの確定コミットから読み、全SQLが読めることを確認してからDBを再作成します。接続先はローカルに限定し、システムDBは対象外です。適用するSQLには、空DBから構築できる一式を使用します。GOによるバッチ区切りに対応します。USE・SQLCMD指令・SQLCMD変数には対応しません。

成功時の最新化記録の `DbUpdate.AppliedScripts` には、ワイルドカードを展開して実際に適用したSQLのパスを適用順に保存します。

主な出力はSQL Server内の比較専用DBで、最新化記録は `3_ローカルDB最新化/outputs/db-update.json` に保存します。処理途中で失敗した場合、旧DBは自動復元されません。原因を修正して再実行すると、DB再作成からやり直します。ローカル収集が有効で、最新化記録が処理中、またはGitコミット・DB最新化の設定が成功記録と一致しない場合は、5の比較をエラーで停止します。最新化記録がない場合はローカルDBを未収集とし、収集済み環境同士の比較では3の実行は不要です。詳しい条件は[5の機能説明](#compare)に記載しています。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` を作成・編集し、次の項目を設定します。

   | 「1_設定」の参照先 | 設定する項目 |
   |---|---|
   | [共通設定（Common_）](#config-common) | `Common_Server`、`Common_Database`、`Common_User`、`Common_Password` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_GitRoot`、`LocalDb_UpdateScripts` 内の `DDL`・`DML` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_DatabaseCollation`（照合順序を指定する場合） |

2. `3_ローカルDB最新化/実行.cmd` をダブルクリックします。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `3_ローカルDB最新化/実行.cmd` → `3_ローカルDB最新化/scripts/Update-LocalDb.ps1` | ローカル接続先を検証し、比較専用DBの再作成・DDL/DML適用・最新化記録の保存を実行 |
| `3_ローカルDB最新化/scripts/New-RebuildSql.ps1` | DB名・照合順序を検証し、DB再作成用SQLを生成 |
| `6_共通処理/scripts/SqlFiles.ps1` | Gitの確定コミットのファイル一覧からワイルドカードを展開し、SQLの適用順を確定 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | DB再作成前に、適用対象のDDLから比較対象テーブルの一覧を生成 |
| `6_共通処理/scripts/Common.ps1` | configの読み込み、DB認証、sqlcmd実行 |
| `6_共通処理/scripts/Paths.ps1` | DB最新化記録の保存先の解決と記録の保存 |
| `6_共通処理/scripts/Git.ps1` | Gitの確定コミットから適用対象のSQLを読み込み |

<a id="collect"></a>

## 4_環境情報の収集（機能ID：Collect）

### 機能説明

対象環境のDDL・DMLと、設定で対象にしたFILE・S3を収集します。DDL・DMLは常に収集し、FILEは `Collect_FileRoots`、S3は `Collect_S3Roots` に起点がある場合だけ収集します。両方空ならDBのみです。収集結果は `4_環境情報の収集/outputs/<環境ID>/` に、WindowsではZIP、Linuxではtar.gz形式で、それぞれ1ファイルにまとめて出力します。

| 区分 | 対象 | 収集内容 |
|---|---|---|
| DB(DDL) | 指定スキーマ | スキーマ名 |
| DB(DDL) | テーブル | 列・型・NULL可否・既定値・計算列、主キー・一意制約・CHECK制約・外部キー制約、インデックス等の構造化定義。外部キーは参照先スキーマ・テーブル、列の対応と順序、更新・削除時の動作、有効・信頼状態も含む |
| DB(DDL) | シーケンス | 型・開始値・増分・最小値・最大値・循環・キャッシュ設定。シーケンスごとに独立した資材として収集 |
| DB(DML) | 指定テーブル | `Collect_DmlTables.ExcludeColumns` で除外した列を除く全登録行。行順に依存せず、重複行の件数も比較 |
| FILE・S3 | 指定起点配下のファイル・オブジェクト | 相対パス・内容のSHA-256。拡張子が `sh,json,py,txt,conf,env` のものは本文も保持。指定アーカイブ以外のバイナリはハッシュのみ |
| FILE・S3 | `Compare_ArchiveFiles` で指定したJAR・ZIP | 内部比較用にアーカイブ本体のバイト列も保持。Linuxでは展開せず、比較用Windowsで内部を読み取る |
| S3 | 0byte・末尾 `/` オブジェクト | 実在するオブジェクトの相対パス・ハッシュ。通常ファイルとは別に存在を比較 |

テーブル作成・定義変更日時は参考情報として記録し、定義ハッシュには含めません。シーケンス現在値等の実行状態も定義比較から除きます。FILE・S3の拡張子は大文字小文字を区別せず、改行コード・BOM・空白も内容として扱います。

DDLのテーブル比較対象は、`LocalDb_UpdateScripts.DDL` に指定したSQLの `CREATE TABLE` から自動抽出します。DB最新化と同じ指定を使うため、比較対象のSQLを別途指定する必要はありません。選んだテーブルのインデックス・外部キー制約も含みます。スキーマ名とシーケンスは引き続き `Collect_Schemas` の範囲を収集し、DMLは `Collect_DmlTables` の指定を使用します。DDLのSQLを省略・空配列にした設定では、従来どおり指定スキーマの全テーブルを収集します。

対象一覧は、2のGit取得・3のDB最新化・5でローカル資材を収集する処理で、Gitの確定コミットから抽出して `1_設定/outputs/ddl-targets.json` に保存します。JSONにはテーブルのスキーマ名・名前、抽出元SQLファイルとコミット、設定・内容の整合性確認用ハッシュを記録します。各環境ではこの一覧だけを読み、GitやSQL原本へは接続・アクセスしません。設定または対象テーブルの一覧を変更したら、更新した `1_設定` をコピーして再収集します。収集結果の対象一覧が比較時と異なる場合はエラーにします。ローカル収集を無効にした環境間比較では生成済み一覧を使用し、Git・ローカルDBには接続しません。

抽出は直接記載した `CREATE TABLE` に対応し、コメント・文字列中の記述と一時テーブルを除外します。スキーマ省略時は `dbo` とし、`Collect_Schemas` にないスキーマはエラーにします。角括弧・二重引用符付きの名前も扱います。動的SQLやストアドプロシージャ内のテーブル作成には対応しません。ファイル一致0件、重複指定、抽出テーブル0件はエラーにします。

収集結果のアーカイブ内は `snapshot.txt` 1つです。環境・範囲・時刻・共通収集範囲の識別ハッシュ、資材名・ハッシュ、本文チャンク、入力情報を記録します。SQL本文・名前はUTF-16LE、ファイル本文は元バイト列です。比較時に本文・チャンク番号・DML件数も検査します。

指定したJAR・ZIPは本体を収集結果に含めるため、収集結果の容量と転送時間が増えます。Linuxにjar・unzipコマンドを追加する必要はありません。

収集範囲はLOCALの `Collect_`・比較ID・`Compare_ArchiveFiles` の定義から読み取るため、`1_設定` にはLOCALと対象環境のconfigが必要です。LOCALのGitフォルダ・DBへ接続する処理は実行しません。対象環境のconfigが1つなら環境IDは自動選択し、複数ある場合だけ起動時に環境IDを入力します。

SSH接続・ログインはツール付属のTTLで行います。1段目は `Collect_SshHost`、2段目は `Collect_SecondSshHost` で指定し、2段目が省略・空文字なら1段目で収集します。設定したSSH接続先へのログイン後に収集を開始します。S3の認証・プロファイルは、収集先LinuxのAWS CLI標準設定（環境変数・設定ファイル・IAMロール等）を使用します。

SSHのユーザー名・パスワードは `Collect_SshUser / Collect_SshPassword` と `Collect_SecondSshUser / Collect_SecondSshPassword` を使用します。パスワード未設定時はTera TermやLinuxのSSHで認証します。公開鍵・ワンタイムパスワード等を使う場合もパスワード欄を空にし、必要な認証操作を行ってください。DB認証は `Common_User / Common_Password`、AWS認証は最終接続先Linuxに設定済みのものを使用します。

二段階SSHでは、1段目LinuxにOpenSSHクライアントが必要です。2段目のホスト鍵は1段目Linuxのknown_hostsへ登録済みであることが必要です。SSH認証情報はWindowsの生成マクロで使用し、Linuxへの収集用アーカイブやExcelには含めません。

#### Linuxへの転送と後片付け

踏み台Windowsで次のファイルを `payload.tar.gz` にまとめ、Tera Termマクロが収集先Linuxの `/tmp/asset-integrity-check/` へ転送します。1段のSSHではSCP、二段階SSHでは最終接続先までつながった端末経由でBase64データを送信し、SHA-256を検査して復元します。1段目の中継Linuxにツールの資材を配置しません。収集先では同フォルダの `payload/` に展開して実行し、SQL結果・取得ファイル・生成アーカイブは `work/` に置きます。ツールが作成する一時資材はこのフォルダ配下に集約します。

| 転送する内容 | アーカイブ内のファイル |
|---|---|
| DB・FILE・S3の収集用SH | `scripts/linux/collect-linux.sh`・`collect-files.sh`・`collect-s3.sh` |
| 対象スキーマ・テーブル・除外列を反映したDDL・DML収集SQL | `scripts/common/ddl.sql`・`data.sql` |
| DB接続先・ユーザー名・パスワード、FILE/S3起点、AWSプロファイルなどの実行設定 | `config/<環境ID>.env` |
| レポートに記録する環境・DB・収集起点などの入力情報 | `scripts/common/input.records` |
| 転送ファイルと収集条件の整合性確認情報 | `checksums.txt`・`package.id`・`plan.id` |

マクロは転送前に `linux-session.sh` をメモリ上で起動し、終了処理と独立した監視プロセスを準備します。正常終了・収集エラー・中断時には収集プロセスを停止し、`/tmp/asset-integrity-check/` 自体を削除します。SSH切断や終了処理の強制停止時は監視プロセスが後片付けし、実行時間の上限は1時間です。Linuxの `/proc` と `nohup` を使用します。

Linux側の削除確認を受信するまで、Windows側では収集結果を確定せず、SUCCESSも表示しません。削除失敗・確認できない切断時はエラーにし、`/tmp/asset-integrity-check/` の残存確認を案内します。確認できない場合はLinuxへ再接続し、フォルダが残っていないことを確認してから作業を終えてください。既に同名のフォルダがある場合は、別の実行との競合や誤削除を防ぐため収集を開始しません。

サーバ停止や監視プロセスも含む強制終了では、後片付け処理が実行されないため自動削除を保証できません。この場合も残存確認・削除が必要です。Windowsに確定した収集結果のZIP／tar.gzは比較用に `outputs/<環境ID>/` へ保持します。Windows側の `.partial` は比較に使用しません。

#### 比較起点の対応付け

LOCALの `Compare_FileSets / Compare_S3Sets` のIdと、各環境の `Collect_FileRoots / Collect_S3Roots` のキーを合わせます。比較名は **Id＋指定起点からの相対パス** です。

| 種別・Id | ローカルの起点 | IT1の起点 | 同じ比較名になる例 |
|---|---|---|---|
| FILE、app | C:/source/shell/scripts | /opt/product/bin | app/start.sh |
| S3、assets | C:/source/static | s3://it1-bucket/release/static/ | assets/css/main.css |

S3の `release/static` がGitに存在する必要はありません。起点配下の階層が異なる場合だけ別のIdと起点を指定します。各階層を1つずつ設定する必要はありません。必須Idの不足は収集前にエラーにし、共通収集範囲にない余分なIdは収集しません。対象外にした区分の配置先は不要です。

S3の起点は末尾/を付けます。0byte・末尾/の実在オブジェクトも収集します。LOCALの `Compare_S3Sets.<比較ID>.Markers` で期待するマーカーをプレフィックス相対で指定します。`@()` はマーカーなし、`@('', 'logs/')` はプレフィックス自体とlogs/の存在を期待します。Git上の通常ディレクトリとは別扱いです。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` と `1_設定/<環境ID>.psd1` を作成・編集し、次の項目を設定します。

   | 設定ファイル | 「1_設定」の参照先 | 設定する項目 |
   |---|---|---|
   | `LOCAL.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_Schemas`、`Collect_DmlTables.Table`。`Schema`・`ExcludeColumns` は必要な場合だけ指定 |
   | `LOCAL.psd1` | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_GitRoot`、`LocalDb_UpdateScripts.DDL`（DDL対象テーブルの抽出元） |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_FileSets`、`Compare_S3Sets` のキー（収集対象区分の比較ID） |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ArchiveFiles`（内部も比較するJAR・ZIPのType・Id・Path。指定変更後は各環境で再収集） |
   | `<環境ID>.psd1` | [共通設定（Common_）](#config-common) | `Common_Name`、`Common_Platform`、DB接続先・認証の `Common_Server`・`Common_Database`・`Common_User`・`Common_Password` |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_FileRoots`、`Collect_S3Roots` の起点（対象外は `@{}`） |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SshHost`（Linuxでは必須）。`Collect_TeraTermPath` は標準以外の配置の場合だけ指定 |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SshUser`・`Collect_SshPassword`（SSH認証）。`Collect_SshPort`・`Collect_SshPrompt` は既定値を変える場合だけ指定 |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SecondSshHost`・`Collect_SecondSshUser`・`Collect_SecondSshPassword`（二段階SSHの場合）。ポート・プロンプトは既定値を変える場合だけ指定 |

2. 比較用Windowsで2のGit取得または3のDB最新化の `実行.cmd` を実行し、`LocalDb_UpdateScripts.DDL` から `1_設定/outputs/ddl-targets.json` を生成します。対象一覧の作成だけなら2を使用でき、DB最新化は不要です。

3. 対象環境の踏み台WindowsへRDPで入り、次の3フォルダを同じ親フォルダ配下にコピーします。Linux用も置き先は踏み台Windowsです。`1_設定` にはLOCALと対象環境のconfig、指定時は `outputs/ddl-targets.json` を含め、各 `scripts` 配下をすべてコピーします。LOCALに記載したDB接続先・認証情報・Git URLもそのまま配置されますが、環境収集でLOCALから参照するのはスキーマ・DDL/DML対象・比較IDで、LOCALのDB・Gitには接続しません。`4_環境情報の収集/outputs` にある過去の収集結果はコピー対象外です。

   ```text
   配置先の任意フォルダ/
   ├─ 1_設定/
   │  ├─ LOCAL.psd1
   │  ├─ <環境ID>.psd1
   │  └─ outputs/（DDLのSQL指定時）
   │     └─ ddl-targets.json
   ├─ 4_環境情報の収集/
   │  ├─ 実行.cmd
   │  └─ scripts/
   └─ 6_共通処理/
      └─ scripts/
   ```

4. `4_環境情報の収集/実行.cmd` をダブルクリックします。環境IDの入力を求められた場合は、対象configの `Common_Name` の値を入力します。Linuxの場合はTera Termが起動し、設定に従ってログインします。ホスト鍵の確認や未設定の認証情報の入力が求められた場合は、Tera Termで操作してください。接続後の資材転送・収集・結果ファイルの取得・Linux一時フォルダの削除は自動です。

5. SUCCESSが表示され、**踏み台Windows上**の `4_環境情報の収集/outputs/<環境ID>/` に今回の収集アーカイブ（ZIP／tar.gz）が出力されたことを確認します。再実行すると日時付きで別ファイルが増えます。`.partial` は未確定のファイルのため、比較に使用しません。

6. 今回使用するアーカイブ1つを、**比較用Windows上**の `4_環境情報の収集/outputs/<環境ID>/` へコピーします。比較側のこのフォルダには1環境につき1つだけ配置し、以前のアーカイブは必要に応じて別の場所へ保管します。複数あると5はエラーになります。配置後は[5_比較レポート作成](#compare)を実行します。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `4_環境情報の収集/実行.cmd` → `4_環境情報の収集/scripts/Collect.ps1` | DDL・DMLと、configで対象にしたFILE・S3を収集 |
| `6_共通処理/scripts/DB/DbSnapshot.ps1` | 共通のDDL・DML収集SQL生成。ddl.sql・New-DataSql.ps1・Emit-Snapshot.sqlを使用 |
| `4_環境情報の収集/scripts/3_FILE/collect-files.sh` | 配置先から相対パス・ハッシュ・指定テキストの本文を取得 |
| `4_環境情報の収集/scripts/4_S3/collect-s3.sh` | オブジェクトと0byte・末尾/マーカーを取得 |
| `4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1` | config選択、共通SQL生成の呼び出し、Windows実行、ZIP化 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | configと生成済みのDDL対象一覧を照合し、Gitへ接続せずに対象テーブルを決定 |
| `6_共通処理/scripts/Common.ps1` | configの読み込み、DB認証、sqlcmd実行、ハッシュ計算、ZIP出力 |
| `6_共通処理/scripts/Paths.ps1` | 出力先の解決と共通収集範囲の識別ハッシュ生成 |
| `4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1` | 収集用SH・SQL・環境設定をpayload.tar.gzにまとめ、Tera Termを起動。Windows側の転送用一時フォルダを削除 |
| `4_環境情報の収集/scripts/5_共通処理/SshLogin.ps1` | SSH設定を検査し、1段目・必要な場合だけ2段目のログイン処理を生成。ログイン後のシェル応答を確認 |
| `4_環境情報の収集/scripts/5_共通処理/collect-linux.ttl` | 生成したログイン処理、Linuxの監視・終了処理、SCPまたは端末経由の資材転送を実行。Linux側の削除確認後にWindowsの収集結果を確定 |
| `4_環境情報の収集/scripts/5_共通処理/linux-session.sh` | `/tmp/asset-integrity-check/` 内で転送待ち・展開・収集を管理。終了処理と独立した監視プロセスで収集プロセスを停止し、一時フォルダを削除 |
| `4_環境情報の収集/scripts/5_共通処理/collect-linux.sh` | Linuxで収集結果を作成し、踏み台Windowsへ送信。作業ファイルは管理された一時フォルダのwork配下に作成 |
| `4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1` | 受信データの復元・ハッシュ検査と結果ファイルの確定。正常終了時に受信用の一時ファイルを削除 |

<a id="compare"></a>

## 5_比較レポート作成（機能ID：Compare）

### 機能説明

ローカル資材と各環境の収集アーカイブを比較し、`5_比較レポート作成/outputs/comparison.xlsx` を出力します。

比較時点でLOCALの実ファイルと、最新化成功記録のある専用DBを収集します。Git管理・コミット済みかでファイルを除外しません。Git管理下ならブランチ・HEADを参考情報として記録します。DB最新化SQLは確定コミットを使用し、成功記録との整合性を確認します。

収集結果のZIP／tar.gzは、比較用Windows上の `4_環境情報の収集/outputs` から読みます。DB収集SQLの生成は6の共通処理を使用します。

ローカル収集を有効にした場合、FILE・S3の比較元は `Compare_FileSets / Compare_S3Sets` で指定したフォルダ の実ファイルです。`2_Git資材の取得/outputs` 配下を指定すれば、そのGit資材を読みます。DB比較元は3で最新化したローカルDBです。2の取得記録と3の最新化記録も読み、Excelへ反映します。これらは入力データの参照で、2・3の実行スクリプトは呼び出しません。

比較には全体で2つ以上の収集済みデータが必要です。ローカル資材を含めるかと、ローカルDBの最新化記録によって、5の動作が次のように変わります。ローカル収集が有効なら、比較実行のたびに今回の資材を収集します。

| 条件 | ローカルDB・比較の扱い | 実行前の確認 |
|---|---|---|
| `Compare_CollectLocal=$false` | ローカルを収集せず、IT1・IT2等の収集済み環境同士で比較。過去のbaselineは使用しない | 3の実行は不要。比較する環境のアーカイブを配置 |
| ローカル収集が有効で、DB最新化記録がない | ローカルDBは未収集。FILE・S3は設定に従って収集 | ローカルDBも比較する場合は3を実行 |
| ローカル収集が有効で、DB最新化の成功記録があり、コミット・設定が一致 | ローカルDBも収集して比較 | 3を実行した際のGitコミット・DB最新化の設定を維持 |
| ローカル収集が有効で、DB最新化記録が処理中、またはコミット・設定が不一致 | 比較をエラーで停止 | 原因を修正し、3を再実行 |

3の再実行が必要になる設定は、DB接続先・DB名・ユーザー名・照合順序・SQL資材のGitルート・適用SQL一覧など、DB最新化記録との整合性を確認する項目です。列順を変えるだけで3をやり直す必要はありません。

#### レポートの内容

| シート | 内容 |
|---|---|
| 比較結果 | FILE／S3／DB(DDL)／DB(DML)、資材名、Git正本、config順の環境ハッシュ。標準はCICD・IT1・IT2の6列 |
| タイムスタンプ | ローカル収集、Git取得、DB最新化、各環境収集、レポート生成の日時（JST） |
| インプット情報 | DB・配置先、Gitのブランチ・コミット、Git取得・DB最新化情報、テーブル日時、使用した収集ファイル、比較条件・対象・判定・差分表示上限 |
| 差分詳細 | 差分のある資材だけを、比較基準・比較先ごとに表示。変更行と、自動出力した参照ファイルへのリンク |

一致は緑、不一致は赤です。ローカルがその区分の比較対象ならローカル、なければ列順で最初の収集済み環境を基準にします。

- `（点検対象外）`：configで収集対象外にした区分。グレーで比較から除外します。
- `（点検対象外）`：`Recursive=false` の環境・IDで対象範囲より下位にある資材。その環境の列だけグレーで比較から除外します。
- `未収集`：結果ファイルがない環境・今回収集していないローカル区分。比較から除外します。
- `（比較元なし）`：アーカイブの `UseReference=false` を指定した行。Git正本を比較から外し、収集済み環境間で比較します。
- `（なし）`：区分は収集済みですが、その資材がありません。片方にだけあれば不一致です。
- その行の比較対象が1つだけならグレーです。一致とは判定しません。

ブランチやコミットが分からない対象環境の資材から、元のGit情報を推定しません。テーブル日時はSQL Serverローカル時刻として表示し、DML更新日時とは扱いません。ツールのDB接続パスワード等の認証情報はExcelに載せません。収集した資材の本文は差分詳細シートに表示します。

スキーマ・DML除外列・比較ID・内部比較するアーカイブの指定が異なる収集結果はエラーにします。これらを変更した場合は同じ設定で収集し直してください。`UseReference` だけの変更では再収集不要です。終了コードは0＝一致、1＝差分あり、2＝設定・収集・比較エラーです。

#### 環境・起点ごとの再帰検索

各環境configの `Collect_FileRoots / Collect_S3Roots` の値に `Path` と `Recursive` を指定します。同じIDでも、IT1はfalse・IT2はtrueのように別々に設定できます。省略時と、`app='/opt/app'` のような文字列形式は再帰検索します。LOCALの比較元は `Compare_FileSets / Compare_S3Sets` 内の `Recursive` で独立して指定します。

FILEのfalseは起点直下のファイルだけを対象にし、下位フォルダは走査しません。S3のfalseは `/` 区切りで直下を列挙し、起点自身と直下の末尾 `/` オブジェクトも確認します。下位フォルダ内のオブジェクトは取得しません。実在しない仮想フォルダを除くため、直下のプレフィックス自体をHeadObjectで確認し、権限エラー等は収集エラーにします。

収集時の再帰設定はインプット情報に記録します。対象環境の `Recursive` を変更した場合は、その環境だけ再収集してください。LOCALだけの変更は次回比較時のローカル収集に反映します。対象範囲外の行は欠落扱いにしません。直下に置いたJAR・ZIPの内部比較は、`Recursive` の値によって変わりません。

#### JAR・ZIPの内部比較

`LOCAL.psd1` の `Compare_ArchiveFiles` に指定したJAR・ZIPは、本体のハッシュに加えて内部ファイルごとのハッシュを比較します。資材名は `app/lib/app.jar!/conf/app.json` のように表示し、FILE・S3の区分と既存の環境列を使用します。内部ファイルの追加・削除も不一致です。`sh,json,py,txt,conf,env` の本文は差分詳細へ表示し、`.class` 等はハッシュのみを比較します。

Gitに比較元がないJARには `UseReference=$false`、GitのZIPを正本にする場合は `$true` を指定します。falseの行で比較できる環境が2つ未満の場合や、対象アーカイブが全収集元にない場合はグレーにし、インプット情報に比較不可を記録します。差分がなくても比較不可があれば終了コード2です。trueの場合、収集済みのGit側に資材がなく環境側にあれば `（なし）` として不一致にします。

アーカイブ本体のハッシュは圧縮情報・タイムスタンプ等でも変わります。本体の行が不一致で内部の各行が一致する場合は、内部ファイルの内容は同じです。空ディレクトリは内部比較から除外し、内部にさらにJAR・ZIPがある場合は、そのファイルのハッシュまでを比較します。再帰的な展開はしません。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` と比較する各環境の `1_設定/<環境ID>.psd1` を作成・編集し、次の項目を設定します。ローカルDBも比較する場合は、上の条件表に従って3の成功記録・コミット・設定を確認します。

   | 設定ファイル | 「1_設定」の参照先 | 設定する項目 |
   |---|---|---|
   | `LOCAL.psd1` | [共通設定（Common_）](#config-common) | `Common_Name='LOCAL'`、`Common_Platform='Windows'` |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_FileSets`、`Compare_S3Sets` の比較ID・パス。必要な場合だけ `Compare_CollectLocal`・`Compare_DiffMaxLines` |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_FileSets`、`Compare_S3Sets` のパス・`Markers`（ローカルのFILE・S3資材も収集する場合） |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ArchiveFiles`（JAR・ZIPの内部も比較する場合。対象追加・パス変更後は各環境で再収集） |
   | `LOCAL.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_Schemas`、`Collect_DmlTables`（各環境の収集時と同じ内容） |
   | `LOCAL.psd1` | [共通設定（Common_）](#config-common) | `Common_Server`、`Common_Database`、`Common_User`、`Common_Password`（ローカルDBも比較する場合） |
   | `LOCAL.psd1` | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_GitRoot`、`LocalDb_UpdateScripts.DDL`（DDL比較対象の抽出元。各環境と同じ生成済み一覧を使用）、`LocalDb_UpdateScripts.DML`、`LocalDb_DatabaseCollation`（ローカルDBも比較する場合は、3章のDB最新化時の設定を維持） |
   | `<環境ID>.psd1` | [共通設定（Common_）](#config-common) | `Common_Name`、`Common_Platform`（収集時と同じ内容） |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_FileRoots`、`Collect_S3Roots` の起点（対象外は `@{}`）（収集時と同じ内容） |
   | `<環境ID>.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ReportOrder`（列順を指定する場合） |

2. 踏み台Windowsで作成した収集アーカイブのZIP／tar.gzを展開せず、比較用Windows上の `4_環境情報の収集/outputs/<環境ID>/` に配置します。各環境で今回使用する結果を1つだけ残し、過去分は別の場所に保管します。複数あるとエラーになり、最新の1つが自動選択されることはありません。未収集の環境は空で構いません。

3. `5_比較レポート作成/実行.cmd` をダブルクリックします。`MATCH`（一致）または `DIFFERENT`（差分あり）と今回のExcel出力先が表示されたことを確認し、`5_比較レポート作成/outputs/comparison.xlsx` を開きます。エラー終了時は以前のExcelが残る場合があるため、ファイルが存在することだけで今回の処理が完了したと判断しないでください。

### 差分詳細の確認

`5_比較レポート作成/実行.cmd` の実行で、差分詳細シートと参照用ファイルも自動作成します。追加のスクリプト実行は不要です。

差分詳細シートはハッシュ比較と同じ比較基準を使い、一致する資材・未収集・点検対象外を除外します。変更箇所をブロック単位に分け、基準側・比較先側をそれぞれ最大3行ずつ並べます。片側にしかない資材とS3マーカーの有無も表示します。

DDLは構造化定義を整形したJSON、DMLは列名を復元し登録行を文字列順に整列したJSONで比較します。DMLの重複行は保持します。表示する行番号は参照用ファイル上の位置です。FILE・S3のテキスト本文は元のバイト列で保存し、閲覧用にファイル名の末尾を `.txt` にします（例：`.py.txt`・`.sh.txt`）。

削除行と追加行の合計が `Compare_DiffMaxLines`（未指定は200行）を超える場合は、本文の表示を省略し「参照ファイルを確認してください」と表示します。1回の実行で詳細表示が2,000行に達した後も、以降の資材は案内行に切り替えます。本文が1MiB超・総行数が20,000行超・変更行が200文字超・差分計算量が上限超の場合も、理由を表示してファイル参照に切り替えます。

改行コード・BOM等だけが異なる場合は、その違いを案内します。文字コードを判別できない場合も元のバイト列を保存し、ファイルでの確認を案内します。本文を収集していないバイナリ等は、収集元・ハッシュを記載した案内ファイルから原本を確認します。

参照用ファイルは `5_比較レポート作成/outputs/2_差分詳細/<実行ID>/` に保存し、シートの「基準ファイル」「比較先ファイル」のリンクから開きます。資材名・環境・ファイル名の対応は同じ場所の `index.csv` に出力します。レポートを別の場所へ保管・移動する場合は、`comparison.xlsx` と `2_差分詳細` を同じ階層のまま一緒に扱ってください。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `5_比較レポート作成/実行.cmd` → `5_比較レポート作成/scripts/Run-Comparison.ps1` | 収集結果を検出し、ローカル資材収集と比較処理を順番に起動 |
| `5_比較レポート作成/scripts/Collect-LocalInputs.ps1` | ローカルDB・比較元フォルダを収集し、Git情報とGit取得・DB最新化記録を確認 |
| `5_比較レポート作成/scripts/Compare-Results.ps1` | 収集済みデータのハッシュを比較し、資材の不足・差分を判定してExcel作成を呼び出し |
| `5_比較レポート作成/scripts/1_共通処理/FolderAssets.ps1` | 比較元フォルダから相対パス・ハッシュ・指定テキストの本文を取得 |
| `5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1` | ZIP／tar.gzの読み込み、本文の復元・ハッシュ・件数の検証、比較用データの組み立て |
| `5_比較レポート作成/scripts/1_共通処理/ArchiveAssets.ps1` | 指定JAR・ZIPをメモリ上で読み取り、内部ファイルのハッシュ・対象テキスト本文を比較用データへ追加 |
| `5_比較レポート作成/scripts/1_共通処理/AssetPolicies.ps1` | 環境・起点ごとの再帰設定を収集結果から読み取り、対象範囲外の資材を比較から除外。設定変更後の未再収集も検出 |
| `5_比較レポート作成/scripts/1_共通処理/InputInformation.ps1` | 環境・Git・DB・収集ファイルなどの情報をインプット情報シート用に整形 |
| `5_比較レポート作成/scripts/1_共通処理/Write-ExcelReport.ps1` | 比較結果・タイムスタンプ・インプット情報・差分詳細の4シートをExcelへ出力 |
| `5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1` | 変更資材の選択、本文の整形・差分計算、表示上限の判定、参照用ファイルの自動出力・前回分の後片付け |
| `5_比較レポート作成/scripts/2_Excelひな形/ReportTemplate.xlsx` | Excel出力に使用するシート・書式のひな形 |
| `6_共通処理/scripts/Common.ps1` | configの読み込み、DB認証、sqlcmd実行、ハッシュ計算 |
| `6_共通処理/scripts/Paths.ps1` | 収集結果・出力先の解決、環境一覧とGit取得・DB最新化記録の読み込み |
| `6_共通処理/scripts/Git.ps1` | Gitのコミット情報取得とDB最新化記録との整合性確認に使用 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | `LocalDb_UpdateScripts.DDL` から生成した対象一覧を更新・確認し、環境収集と同じDDL範囲で比較 |
| `6_共通処理/scripts/DB/DbSnapshot.ps1` | ローカルDBのDDL・DML収集SQLを生成 |

<a id="common"></a>

## 6_共通処理（機能ID：Common）

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `6_共通処理/scripts/Common.ps1` | configの読み込み・検証、DB認証、sqlcmd実行、ハッシュ計算、ZIP・本文チャンク出力 |
| `6_共通処理/scripts/ArchiveSettings.ps1` | JAR・ZIPの対象指定を検査し、共通の収集条件を組み立て。Common.ps1から読み込み |
| `6_共通処理/scripts/AssetSettings.ps1` | 環境別の起点・再帰設定、LOCALの起点・S3マーカー設定を検査。Common.ps1から読み込み |
| `6_共通処理/scripts/ConfigSettings.ps1` | config読み込み時に比較元の辞書形式と既存配列形式を統一し、DMLの省略値・役割・既定値を補完。誤記や曖昧なスキーマ指定を検査 |
| `6_共通処理/scripts/SqlFiles.ps1` | Gitの確定コミットにあるSQLのファイル名ワイルドカードを展開。DB最新化とDDL対象抽出で共用 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | 指定SQLからDDL比較対象テーブルを抽出・保存し、収集・比較時に設定と一覧の整合性を確認 |
| `6_共通処理/scripts/Paths.ps1` | フォルダと実行記録の場所の解決、実行記録の保存・読み込み、環境一覧と収集範囲の識別ハッシュ生成 |
| `6_共通処理/scripts/Git.ps1` | リポジトリ・コミット情報の取得、Gitパス検証、確定コミットのSQL読み込み |
| `6_共通処理/scripts/DB/DbSnapshot.ps1` | 4の環境収集と5のローカル収集で共用するDDL・DML収集SQLを組み立て |
| `6_共通処理/scripts/DB/ddl.sql` | 外部キー制約を含むテーブル・インデックス定義、シーケンス定義、テーブル作成・定義変更日時の取得 |
| `6_共通処理/scripts/DB/New-DataSql.ps1` | 対象テーブルと除外列を反映したDML収集SQLを生成 |
| `6_共通処理/scripts/DB/Emit-Snapshot.sql` | DBから取得した定義・データのハッシュと本文チャンクを出力 |

<a id="development"></a>

## 7_開発・検証

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `7_開発・検証/scripts/1_テスト/run.ps1` | 模擬SQL・AWSとローカルGitを使用してDB最新化・Windows/Linux収集・比較・Excel出力を検証 |
| `7_開発・検証/scripts/1_テスト/git-sync.ps1` | ローカルの模擬Gitリポジトリで取得・更新・コミット指定・管理先の範囲制限を検証 |
| `7_開発・検証/scripts/1_テスト/localdb-wildcards.ps1` | SQLワイルドカードの定義順・一致順・確定コミットの適用・再実行と、DB再作成前のエラー検知を検証 |
| `7_開発・検証/scripts/1_テスト/ddl-selection.ps1` | 指定DDLからの対象抽出、コメント・引用符・一時テーブル、Gitなし収集、DMLとの独立性、Windows/Linux共通SQL、Excel出力と古い一覧の拒否を検証 |
| `7_開発・検証/scripts/1_テスト/config-simplification.ps1` | 簡易書式と既存書式の比較条件・SQLの一致、役割・DML・SSHの省略値、起点による収集判定、再帰設定・マーカー、誤記・認証・環境名の検査を検証 |
| `7_開発・検証/scripts/1_テスト/difference-details.ps1` | 差分計算・変更資材の選別・表示上限・参照リンク・数値精度・出力の後片付けを検証 |
| `7_開発・検証/scripts/1_テスト/linux-cleanup.sh` | テスト出力先に隔離してLinuxの正常終了・収集失敗・転送失敗・切断・強制終了・削除失敗時の後片付けを検証。run.ps1でも実際の収集処理との接続に使用 |
| `7_開発・検証/scripts/1_テスト/ssh-login.ps1` | 1段・二段階SSHの設定、ログイン処理の生成、認証情報の引用符・転送資材への混入防止を検証 |
| `7_開発・検証/scripts/1_テスト/archives.ps1` | GitのZIP・比較元なしJARの内部比較、変更・追加・欠落、LinuxのFILE/S3収集、破損・不正パス・比較不可の検出を検証 |
| `7_開発・検証/scripts/1_テスト/recursion.ps1`・`mock-s3-recursion.sh` | 環境・起点ごとの再帰設定、FILE/S3直下収集、マーカー、権限エラー、対象外表示、再収集の必要性を検証 |
| `7_開発・検証/scripts/1_テスト/fixtures.ps1` | 模擬DBデータ・テストconfigの生成と、検証用のExcel読み込み補助 |
| `7_開発・検証/scripts/2_開発ツール/build-report-template.mjs` | Excelひな形の生成と、比較レポートの検証・プレビュー画像出力 |
| `7_開発・検証/scripts/2_開発ツール/run-spreadsheet-check.py` | Excel検証ツールをWindowsで実行するための互換処理 |

### 実行手順

テスト結果は `7_開発・検証/outputs` に保存します。

```powershell
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/run.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/run.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/difference-details.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/difference-details.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/git-sync.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/git-sync.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/localdb-wildcards.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/localdb-wildcards.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/ddl-selection.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/ddl-selection.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/config-simplification.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/config-simplification.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/ssh-login.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/ssh-login.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/archives.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/archives.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/recursion.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/recursion.ps1'
```

Linuxの後片付けの検証は、Bashで次を実行します。本番の `/tmp/asset-integrity-check/` には触れず、指定したテスト出力先内に同名のフォルダを作成して検証します。

```bash
bash '7_開発・検証/scripts/1_テスト/linux-cleanup.sh' '4_環境情報の収集/scripts/5_共通処理/linux-session.sh' "7_開発・検証/outputs/linux-cleanup-$(date +%Y%m%d-%H%M%S)"
```

模擬SQL/AWS・ローカルGitでDB再作成の繰り返しと失敗検知、3フォルダのコピーでの収集、Windows/Linuxでの設定に応じた収集、本文・ハッシュ・マーカー・破損検出、比較・4シート出力、Git取得・変更破棄の範囲制限を検証します。外部キー・シーケンスの定義差分とシーケンスの欠落、4のscriptsがない状態での環境間比較、ローカルDB・Git資材を含む比較、共通SQL生成の一致も確認します。Excel本体・Python・jqの追加は通常実行に不要です。

## 動作条件・対応範囲

WindowsはPowerShell 5.1以上とsqlcmdを使用します。Git取得・DB最新化・Git情報取得にはGit、Linux向け転送にはtar.exeとTera Term 5が必要です。

LinuxはBash 4以上、GNU coreutils/findutils、iconv、tar/gzip/base64、nohup、sqlcmdと、実行ユーザー自身のプロセス情報を読み取れる `/proc` を使用します。S3を収集するときだけAWS CLIが必要です。既存のaws s3と同じCLIのs3api list-objects-v2/get-objectを使用します。List/Getと、必要な復号権限を設定してください。

SQL Serverは2016以上、通常の行ストアテーブル・インデックス・シーケンスを対象にします。メモリ最適化・テンポラル・FileTable・特殊インデックス・パーティション等はエラーです。DBのVIEW DEFINITIONと対象テーブルのSELECTが必要で、LOCALにはDB削除・作成と適用SQLの権限も必要です。

FILEのリンク・特殊ファイルはエラーです。空の通常フォルダは比較しません。S3は現在のオブジェクトと0byte・末尾/マーカーを対象とし、過去バージョン・ACL等は比較しません。

環境横断の同時スナップショットではありません。同じリリースで対象更新を止めて収集してください。DBはSERIALIZABLEで読み、更新を待たせることがあります。DB・FILE・S3全体を一括固定する処理はありません。

収集結果のZIP／tar.gzからはsnapshot.txtだけを読みます。余分なメンバー・リンク・不正な本文・512MiB超のsnapshotは拒否します。指定JAR・ZIPの本体もsnapshot内に含まれるため、この容量上限が適用されます。収集結果には指定データ・本文が含まれるため、業務の保管・持ち出しルールに従ってください。

内部比較するJAR・ZIPは、1つにつき50,000エントリ、1ファイル128MiB、非圧縮ファイル合計512MiBまでです。不正な相対パス・重複名・リンク・特殊エントリ・読めないアーカイブはエラーにします。通常のZIP形式のJAR・ZIPが対象で、暗号化や未対応の圧縮方式は使用できません。

実SQL Server、実AWS CLIの権限・大量ページング、Linux実機、Tera Termの対話・SCPは、この作業環境では未実機検証です。

参照資料：[sqlcmd](https://learn.microsoft.com/en-us/sql/tools/sqlcmd/sqlcmd-utility)、[sys.objects](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-objects-transact-sql)、[S3 GetObject](https://docs.aws.amazon.com/cli/latest/reference/s3api/get-object.html)、[Tera Term起動引数](https://teratermproject.github.io/manual/5/en/commandline/teraterm.html)。

<a id="dependencies"></a>

## scriptsの依存関係

機能フォルダを跨ぐscriptsの参照先を示します。outputsの参照先は[出力一覧](#outputs)に記載しています。

| フォルダ | scriptsの依存先 |
|---|---|
| 1_設定 | scriptsなし |
| 2_Git資材の取得 | 6_共通処理のscripts |
| 3_ローカルDB最新化 | 6_共通処理のscripts |
| 4_環境情報の収集 | 6_共通処理のscripts |
| 5_比較レポート作成 | 6_共通処理のscripts |
| 6_共通処理 | 同じフォルダ内の共通処理 |
| 7_開発・検証 | 2〜6のscripts |

開発時のExcelひな形再生成では、7から5の `scripts/2_Excelひな形/ReportTemplate.xlsx` を更新します。

<a id="dependency-diagrams"></a>

## 詳細な依存関係図

矢印のラベルは「呼び出す」「読み込む」「生成する」等の関係を表します。サブグラフに機能フォルダ名がある場合、その中の `scripts`・`outputs` はその機能フォルダを起点とします。それ以外はツール最上位からの相対パスです。設定の実ファイル、outputs内のファイル、一時資材は作業時に作成されます。外部コマンド・DB・Git・S3は、ツールに含むファイルとは区別しています。

### 全体の処理・データの流れ

収集結果は、踏み台Windowsの `4_環境情報の収集/outputs/<環境ID>/` に出力されます。比較用Windowsの同じ相対パスへZIP／tar.gzをコピーします。

```mermaid
flowchart TB
    CFG["1_設定/<br/>LOCAL.psd1・各環境.psd1"]
    LIB["6_共通処理/scripts/<br/>Common.ps1・Paths.ps1・Git.ps1"]
    subgraph LOCAL["比較用Windows"]
        GIT["2_Git資材の取得/<br/>実行.cmd → scripts/Sync-GitSources.ps1"]
        REPO["2_Git資材の取得/outputs/<br/>Git資材・git-sync.json"]
        UPDATE["3_ローカルDB最新化/<br/>実行.cmd → scripts/Update-LocalDb.ps1"]
        LDB[("LOCAL SQL Server<br/>比較専用DB")]
        STATE["3_ローカルDB最新化/outputs/<br/>db-update.json"]
        RETURNED["4_環境情報の収集/outputs/環境ID/<br/>収集結果のZIP・tar.gz"]
        COMPARE["5_比較レポート作成/<br/>実行.cmd → scripts/Run-Comparison.ps1"]
        CAPTURE["scripts/Collect-LocalInputs.ps1<br/>今回のローカル資材を収集"]
        ENGINE["scripts/Compare-Results.ps1<br/>収集済みデータを比較"]
        BASE["5_比較レポート作成/outputs/<br/>1_ローカル資材の収集結果/"]
        XLSX["5_比較レポート作成/outputs/<br/>comparison.xlsx"]
        OTHER["設定した既存フォルダ・別リポジトリ<br/>LocalDb_GitRoot / 比較IDごとのPath"]
    end
    REMOTE_GIT[("Gitリモート")]
    subgraph TARGET["各環境の踏み台Windows・SSH先Linux"]
        COLLECT["4_環境情報の収集/<br/>実行.cmd → scripts/Collect.ps1"]
        RESOURCES["各環境のSQL Server<br/>LinuxのFILE・S3"]
        RESULT["4_環境情報の収集/outputs/環境ID/<br/>Windows: ZIP / Linux: tar.gz"]
    end
    CFG -->|設定| GIT
    CFG -->|設定| UPDATE
    CFG -->|設定| COLLECT
    CFG -->|設定| COMPARE
    LIB -.->|共通処理| GIT
    LIB -.->|共通処理| UPDATE
    LIB -.->|共通処理| COLLECT
    LIB -.->|共通処理| COMPARE
    REMOTE_GIT -->|clone・pull| GIT
    GIT -->|保存| REPO
    REPO -->|確定コミットのSQL| UPDATE
    OTHER -->|指定したGitのSQL| UPDATE
    UPDATE -->|DB再作成・DDL/DML適用| LDB
    UPDATE -->|結果記録| STATE
    RESOURCES -->|読み取り| COLLECT
    COLLECT -->|収集・圧縮| RESULT
    RESULT -->|比較先へ手動コピー| RETURNED
    COMPARE -->|呼出| CAPTURE
    COMPARE -->|呼出| ENGINE
    RETURNED -->|比較入力| ENGINE
    LDB -->|DDL・DML収集| CAPTURE
    REPO -->|実ファイル・Git取得記録| CAPTURE
    OTHER -->|実ファイル| CAPTURE
    STATE -->|最新化の整合性確認| CAPTURE
    CAPTURE -->|今回のローカル収集結果| BASE
    BASE -->|比較入力| ENGINE
    ENGINE -->|4シート出力| XLSX
```

### Git資材の取得・ローカルDB最新化のファイル依存

Git取得とDB最新化は別の起動処理です。Git取得後にDB最新化を自動起動しません。SQLの参照先は `LocalDb_GitRoot`、FILE/S3比較元は比較IDごとのパスで指定するため、取得済みの別リポジトリも使用できます。

```mermaid
flowchart TB
    CFG2["1_設定/LOCAL.psd1"]
    subgraph F2["2_Git資材の取得/"]
        G_CMD["実行.cmd"]
        G_MAIN["scripts/Sync-GitSources.ps1"]
        G_CORE["scripts/GitSync.ps1"]
        G_REPO["outputs/リポジトリフォルダ/"]
        G_LOG["outputs/git-sync.json"]
        G_CMD -->|起動| G_MAIN
        G_MAIN -->|呼出| G_CORE
        G_CORE -->|clone・pull・指定コミットへ切替| G_REPO
        G_MAIN -->|Paths.ps1経由で記録| G_LOG
    end
    subgraph F3["3_ローカルDB最新化/"]
        D_CMD["実行.cmd"]
        D_MAIN["scripts/Update-LocalDb.ps1"]
        D_SQL["scripts/New-RebuildSql.ps1"]
        D_LOG["outputs/db-update.json"]
        D_CMD -->|起動| D_MAIN
        D_MAIN -->|DB再作成SQLを生成| D_SQL
        D_MAIN -->|Paths.ps1経由で記録| D_LOG
    end
    G_MAIN -->|設定読込| CFG2
    D_MAIN -->|パターン展開・適用順の確定| D_ORDER["6_共通処理/scripts/SqlFiles.ps1"]
    D_MAIN -->|設定読込| CFG2
    G_CORE -->|実行| GIT_BIN["gitコマンド"]
    GIT_BIN -->|接続| GIT_REMOTE[("Gitリモート")]
    D_MAIN -->|確定コミットのSQLを読む| GLIB["6_共通処理/scripts/Git.ps1"]
    D_ORDER -->|確定コミットのファイル一覧を読む| GIT_BIN
    GLIB -->|指定パスを読む| SQL_SRC["LocalDb_GitRoot配下のDDL/DML.sql<br/>2のoutputs または既存Git"]
    G_REPO -->|その場所を設定した場合| SQL_SRC
    D_MAIN -->|Common.ps1経由で実行| SQL_BIN["比較用Windowsのsqlcmd"]
    SQL_BIN -->|専用DBを再作成して適用| DB_LOCAL[("LOCAL SQL Server")]
```

### 収集の起動・SQL生成・Windows収集

Windows・Linuxとも同じ `Collect.ps1` から起動します。DDL・DMLは常に収集し、FILE/S3はconfigの有効設定に従います。SQL生成はWindows側で行い、Linuxでは生成済みSQLを転送してLinux上のsqlcmdで実行します。

```mermaid
flowchart TB
    subgraph F4["4_環境情報の収集/"]
        C_CMD["実行.cmd"]
        C_MAIN["scripts/Collect.ps1"]
        C_CORE["scripts/5_共通処理/CollectionCommon.ps1"]
        C_BRIDGE["scripts/5_共通処理/LinuxBridge.ps1"]
        C_SQL["実行時生成<br/>DDL収集SQL・DML収集SQL"]
        C_ZIP["outputs/CICD/CICD-20261204-153000-123.zip<br/>ファイル名は例・中身はsnapshot.txt"]
    end
    subgraph F6DB["6_共通処理/scripts/DB/"]
        C_DBGEN["DbSnapshot.ps1<br/>共用の収集SQL生成"]
        C_DDL["ddl.sql"]
        C_DML["New-DataSql.ps1"]
        C_EMIT["Emit-Snapshot.sql"]
    end
    C_CMD -->|起動| C_MAIN
    C_MAIN -->|読込・呼出| C_CORE
    C_MAIN -->|読込| C_BRIDGE
    C_CORE -->|設定・計画を読む| C_CFG["1_設定/LOCAL.psd1・各環境.psd1"]
    C_CORE -->|呼び出す| C_DBGEN
    C_DBGEN -->|読み込む| C_DDL
    C_DBGEN -->|呼び出す| C_DML
    C_DBGEN -->|出力処理をSQLへ連結| C_EMIT
    C_DDL -->|対象スキーマを反映| C_SQL
    C_DML -->|対象テーブル・除外列を反映| C_SQL
    C_EMIT -->|ハッシュ・本文出力| C_SQL
    C_CORE -->|Windowsの場合| C_WIN["6_共通処理/scripts/Common.ps1<br/>Windowsのsqlcmdで収集SQLを実行"]
    C_SQL -->|SQL入力| C_WIN
    C_WIN -->|Common_Server・Common_Databaseへ接続| C_DB[("対象環境のSQL Server")]
    C_CORE -->|Windows結果を圧縮| C_ZIP
    C_CORE -->|Linuxの場合・SQLと設定を渡す| C_BRIDGE
```

### Linux収集・Tera Term転送

この図のshは、ツール内の元ファイルから転送したコピーをLinuxで実行します。Windows側とLinux側でsqlcmdの実行場所が異なりますが、DB接続先はどちらも各環境configで指定します。

```mermaid
flowchart TB
    subgraph W["踏み台Windows / 4_環境情報の収集/"]
        LB["scripts/5_共通処理/LinuxBridge.ps1"]
        AUTH["scripts/5_共通処理/SshLogin.ps1<br/>1段・二段階SSHのログイン処理生成"]
        TTL["scripts/5_共通処理/collect-linux.ttl<br/>マクロのひな形"]
        SESSION["scripts/5_共通処理/linux-session.sh<br/>監視・終了処理のひな形"]
        PACK["outputs/環境ID/runtime-GUID/<br/>payload.tar.gz・生成マクロ・finalize.ps1"]
        TT["Tera Term / ttermpro.exe"]
        PART["outputs/IT1/<br/>IT1-20261204-153500-123.tar.gz.b64.partial<br/>受信中のファイル名例"]
        FINAL["scripts/5_共通処理/Finalize-Result.ps1"]
        ARCHIVE["outputs/IT1/<br/>IT1-20261204-153500-123.tar.gz<br/>ファイル名は例"]
        LB -->|ひな形を読む| TTL
        LB -->|SSH設定からログイン処理を生成| AUTH
        LB -->|メモリ実行用に組み込む| SESSION
        LB -->|SQL・設定・shをまとめる| PACK
        LB -->|マクロ付きで起動| TT
        PACK -->|生成マクロ・転送資材| TT
        TT -->|受信データを書き込む| PART
        TT -->|生成finalize.ps1経由で呼出| FINAL
        PART -->|Base64復元・SHA-256検証| FINAL
        FINAL -->|正式な結果ファイルを作成| ARCHIVE
    end
    subgraph R["SSH先Linux / 一時フォルダ /tmp/asset-integrity-check/"]
        MANAGER["linux-session.sh<br/>メモリ上で転送・実行・削除を管理"]
        RUN["collect-linux.sh<br/>転送先: scripts/linux/"]
        SQL["sqlcmd<br/>転送したddl.sql・data.sqlを実行"]
        FILE["collect-files.sh<br/>Collect_FileRootsに起点があるとき収集"]
        S3["collect-s3.sh<br/>Collect_S3Rootsに起点があるとき収集"]
        SNAP["work/snapshot.txt → work/result.tar.gz"]
        MANAGER -->|payloadへ展開して実行| RUN
        RUN -->|DDL・DML収集| SQL
        RUN -->|読み込み・条件付き収集| FILE
        RUN -->|読み込み・条件付き収集| S3
        RUN -->|結果をまとめて圧縮| SNAP
    end
    TT -->|監視開始・SCPまたは端末転送| MANAGER
    MANAGER -->|一時フォルダの削除確認を通知| TT
    SQL -->|接続| REM_DB[("Linuxから到達できるSQL Server")]
    FILE -->|読み取り| REM_FILE["Collect_FileRootsのフォルダ"]
    S3 -->|aws s3apiで読み取り| REM_S3[("Collect_S3RootsのS3")]
    SNAP -->|Base64で踏み台Windowsへ転送| TT
```

| ツール内の元ファイル・生成元 | 転送資材内の場所 |
|---|---|
| 4_環境情報の収集/scripts/5_共通処理/collect-linux.sh | scripts/linux/collect-linux.sh |
| 4_環境情報の収集/scripts/3_FILE/collect-files.sh | scripts/linux/collect-files.sh |
| 4_環境情報の収集/scripts/4_S3/collect-s3.sh | scripts/linux/collect-s3.sh |
| 6_共通処理/scripts/DB/DbSnapshot.ps1で生成したSQL | scripts/common/ddl.sql・data.sql |
| configから抽出した環境設定 | config/環境ID.env |
| 環境・DB等の入力情報 | scripts/common/input.records |
| 整合性確認・共通収集範囲ID | checksums.txt・package.id・plan.id |

Linuxへの転送に使うSQL・環境設定・一時資材は、収集処理の実行時に生成します。

### 比較・レポート・本文取り出しのファイル依存

`Run-Comparison.ps1` が4のoutputsから収集結果を探し、今回のローカル収集と比較を順番に呼びます。`Collect-LocalInputs.ps1` は `6_共通処理/scripts/DB/DbSnapshot.ps1` でDB収集SQLを生成します。FILE/S3比較元のGit資材、Git取得記録、DB最新化記録は設定した場所から読みます。

```mermaid
flowchart TB
    subgraph F5["5_比較レポート作成/"]
        P_CMD["実行.cmd"]
        P_RUN["scripts/Run-Comparison.ps1"]
        P_LOCAL["scripts/Collect-LocalInputs.ps1"]
        P_COMPARE["scripts/Compare-Results.ps1"]
        P_FOLDER["scripts/1_共通処理/FolderAssets.ps1"]
        P_READER["scripts/1_共通処理/SnapshotReader.ps1"]
        P_ARCHIVE["scripts/1_共通処理/ArchiveAssets.ps1"]
        P_POLICIES["scripts/1_共通処理/AssetPolicies.ps1"]
        P_INFO["scripts/1_共通処理/InputInformation.ps1"]
        P_WRITER["scripts/1_共通処理/Write-ExcelReport.ps1"]
        P_TEMPLATE["scripts/2_Excelひな形/ReportTemplate.xlsx"]
        P_DETAILS["scripts/1_共通処理/DifferenceDetails.ps1"]
        P_DETAIL_FILES["outputs/2_差分詳細/<br/>index.csv・定義・データ・テキスト本文・参照案内"]
        P_BASE["outputs/1_ローカル資材の収集結果/<br/>baseline.txt・baseline.sha256・baseline.json"]
        P_SOURCES["outputs/1_ローカル資材の収集結果/<br/>sources.json（補助記録）"]
        P_XLSX["outputs/comparison.xlsx<br/>比較結果・タイムスタンプ・インプット情報・差分詳細"]
        P_CMD -->|起動| P_RUN
        P_RUN -->|今回のローカル資材を収集| P_LOCAL
        P_RUN -->|比較を呼出| P_COMPARE
        P_LOCAL -->|ファイル収集・ハッシュ| P_FOLDER
        P_LOCAL -->|保存| P_BASE
        P_LOCAL -->|保存| P_SOURCES
        P_COMPARE -->|ローカル結果を読む| P_BASE
        P_COMPARE -->|アーカイブ・本文・ハッシュを検査| P_READER
        P_COMPARE -->|JAR・ZIP内のファイルを読み取る| P_ARCHIVE
        P_COMPARE -->|環境ごとの対象範囲を確認| P_POLICIES
        P_COMPARE -->|入力情報を整形| P_INFO
        P_COMPARE -->|差分表示行・参照ファイルを作成| P_DETAILS
        P_DETAILS -->|保存| P_DETAIL_FILES
        P_DETAILS -->|差分表示行を渡す| P_WRITER
        P_COMPARE -->|Excel作成| P_WRITER
        P_WRITER -->|ひな形を読む| P_TEMPLATE
        P_WRITER -->|出力| P_XLSX
    end
    P_RUN -->|収集結果ファイルを探す| P_RETURN["4_環境情報の収集/outputs/環境ID/<br/>ZIP・tar.gzを各環境1つ"]
    P_READER -->|読み取る| P_RETURN
    P_LOCAL -->|DB収集SQL生成を共用| P_SQLGEN["6_共通処理/scripts/<br/>DB/DbSnapshot.ps1"]
    P_LOCAL -->|最新化の状態・Git取得記録を読む| P_STATE["2_Git資材の取得/outputs/git-sync.json<br/>3_ローカルDB最新化/outputs/db-update.json"]
    P_FOLDER -->|実ファイルを読む| P_SOURCE["Compare_FileSets / Compare_S3Sets<br/>比較IDごとのパスで指定したローカルフォルダ"]
    P_LOCAL -->|Git情報・更新元の整合性確認| P_GITLIB["6_共通処理/scripts/Git.ps1<br/>およびgitコマンド"]
    P_LOCAL -->|参照DBのDDL/DMLを読む| P_LDB[("LOCAL SQL Server")]
    P_RUN -->|設定を読む| P_CFG["1_設定/LOCAL.psd1"]
    P_COMPARE -->|環境名・列順・範囲を読む| P_TARGETCFG["1_設定/各環境.psd1"]
```

`Compare_CollectLocal=false` の場合はローカル収集を省略します。`sources.json` は補助記録で、比較処理が直接読むローカル入力はbaselineの3ファイルです。差分のある資材の本文を自動出力し、差分詳細シートから参照する処理は次の関係です。

```mermaid
flowchart LR
    E_MAIN["5_比較レポート作成/scripts/<br/>Compare-Results.ps1"]
    E_DIFF["scripts/1_共通処理/<br/>DifferenceDetails.ps1"]
    E_INPUT["検証済みの収集データ<br/>DDL・DML・FILE・S3の本文"]
    E_FILES["outputs/2_差分詳細/<br/>参照ファイル・index.csv"]
    E_WRITER["scripts/1_共通処理/<br/>Write-ExcelReport.ps1"]
    E_EXCEL["comparison.xlsx<br/>差分詳細シート・参照リンク"]
    E_MAIN -->|実行.cmdから自動実行| E_DIFF
    E_INPUT -->|変更資材の本文を読む| E_DIFF
    E_DIFF -->|参照ファイルを出力| E_FILES
    E_DIFF -->|差分表示行を渡す| E_WRITER
    E_WRITER -->|シート・リンクを出力| E_EXCEL
    E_EXCEL -.->|ファイルを開く| E_FILES
```

### 開発・検証の依存

テストは模擬SQL・AWSとローカルGitを使用し、検証結果を `7_開発・検証/outputs` へ保存します。開発用ツールはExcelひな形の生成・検証に使用します。

```mermaid
flowchart TB
    subgraph F7["7_開発・検証/scripts/"]
        T_RUN["1_テスト/run.ps1"]
        T_FIX["1_テスト/fixtures.ps1"]
        T_GIT["1_テスト/git-sync.ps1"]
        T_BUILD["2_開発ツール/build-report-template.mjs"]
        T_CHECK["2_開発ツール/run-spreadsheet-check.py"]
    end
    T_RUN -->|模擬データ・テスト設定・Excel読取補助| T_FIX
    T_RUN -->|模擬SQL/AWSで実行確認| T_TARGET["3_ローカルDB最新化<br/>4_環境情報の収集<br/>5_比較レポート作成<br/>6_共通処理"]
    T_GIT -->|模擬Gitで実行確認| T_GITCORE["2_Git資材の取得/scripts/<br/>GitSync.ps1・Sync-GitSources.ps1"]
    T_RUN -->|結果・ログ| T_OUT["7_開発・検証/outputs/"]
    T_GIT -->|結果・ログ| T_OUT
    T_BUILD -->|開発用ライブラリ| T_ART["Node.js・artifact-tool"]
    T_BUILD -->|ひな形を生成| T_XLSX["5_比較レポート作成/scripts/<br/>2_Excelひな形/ReportTemplate.xlsx"]
    T_BUILD -->|検証時に読み込み・画像出力| T_REPORT["生成済みcomparison.xlsx<br/>プレビューは7のoutputsへ"]
    T_CHECK -->|開発用Pythonで実行| T_TOOLS["外部のExcel書式・計算・印刷設定用スクリプト"]
```

`README.md` は操作・構成・この依存図をまとめた説明書です。`.gitignore` は各outputs、実config等をGit管理から除外する設定です。PowerShell・シェルからは直接読み込まず、Gitが参照します。
