# 資材整合性チェック

## 概要

Gitの資材や各環境のリリース資材を照合し、SQL Serverの定義・登録済みデータ、Linux上のファイル、S3オブジェクトの内容が一致しているかを点検します。

Linux上のファイルは、中身から算出したSHA-256で一致を判定します。指定した起点配下のフォルダは、空フォルダも含めて相対パスで照合します。

S3はオブジェクトの中身から算出したSHA-256で一致を判定します。0byteでキーの末尾が `/` のオブジェクトの有無も確認します。

DBは、GitのDDL・DMLを適用したローカルの比較専用DBや各環境のDBから、定義・登録済みデータを同じ形式で取り出して照合します。

DBの定義・登録済みデータや対象テキストファイルは、変更箇所も確認できます。指定したJAR・ZIPは、変更・追加・削除された内部ファイルが分かります。Eclipseプラグイン同梱のCFRが使える場合は、差分のあるJAR内のクラスを逆コンパイルしたJavaコードも確認できます。

比較結果をHTMLとExcelに出力します。HTMLでは、比較結果・差分詳細・比較に使ったデータをタブで切り替えられます。

## 全体構成

機能フォルダを最上位に置いています。機能の実行は、各機能フォルダ配下の `実行.cmd` をダブルクリックして行います。PS1・SH・TTL・SQLの各ファイルは、`実行.cmd` から呼び出される処理で使用します。`6_共通処理` は各機能の共通ライブラリで、直接実行する入口や出力はありません。

Git資材の取得、ローカルDB最新化、環境情報の収集、比較レポート作成が、ツール内の別フォルダから参照するスクリプトは `6_共通処理` 配下のものだけです。

実行に使うスクリプトやExcelのひな形は `scripts` に置きます。生成物は原則として、作成した機能の `outputs` に保存します。`outputs` は実行時に自動作成し、Git管理から除外します。

**作成元とは別の機能フォルダの直下に出力するのは、`ddl-targets.json` だけです。** `2_Git資材の取得` が作成し、収集先へ設定とまとめてコピーできるよう `1_設定` の直下に保存します。このファイルもGit管理から除外します。

### 実行中の進捗

各機能の `実行.cmd` では、時刻・処理名・現在の作業を画面に表示します。括弧内は「現在の工程／全工程」、または「処理中の対象／対象総数」です。

```text
[12:34:56] [比較レポート作成] 各環境の収集結果を読み込んでいます (3/8)
[12:34:56] [収集結果の読込] IT1-20261206-123000-000.tar.gz (1/2)
[12:34:57] [資材比較] app/run.sh (1/120)
```

Git取得はリポジトリごと、DB最新化はSQLファイルごとに進捗を表示します。収集・比較では、DB定義・データの読み取り、ファイルの確認・ハッシュ計算、JAR・ZIPの内部解析、差分詳細作成、HTML・Excel出力の状況を確認できます。大量の対象の件数表示は間隔を空け、Windows側では先頭・末尾と約10秒間隔に抑えます。

Linux収集では、Tera Termの認証・送信・収集・受信・検証の状況を起動元のWindows画面にも表示します。同じ段階が続く間は30秒ごとに経過秒数を表示し、詳しいSQL・FILE・S3の進捗はTera Termでも確認できます。表示の連携に使う `progress.txt` はWindows側の転送用一時フォルダ内に置き、終了時にフォルダとともに削除します。

進捗は画面に表示し、収集明細やレポートの内容には含めません。エラー時には直前の進捗表示で、どの処理まで進んだかを確認できます。

### 利用の流れ

- **1_設定**で、各環境の接続先と収集・比較の対象を設定します。
- **2_Git資材の取得**は、比較に使うGit資材を取得する場合に実行します。`LocalDb_SqlFiles.DDL` を指定した場合も実行し、環境の収集前に `1_設定/ddl-targets.json` を作成します。収集と比較には、同じテーブル一覧を使います。
- **3_ローカルDB最新化**は、各環境のDBをGitの定義・登録済みデータと照合する場合に実行します。GitのDDL・DMLを適用して比較専用DBを最新化します。
- **4_環境情報の収集**を各環境の踏み台Windowsで実行し、出力されたZIP／tar.gzを比較実行Windowsにコピーします。
- **5_比較レポート作成**で資材を照合し、結果をExcelに出力します。収集済みの環境同士だけでも比較できます。

図に出てくる出力物の保存場所と使い道は、表の同じ名前の行で確認できます。[出力一覧（生成物）](#generated-outputs)

```mermaid
flowchart LR
    subgraph LOCAL["比較実行Windows"]
        GIT["2_Git資材の取得"]
        SOURCE["📁 Git資材のフォルダ"]
        GIT_RECORD["📄 Git取得記録"]
        subgraph SETTINGS["📁 1_設定"]
            CONFIG_FILES["📄 LOCAL.psd1・環境別の設定ファイル"]
            DDL_TARGETS["📄 DDL比較対象テーブル一覧<br/>ddl-targets.json"]
        end
        UPDATE["3_ローカルDB最新化"]
        DB[("比較専用DB<br/>SQL Server")]
        DB_RECORD["📄 DB最新化記録"]
        COMPARE["5_比較レポート作成"]
        REPORT["📄 比較レポート<br/>📄 統合HTML<br/>📄 比較に使用した各環境の収集データ<br/>📄 ローカル資材の収集データ（ローカル収集時）"]
    end
    subgraph TARGET["各環境の踏み台Windows"]
        COLLECT["4_環境情報の収集"]
        CICD_DB[("CICDのSQL Server<br/>収集を実行するWindows上")]
        ARCHIVE["📄 環境の収集結果ファイル<br/>ZIP／tar.gz"]
    end
    subgraph RELAY["中継サーバ（Linux）"]
        HOP["収集先へSSH接続"]
    end
    subgraph LINUX["収集先Linux"]
        LINUX_COLLECT["DB・FILE・S3を収集<br/>tar.gzにまとめる"]
    end
    S3[("AWS S3")]
    RDS[("Amazon RDS（SQL Server）")]
    GIT -->|取得・同期| SOURCE
    SOURCE -->|指定したDDL・DML| UPDATE
    UPDATE -->|DB再作成・適用| DB
    SOURCE -.->|FILE・S3の比較元に指定した場合| COMPARE
    DB -.->|ローカルDBも比較する場合| COMPARE
    COLLECT -->|Windows収集時にDB定義・登録済みデータを取得| CICD_DB
    COLLECT -->|Windowsの収集結果をZIPで出力| ARCHIVE
    COLLECT -->|1段階SSHで直接接続| LINUX_COLLECT
    COLLECT -->|二段階SSHの1段目| HOP
    HOP -->|二段階SSHの2段目| LINUX_COLLECT
    LINUX_COLLECT -->|収集結果を踏み台Windowsへ転送| ARCHIVE
    ARCHIVE ==>|手動コピーして入力| COMPARE
    COMPARE -->|比較結果を出力| REPORT
    LINUX_COLLECT -->|設定時にオブジェクトを取得| S3
    LINUX_COLLECT -->|DB定義・登録済みデータを取得| RDS
    GIT -->|取得記録を保存| GIT_RECORD
    UPDATE -->|DB最新化記録を保存| DB_RECORD
    GIT -.->|DDLのSQL指定時に作成| DDL_TARGETS
    SETTINGS ==>|収集前にフォルダごとコピー| COLLECT
    SETTINGS -.->|設定とDDL比較対象を確認| COMPARE
    linkStyle 11,18 stroke:#d97706,stroke-width:3px
```

<a id="outputs"></a>

### 出力一覧

ツール配下の出力場所は、最上位フォルダからの相対パスで記載しています。ツール外の出力場所は、OSの一時フォルダの場所やSQL Serverの接続先・DB名で示しています。

<a id="generated-outputs"></a>

#### ■ 生成物

| 作成元（実行場所） | 出力物 | 出力場所 | 参照元・用途 |
|---|---|---|---|
| 2_Git資材の取得<br>（比較実行Windows） | Git資材のフォルダ | `2_Git資材の取得/outputs/<Folder>/` | 指定したリポジトリのブランチ・コミットを展開した作業フォルダです。2が再取得時に同期し、3が「比較専用DB」に適用するSQLを読み取ります。設定に応じて5が「比較レポート」を作る際のFILE・S3比較元に使います。 |
| 2_Git資材の取得<br>（比較実行Windows） | Git取得記録 | `2_Git資材の取得/outputs/git-sync.json` | Git資材の取得日時・ブランチ・コミット等を記録したJSONファイルです。5が「比較レポート」に取得情報を載せます。 |
| 2_Git資材の取得<br>（比較実行Windows） | DDL比較対象テーブル一覧 | `1_設定/ddl-targets.json` | `LocalDb_SqlFiles.DDL` で指定したSQLから抽出したテーブル名の一覧です。4が「環境の収集結果ファイル」を作る際と、5が比較する際にDDLの対象を決めるために使います。収集先へは `1_設定` ごとコピーします。 |
| 3_ローカルDB最新化<br>（比較実行Windows） | 比較専用DB | LOCALの `Common_DBServer` で指定したSQL Server内の、`Common_DBName` で指定したDB | GitのDDL・DMLを適用した比較元のDBです。5がDDLと登録済みデータを取得し、「ローカル資材の収集データ」に記録します。 |
| 3_ローカルDB最新化<br>（比較実行Windows） | DB最新化記録 | `3_ローカルDB最新化/outputs/db-update.json` | 「比較専用DB」の最新化の状態を記録するJSONファイルです。最新化に成功すると、完了日時、適用したGitコミット、最新化設定のハッシュ、実際に適用したSQLファイルのパス（適用順）を記録します。「比較レポート」の作成時に、ローカルDBを比較に使えるか確認するために参照します。 |
| 4_環境情報の収集<br>（踏み台Windows） | 環境の収集結果ファイル | `4_環境情報の収集/outputs/<環境ID>/<環境ID>-yyyyMMdd-HHmmss-fff.zip`（Windows収集時）<br>`4_環境情報の収集/outputs/<環境ID>/<環境ID>-yyyyMMdd-HHmmss-fff.tar.gz`（Linux収集時） | 対象環境で収集した明細を格納したZIP／tar.gzです。今回使う1つを比較実行Windowsの同じ相対パスへコピーします。5が中の `snapshot.txt` を読み取り、「比較に使用した各環境の収集データ」として保存します。 |
| 5_比較レポート作成<br>（比較実行Windows） | 比較レポート | `5_比較レポート作成/outputs/<実行日時>/comparison.xlsm` | 「比較結果」と「比較に使ったデータ」の2シートを含むマクロ有効ブックです。「比較結果」の差分リンクは「統合HTML」の該当箇所を開きます。 |
| 5_比較レポート作成<br>（比較実行Windows） | 統合HTML | `5_比較レポート作成/outputs/<実行日時>/diff.html` | 「比較結果」「差分詳細」「比較に使ったデータ」をタブで切り替えられるHTMLファイルです。差分の本文と参照資料も収録します。 |
| 5_比較レポート作成<br>（比較実行Windows。ローカル資材を収集する場合） | ローカル資材の収集データ | `5_比較レポート作成/outputs/<実行日時>/snapshots/LOCAL_snapshot.txt` | ローカルDB・FILE・S3の収集明細をまとめたテキストファイルです。先頭のJSONに収集条件・日時・適用したSQLの一覧と順序を記録し、明細にFILE・S3の収集元フォルダ、Gitリポジトリのルート、ブランチ・コミットなども記録します。5が「比較レポート」の作成前に収集して比較に使います。 |
| 5_比較レポート作成<br>（比較実行Windows） | 比較に使用した各環境の収集データ | `5_比較レポート作成/outputs/<実行日時>/snapshots/<環境ID>_snapshot.txt` | 今回の比較に使用した各環境の収集明細です。「環境の収集結果ファイル」から `snapshot.txt` を取り出し、環境ID付きのファイル名で保存します。 |
| 7_開発・検証<br>（開発用Windows） | 開発・検証結果（テストデータ・レポート・ログ） | `7_開発・検証/outputs/` 配下の検証用フォルダ | テストで使用した入力データと、実行結果のレポート・ログです。7のテストやExcelの検証で使用します。 |
| 7のbuild-report-template.mjs<br>（開発用Windows） | Excelひな形 | `5_比較レポート作成/scripts/2_Excelひな形/ReportTemplate.xlsx` | 「比較レポート」のシート構成と書式を定義したExcelファイルです。5が「比較レポート」の作成時に読み込みます。開発時にひな形を再生成すると更新されます。 |

`4_環境情報の収集/outputs/<環境ID>/` は、踏み台Windowsでは収集結果の出力先、比較実行Windowsでは5の入力置き場です。

3のSQL参照元は `LocalDb_SqlGitRoot`、5のFILE・S3比較元は `Compare_FileSets`・`Compare_S3Sets` の比較IDごとのパスで指定します。2の出力場所以外にある既存リポジトリ・フォルダも指定できます。

<a id="temporary-assets"></a>

#### ■ 一時資材

二段階SSHの場合、ツールは1段階目のSSH接続先（中継サーバ）にファイルを出力しません。Linux側の一時資材は、2段階目のSSH接続先である収集先Linuxに作成します。

| 作成元（実行場所） | 出力物 | 出力場所 | 参照元・用途 |
|---|---|---|---|
| 4のLinuxBridge.ps1<br>（踏み台Windows） | 転送用一時フォルダ（Windows） | `4_環境情報の収集/outputs/<環境ID>/linux-transfer-<GUID>/` | 収集先Linuxへの送信資材と、受信・終了確認用のファイルを置く作業フォルダです。配下に `payload/`、「収集用アーカイブ（送信用）」、二段階SSHで使う「送信用Base64ファイル」を置きます。生成マクロ `collect-linux.ttl`、受信結果を確定する `finalize.ps1`、終了状態を記録する `status.txt` も作成します。生成マクロにはSSH認証情報を含む場合があります。終了処理でフォルダごと削除します。 |
| 4のLinuxBridge.ps1<br>（踏み台Windows） | 収集用アーカイブ（送信用） | `4_環境情報の収集/outputs/<環境ID>/linux-transfer-<GUID>/payload.tar.gz` | 収集用のSQL・SH・環境設定などをまとめた圧縮ファイルです。SSHが1段の場合はSCPで送り、二段階SSHの場合は「送信用Base64ファイル」に変換して送ります。 |
| 4のLinuxBridge.ps1<br>（踏み台Windows） | 送信用Base64ファイル | `4_環境情報の収集/outputs/<環境ID>/linux-transfer-<GUID>/payload.b64`（二段階SSHの場合） | 「収集用アーカイブ（送信用）」をBase64に変換したテキストファイルです。Tera TermのSCP先は1段目の中継サーバなので、そこにファイルを残さないよう、マクロが2段目のSSH端末経由で収集先Linuxへ1行ずつ送ります。 |
| 4のlinux-session.sh<br>（収集先Linux。マクロからメモリ上で起動） | Linux収集の一時フォルダ | `/tmp/asset-integrity-check/` | 収集先Linuxで転送・展開・収集に使う一時資材をまとめるフォルダです。配下に「展開用一時フォルダ（収集先Linux）」と「収集作業用一時フォルダ（収集先Linux）」を作ります。正常・異常終了時にフォルダごと削除し、削除確認後に収集完了を通知します。 |
| 4のlinux-session.sh<br>（収集先Linux） | Linux収集の実行IDファイル | `/tmp/asset-integrity-check/.session` | 「Linux収集の一時フォルダ」の作成時に、今回の実行IDを1行記録したファイルです。後片付けではIDを照合し、今回の実行で作ったフォルダと確認できた場合だけ、フォルダごと削除します。 |
| 4のcollect-linux.ttl<br>（踏み台Windowsから収集先Linuxへ転送） | 収集用アーカイブ（受信後） | `/tmp/asset-integrity-check/payload.tar.gz` | 踏み台Windowsで作成した「収集用アーカイブ（送信用）」の収集先Linux上のコピーです。SSHが1段の場合はSCPで受信し、二段階SSHの場合は「受信したBase64ファイル」から復元します。終了時に「Linux収集の一時フォルダ」ごと削除します。 |
| 4のlinux-session.sh<br>（収集先Linux） | 受信したBase64ファイル | `/tmp/asset-integrity-check/payload.b64`（二段階SSHの場合） | 二段階SSHで踏み台Windowsの「送信用Base64ファイル」を受信したテキストファイルです。収集先Linuxで「収集用アーカイブ（受信後）」に戻します。終了時に「Linux収集の一時フォルダ」ごと削除します。 |
| 4のlinux-session.sh<br>（収集先Linux） | 展開用一時フォルダ（収集先Linux） | `/tmp/asset-integrity-check/payload/` | 「収集用アーカイブ（受信後）」から取り出したSQL・SH・環境設定を置く作業フォルダです。収集処理で使い、終了時に「Linux収集の一時フォルダ」ごと削除します。 |
| 4のcollect-linux.sh<br>（収集先Linux） | 収集作業用一時フォルダ（収集先Linux） | `/tmp/asset-integrity-check/work/`（外部コマンドの `TMPDIR` はその配下の `tmp/`） | SQLの出力（`ddl`・`data`）、収集途中の明細（`records`）、FILE・S3の一覧や取得したファイルを置く作業フォルダです。配下に「収集結果の明細」と「収集結果（Windows送信用）」を作り、S3の一括ダウンロードには `s3-download.*` を使います。`linux-session.sh` が収集プロセスを止めた後、「Linux収集の一時フォルダ」ごと削除します。 |
| 4のcollect-linux.sh<br>（収集先Linux） | 収集結果の明細 | `/tmp/asset-integrity-check/work/snapshot.txt` | DB・FILE・S3の収集結果をまとめたテキストファイルです。Linux収集時は「収集結果（Windows送信用）」に格納します。Windows収集時は「環境の収集結果ファイル」のZIP内に直接作成します。 |
| 4のcollect-linux.sh<br>（収集先Linux） | 収集結果（Windows送信用） | `/tmp/asset-integrity-check/work/result.tar.gz` | 「収集結果の明細」を格納したtar.gzです。踏み台WindowsがSSH端末経由で受信し、日時付きの「環境の収集結果ファイル」として保存します。 |
| 5のCompare-Results.ps1<br>（比較実行Windows） | 比較処理のロックファイル | `5_比較レポート作成/outputs/.comparison.lock` | 同じ出力先での比較の二重実行を防ぐファイルです。ローカル資材の収集前に取得し、「比較レポート」の作成が終わるまで保持します。終了時に自動削除します。 |
| 3・4・5のSQL実行処理<br>（Windows） | SQL実行用一時ファイル（Windows） | Windowsの一時フォルダ（`[IO.Path]::GetTempPath()`）内に `GetTempFileName()` で作成するファイル | sqlcmdの入力SQLと実行結果を一時保存するファイルです。各SQL実行処理の終了時に削除します。 |
| 4のcollect-linux.ttl<br>（踏み台Windows） | 結果受信用ログ | `4_環境情報の収集/outputs/<環境ID>/<環境ID>-yyyyMMdd-HHmmss-fff.tar.gz.receive.log.partial` | 認証完了後にTera Termの自動バイナリログで保存する受信データです。Windows側でストリーム復元し、SHA-256・実行ID・環境ID・Linuxの削除完了を確認した後に結果を確定してログを削除します。失敗時は調査用に残します。 |
| 2・3・4の各出力処理 | 確定前の出力ファイル | `2_Git資材の取得/outputs/git-sync.json.partial`<br>`3_ローカルDB最新化/outputs/db-update.json.partial`<br>`1_設定/ddl-targets.json.partial`<br>`4_環境情報の収集/outputs/<環境ID>/` 内の `*.zip.partial`・`*.tar.gz.partial` | 「Git取得記録」「DB最新化記録」「DDL比較対象テーブル一覧」「環境の収集結果ファイル」の書き出し途中のファイルです。完了後に正式名へ切り替えるか削除します。比較では確定したファイルを参照します。 |
| 5のCompare-Results.ps1<br>（比較実行Windows） | 比較レポート作成中のフォルダ | `5_比較レポート作成/outputs/<実行日時>.partial/` | 「比較レポート」「統合HTML」と、比較に使用した収集データを書き出す作業フォルダです。完了時に `.partial` を外して確定します。途中でエラーが発生した場合は削除します。 |
| 5のJavaClassDetails.ps1<br>（比較実行Windows） | CFR実行用の一時ファイル | `5_比較レポート作成/outputs/<実行日時>.partial/` 内の `.cfr.jar`・`.cfr.class` | Eclipseプラグインから取り出したCFRのJARと、逆コンパイルするクラスの一時コピーです。「統合HTML」に収録する逆コンパイル結果を作る際に使います。クラスは処理ごとに、CFRは逆コンパイルの完了後に削除します。 |

### 再実行・削除時の扱い

| 出力物 | 再実行時の動作 | 削除した場合の影響 |
|---|---|---|
| Git資材のフォルダ | 取得済みなら同期し、ローカル変更・未追跡・Git無視ファイルを破棄 | 3・5で参照する場合は再取得が必要。以前の内容が必要ならコミットを指定して取得 |
| Git取得記録 | Git取得成功時に上書き。失敗時は前回の記録が残る場合がある | 取得記録・取得日時をレポートへ載せられなくなる。2の再実行で新しい記録を作成 |
| DDL比較対象テーブル一覧 | 2の再実行で、現在のGitコミットの `LocalDb_SqlFiles.DDL` から再抽出して上書き | DDLのSQLを指定した収集・比較の前に、2で再生成して対象環境にもコピー |
| 比較専用DB | 既存DBを削除・再作成し、DDL→DMLの順で適用 | ローカルDBの比較には3で再作成が必要 |
| DB最新化記録 | DB再作成前に処理中を記録し、成功時に成功記録へ更新。処理中に失敗した場合は成功記録にならない | DB本体が残っていても、5ではローカルDBを未収集として扱う。ローカルDBも比較する場合は3の再実行が必要 |
| 環境の収集結果ファイル | 日時付きの別ファイルを追加 | その時点の収集結果を使用できなくなる。比較実行Windowsには今回使用するものを1環境につき1つだけ配置し、過去分は別の場所に保管 |
| 比較レポート | 実行日時ごとに新しいフォルダへ保存し、過去分を保持 | その回の比較結果を確認できなくなる |
| 統合HTML | 比較レポートと同じ実行日時フォルダに保存 | その回の結果・差分・使用データをHTMLで閲覧できなくなる。Excelの差分リンクを使う場合は比較レポートと同じ場所に置く |
| ローカル資材の収集データ | ローカル資材を比較に使用した回のフォルダに保存 | その回に使用したローカル収集データを確認できなくなる |
| 比較に使用した各環境の収集データ | 比較に使用した環境ごとにその回のフォルダに保存 | その回に使用した環境の収集明細を確認できなくなる |
| 開発・検証結果（テストデータ・レポート・ログ） | 検証用フォルダへ出力。ログ等の上書きは実行方法による | 必要な検証記録を保管して削除。通常の収集・比較には影響しない |
| Excelひな形 | 開発用のひな形生成で上書き | 比較レポートの作成に必要。削除した場合はGitから復元するか再生成 |
| [一時資材](#temporary-assets) | 処理完了時に削除、または正式名に切り替え。異常終了等で残る場合がある | 実行中には削除しない。処理終了後に残存を確認して削除し、正式な出力がなければ再実行 |

<a id="settings"></a>

## 1_設定

省略可否は、その設定を使う機能・収集対象を実行する場合の条件です。「条件付き可」の条件は内容欄に記載しています。デフォルト値は省略時の値・動作で、「—」は既定値なしを表します。

<a id="config-common"></a>

### 共通設定（Common_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Common_EnvironmentId` | 全環境 | 不可 | — | ファイル名と一致する環境ID。Excelの対象環境名にも使用。LOCALは比較元、それ以外は収集対象として自動判定。※1 | `'LOCAL'`、`'CICD'`、`'IT1'`、`'IT2'` |
| `Common_Platform` | 全環境 | 不可 | — | Windows収集かLinux収集かを指定。LOCALはWindows。 | CICD：`'Windows'`、IT1・IT2：`'Linux'` |
| `Common_DBServer` | 全環境 | 不可 | — | SQL Serverの接続先。LOCALは自PC、対象環境は収集実行先から接続できるサーバを指定。 | `'localhost'`、`'ci-sql'`、`'it1-sql'` |
| `Common_DBName` | 全環境 | 不可 | — | 対象DB名。LOCALは最新化のたびに削除・再作成する比較専用DB。 | LOCAL：`'AppDb_Reference'`、対象環境：`'AppDb'` |
| `Common_DBUser` | 全環境 | 不可 | — | SQL認証のユーザー名。統合認証では空文字を指定。※2 | `''`、`'app_user'` |
| `Common_DBPassword` | 全環境 | 不可 | — | SQL認証のパスワード。統合認証では空文字を指定。※2 | `''`、`'REPLACE_WITH_DB_PASSWORD'` を実際の値へ変更 |
| `Common_DBTrustServerCertificate` | 全環境 | 可 | `$false` | SQL Serverの証明書を検証せず信頼する場合は `$true` を設定。Windows・Linuxの `sqlcmd` に `-C` を渡す。 | `$true`、`$false` |

<a id="config-git"></a>

### Git資材の取得（Git_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Git_Sources` | LOCAL | 条件付き可 | `@()` | 取得するリポジトリの配列。同期には1件以上指定し、既存のGitリポジトリからDDL比較対象テーブル一覧だけ作る場合は省略可。管理先のローカル変更・未追跡・Git無視ファイルは同期時に破棄。 | 下表の項目を持つ連想配列を `@(...)` に列挙 |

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
| `LocalDb_SqlGitRoot` | LOCAL | 不可 | — | DBに適用するSQL資材と、DDL比較対象の抽出元となるGitルート。※3 | `'../2_Git資材の取得/outputs/database'` |
| `LocalDb_Collation` | LOCAL | 可 | `''`（自動） | DBの照合順序。空文字は既存DBの設定を維持し、初回はSQL Server既定値を使用。 | `''`、`'Japanese_CI_AS'` |
| `LocalDb_SqlFiles` | LOCAL | 不可 | — | DB再作成後に適用するSQLファイルのパス・パターン。DDL→DMLの順に適用し、合計1件以上のSQLを指定。 | 下表の `DDL`・`DML` を持つ連想配列 |

| LocalDb_SqlFiles内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `DDL` | 条件付き可 | `@()` | Gitルート起点の相対パス。ファイル名に `*`・`?` を指定可能。配列の定義順に展開し、1指定内ではファイル名の文字コード順に適用。このSQLの `CREATE TABLE` からDDL比較対象も抽出。DMLにSQLを指定する場合は省略可。 | `@('database/ddl/00_*.sql', 'database/ddl/10_*.sql')` |
| `DML` | 条件付き可 | `@()` | 指定方法・適用順はDDLと同じ。DDLにSQLを指定する場合は省略可。DDL・DMLの両方が空の設定は不可。 | `@('database/dml/*.sql')`、`@()` |

<a id="config-collect"></a>

### 環境情報の収集（Collect_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Collect_Schemas` | LOCAL | 不可 | — | DDL収集対象のスキーマ名。1件以上指定。※4 | `@('dbo')` |
| `Collect_DmlTables` | LOCAL | 不可 | — | 登録済みデータを収集するテーブルの配列。1件以上指定。※4 | 下表の項目を持つ連想配列を `@(...)` に列挙 |
| `Collect_FileRoots` | 対象環境 | 可 | `@{}`（対象外） | 各Linux環境でファイルとフォルダを収集する起点。比較IDごとにLinuxの絶対パスを指定。※5・※6 | `@{ app=@{ Path='/opt/app'; Recursive=$false } }` |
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
| `PathAliases` | 可 | `@{}` | 実際のファイル・オブジェクト名を照合名に読み替える。両側とも起点からの相対パス。左辺はファイル名部分に `*` を使える。[設定例](#collection-path-rules) | `@{ 'lib/app-*.jar'='lib/app.jar' }` |
| `ExcludeFiles` | 可 | `@()` | FILEで収集しない個別ファイルの相対パス。 | `@('draft.txt')` |
| `ExcludeFolders` | 可 | `@()` | FILEで収集しないフォルダの相対パス。フォルダと配下の資材が対象。 | `@('jobs')` |
| `ExcludeObjects` | 可 | `@()` | S3で収集しない個別オブジェクトの相対キー。末尾 `/` のオブジェクトも個別指定できる。 | `@('draft.txt', 'logs/')` |
| `ExcludePrefixes` | 可 | `@()` | S3で収集しない相対プレフィックス。プレフィックスのマーカーと配下のオブジェクトが対象。 | `@('jobs/')` |

| Collect_DmlTables内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Schema` | 条件付き可 | `Collect_Schemas` の唯一の値 | テーブルのスキーマ名。`Collect_Schemas` が複数の場合は各テーブルに明示。 | `'dbo'` |
| `Table` | 不可 | — | テーブル名。 | `'CodeMaster'` |
| `ExcludeColumns` | 可 | `@()`（全列比較） | 比較から除外する列名。列名は大文字小文字まで一致させる。 | `@('UpdatedAt', 'UpdatedBy')`、`@()` |

<a id="config-compare"></a>

### 比較レポート作成（Compare_）

| 設定項目 | 記載先（※1） | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| `Compare_CollectLocal` | LOCAL | 可 | `$true` | 比較時にローカルDB・比較元フォルダも収集するかを指定。`$false` でも、設定済みのS3マーカーは各環境の収集結果と照合する。 | `$true`、`$false` |
| `Compare_DiffMaxLines` | LOCAL | 可 | `200` | 差分のHTMLに表示する行数の上限。1資材・比較先あたりの削除行＋追加行で数え、超過時は「全文・参照情報」を案内。1以上の整数。レポート全体の行数制限はありません。 | `200` |
| `Compare_FileSets` | LOCAL | 可 | 空（比較IDなし） | 比較実行Windows上にあるFILEの比較元フォルダ。比較IDごとにパス文字列、または下表の `Path`・追加項目を持つ連想配列で指定。※6 | `@{ app='C:/source/shell/scripts' }` |
| `Compare_S3Sets` | LOCAL | 可 | 空（比較IDなし） | 比較IDごとに、S3の比較元ローカルフォルダや、S3に存在してほしいマーカーを指定。※6 | `@{ assets=@{ Markers=@('', 'logs/') } }` |
| `Compare_ArchiveFiles` | LOCAL | 可 | `@()` | 内部も比較するJAR・ZIPの配列。収集時にも参照。空配列はアーカイブ全体のハッシュのみ比較。 | 下表の `Type`・`Id`・`Path`・`UseReference` を持つ連想配列を `@(...)` に列挙 |
| `Compare_EclipseFolder` | LOCAL | 可 | 自動検索 | JAR内のクラスを逆コンパイルするEclipseのフォルダ。省略時は `PATH` の `eclipse.exe`、次に `%LOCALAPPDATA%/Programs/Eclipse` とその直下を検索し、1つに特定できた配置を使用。※3 | `'C:/tools/eclipse'` |
| `Compare_ReportOrder` | 対象環境 | 可 | `0` | Excelの環境列の順序。整数で指定し、小さい順。同値なら環境ID順。 | `10`、`20`、`30` |

| Compare_FileSets・Compare_S3Setsの指定方法 | 対象 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- | --- |
| 比較ID（連想配列のキー） | FILE・S3 | 不可 | — | 環境側の起点と対応付ける比較ID。値の中にIdを重複記載する必要はない。※6 | `'app'`、`'assets'` |
| `Path` | FILE・S3 | 条件付き可 | — | ローカルの比較元フォルダ。Git管理・コミット済みかに関係なく実ファイルを比較。S3でマーカーの存在だけを照合する場合は省略できる。パスだけなら文字列形式を使用可。※3 | `'../2_Git資材の取得/outputs/shell/scripts'`、`'C:/source/static'` |
| `Recursive` | FILE・S3 | 可 | `$true` | LOCALの比較元フォルダで再帰検索するか。このIDにだけ適用。対象環境は各 `Collect_FileRoots / Collect_S3Roots` で独立して指定。 | `$true`、`$false` |
| `Exclude` | FILE・S3 | 可 | `@()` | 配布しないGit側のファイルを相対パスで指定。FILEでは、末尾に `/` を付けるとそのフォルダ自体の有無を点検対象から外す。 | `@('draft.txt')`、FILEの `@('logs/')` |
| `PathMapping` | FILE・S3 | 可 | `@{}` | 環境IDごとに、Git側と配置後の相対パスを指定。元ファイルは共通の配布予定から自動で外れます。[設定例](#release-paths) | `@{ IT1=@{ 'settings-it1.conf'='settings.conf' } }` |
| `PathAliases` | FILE・S3 | 可 | `@{}` | Git側の実ファイル名を照合名に読み替える。対象環境側の設定と同じ書式。[設定例](#collection-path-rules) | `@{ 'lib/app-*.jar'='lib/app.jar' }` |
| `Markers` | S3 | 可 | `@()`（マーカーなし） | 期待する0byte・末尾 `/` オブジェクトをS3起点からの相対キーで指定。空文字は起点自体。LOCALの実ファイル収集を無効にしても照合する。 | `@()`、`@('', 'logs/')` |

| Compare_ArchiveFiles内の項目 | 省略可否 | デフォルト値 | 内容 | 設定値・例 |
| --- | --- | --- | --- | --- |
| `Type` | 不可 | — | 配置場所の種別。FILE・S3のいずれか。 | `'FILE'`、`'S3'` |
| `Id` | 不可 | — | FILE・S3の比較ID。環境間だけで比較する場合は、対象環境の起点に設定したIDを指定し、`UseReference=$false` にする。 | `'app'`、`'assets'` |
| `Path` | 不可 | — | アーカイブ本体の照合名。`/` 区切りの相対パスで `.jar`・`.zip` を指定。`PathAliases` を使う場合は右辺の名前を指定する。 | `'lib/app.jar'`、`'release.zip'` |
| `UseReference` | 可 | `$true` | Git正本と比較するか。Gitに比較元がないJAR等はfalseにして環境間で比較。アーカイブ本体と内部ファイルの両方に適用。 | `$true`、`$false` |

### 共通の記述ルール

#### ■ FILE・S3の設定例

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

#### ■ 設定表の補足

`Collect_Schemas=@('dbo')` のようにスキーマが1件なら、DMLは `@{ Table='CodeMaster' }` だけで全列を比較できます。除外列があるテーブルには `ExcludeColumns` を追加し、複数スキーマの場合は `Schema` も指定します。

設定例では既定値を省略し、二段階SSH等の追加設定をコメント例にまとめています。省略時の値は各設定表に記載しています。既存の `Id`・`SourcePath` を使った配列形式も読み込み可能です。既存configの `Collect_FileEnabled`・`Collect_S3Enabled` を併記した場合は、そのフラグを起点の有無より優先します。既存の `Common_Role` は、`Common_EnvironmentId` から決まる役割と一致する場合に読み込めます。

※1 **設定ファイル・環境ID**：`1_設定` の `.example.psd1` を同じ場所へ `LOCAL.psd1`・`CICD.psd1`・`IT1.psd1`・`IT2.psd1` としてコピーし、環境ごとに1ファイルを編集します。表の「対象環境」はCICD・IT1・IT2等の収集先です。環境IDはファイル名と一致させ、半角英字始まりの英数字・`_`・`-`を使用します。LOCALは比較元専用です。環境追加は同じ方式のconfigをコピーし、ファイル名・環境ID・接続先等を変更するとExcelにも環境列を追加します。対象環境は最大60環境です。

※2 **DB認証**：SQL認証は `Common_DBUser`・`Common_DBPassword` を両方指定し、統合認証は両方空文字にします。Linuxでの統合認証にはKerberos設定が必要です。DB認証情報は各環境のCommon_に一度だけ記載します。SSH認証はCollect_のSSH設定を使用します。実configはGit管理対象外で、Excelには認証情報を載せません。対象環境のconfigとLOCALのconfigを踏み台Windowsにコピーするため、LOCALに記載したDB接続先・認証情報・Git URLも配置されます。環境収集ではLOCALのDB・Gitには接続しません。

※3 **ローカルパスの起点**：`LocalDb_SqlGitRoot` と `Compare_FileSets / Compare_S3Sets` のパスはconfigのあるフォルダを起点とする相対パス、または絶対パスで指定します。SQLファイルのパスは `LocalDb_SqlGitRoot` 起点です。比較元はリポジトリごとに別のフォルダを指定できます。

※4 **全環境でそろえる収集対象**は `LOCAL.psd1` で指定します。

- **DDL** は収集対象のスキーマ（`Collect_Schemas`）をそろえます。`LocalDb_SqlFiles.DDL` を指定した場合は、そのSQLから生成した `ddl-targets.json` のテーブル一覧を各環境で使います。
- **DML** は登録済みデータを取得するテーブルと除外する列（`Collect_DmlTables`）をそろえます。
- **JAR・ZIP** は、内部まで比較する資材の指定（`Compare_ArchiveFiles`）をそろえます。

収集先のDB接続情報、FILE・S3を収集するかどうか、起点のパス、再帰検索の有無は、対象環境ごとの設定ファイルで指定します。収集用にコピーする `1_設定` には `LOCAL.psd1` と対象環境の設定ファイルを含めます。DDLのSQLを指定した場合は `1_設定/ddl-targets.json` も含めます。

※5 **収集範囲**：DDL・DMLは常に収集します。FILE・S3は各起点が設定されていれば収集し、空の `@{}` または省略した区分はExcelで点検対象外（グレー）にします。Windows収集はDBのみのため、両方空にします。空でない起点に誤ったパスを指定した場合は収集エラーにします。

※6 **比較IDの対応付け**：FILEは各環境の `Collect_FileRoots` とLOCALの `Compare_FileSets`、S3は各環境の `Collect_S3Roots` とLOCALの `Compare_S3Sets` のキーを使います。同じ資材の配置先を対応付けるときは、比較する設定間でキーをそろえます。比較IDは英小文字始まりの英小文字・数字・`_`で、同一区分内の重複は不可です。Excelの資材名は「比較ID＋起点からの相対パス」です。環境間だけで照合するIDは、対象環境の設定に記載します。

<a id="git"></a>

## 2_Git資材の取得（機能ID：Git）

### 機能説明

`Git_Sources` に指定したリポジトリを `2_Git資材の取得/outputs/<Folder>` に取得します。未取得ならcloneし、取得済みならfetch・ブランチ切り替え・pullを実行します。Commitが未指定・空・HEADならブランチ最新、ハッシュ指定ならそのブランチ内の指定コミットへ切り替えます。Git認証は既存のGit認証設定を使います。

同期時は、検証済み管理先のローカル変更・未追跡・Git無視ファイルを破棄します。異なるorigin・非Gitフォルダ・リンク・外部worktree・範囲外パスは拒否します。Folderは英数字始まりの英数字・`.`・`_`・`-`による一階層の名前です。取得記録名 `git-sync.json` は使用できません。

取得記録は `2_Git資材の取得/outputs/git-sync.json` に保存します。DB最新化・収集・比較はそれぞれの機能で実行します。シェル・Python・SQLでリポジトリが別でも指定できます。

#### ■ DDL比較対象テーブル一覧の生成

`LocalDb_SqlFiles.DDL` を指定した場合は、現在のGitコミットのSQLから「DDL比較対象テーブル一覧」を作ります。既存のGitリポジトリから一覧だけ作る場合は、そのフォルダを `LocalDb_SqlGitRoot` に指定し、`Git_Sources` を省略するか空配列にして実行します。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` を作成・編集し、次の項目を設定します。

   | 「1_設定」の参照先 | 設定する項目 |
   |---|---|
   | [共通設定（Common_）](#config-common) | `Common_EnvironmentId='LOCAL'`、`Common_Platform='Windows'` |
   | [Git資材の取得（Git_）](#config-git) | 取得する場合は `Git_Sources` 内の `Folder`・`Url`・`Branch`・`Commit` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | DDL比較対象テーブル一覧を作る場合は `LocalDb_SqlGitRoot` と `LocalDb_SqlFiles.DDL` |

2. `2_Git資材の取得/実行.cmd` をダブルクリックします。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `2_Git資材の取得/実行.cmd` → `2_Git資材の取得/scripts/Sync-GitSources.ps1` | LOCALのconfigを読み込み、Git同期処理を起動して取得記録を保存 |
| `2_Git資材の取得/scripts/GitSync.ps1` | 取得先を検証し、clone・fetch・pull・指定コミットへの切り替えを実行 |
| `6_共通処理/scripts/Common.ps1` | configの読み込みと共通入出力 |
| `6_共通処理/scripts/Paths.ps1` | 出力先の解決とGit取得記録の保存 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | `LocalDb_SqlFiles.DDL` のSQLからDDL比較対象テーブル一覧を生成 |

<a id="localdb"></a>

## 3_ローカルDB最新化（機能ID：LocalDb）

### 機能説明

取得済みのGitリポジトリにあるDDL・DMLを、ローカルの比較専用DBへ適用します。実行のたびに既存DBを削除・再作成し、DDL→DMLの順に、それぞれ設定したSQLファイルの順番で適用します。既存テーブル・データはすべて削除されます。DBを再作成するため、CREATE・INSERTを含むSQLを繰り返し実行できます。

#### ■ SQLの指定・適用順と実行条件

`LocalDb_SqlFiles.DDL`・`DML` は、ファイル名のワイルドカードに対応します。配列に記載した順で展開し、1つの指定に複数ファイルが一致した場合はファイル名の文字コード順（Ordinal）で適用します。たとえば `@('database/ddl/00_*.sql', 'database/ddl/10_*.sql')` なら、`00_*.sql` に一致する全ファイルを名前順に適用した後、`10_*.sql` を同様に適用します。連番は `01`・`02` のように桁をそろえてください。

使用できるワイルドカードは `*`（0文字以上）・`?`（1文字）で、`[]` は通常の文字として扱います。大文字小文字を区別し、指定フォルダ直下のファイル名だけを照合します。フォルダ名にはワイルドカードを使えず、指定は `.sql` で終わる必要があります。ファイル名をそのまま指定することもできます。一致0件や、複数の指定で同じSQLが重複した場合は、DBを再作成する前にエラーにします。

SQLはGitの確定コミットから読み、全SQLが読めることを確認してからDBを再作成します。接続先はローカルに限定し、システムDBは対象外です。適用するSQLには、空DBから構築できる一式を使用します。GOによるバッチ区切りに対応します。USE・SQLCMD指令・SQLCMD変数には対応しません。

#### ■ DB最新化記録と失敗時の扱い

DB最新化記録には、実際に適用したSQLファイルのパスが適用順に記録されます。

主な出力はSQL Server内の比較専用DBで、DB最新化記録は `3_ローカルDB最新化/outputs/db-update.json` に保存します。処理途中で失敗した場合、旧DBは自動復元されません。原因を修正して再実行すると、DB再作成からやり直します。ローカル収集が有効で、DB最新化記録の状態が処理中の場合や、現在のGitコミット・DB最新化の設定が記録と一致しない場合は、5の比較をエラーで停止します。DB最新化記録がない場合はローカルDBを未収集とし、収集済み環境同士の比較では3の実行は不要です。詳しい条件は[5の機能説明](#compare)に記載しています。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` を作成・編集し、次の項目を設定します。

   | 「1_設定」の参照先 | 設定する項目 |
   |---|---|
   | [共通設定（Common_）](#config-common) | `Common_DBServer`、`Common_DBName`、`Common_DBUser`、`Common_DBPassword`、必要に応じて `Common_DBTrustServerCertificate` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_SqlGitRoot`、`LocalDb_SqlFiles` 内の `DDL`・`DML` |
   | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_Collation`（照合順序を指定する場合） |

2. `3_ローカルDB最新化/実行.cmd` をダブルクリックします。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `3_ローカルDB最新化/実行.cmd` → `3_ローカルDB最新化/scripts/Update-LocalDb.ps1` | ローカル接続先を検証し、比較専用DBの再作成・DDL/DML適用・DB最新化記録の保存を実行 |
| `3_ローカルDB最新化/scripts/New-RebuildSql.ps1` | DB名・照合順序を検証し、DB再作成用SQLを生成 |
| `6_共通処理/scripts/SqlFiles.ps1` | Gitの確定コミットのファイル一覧からワイルドカードを展開し、SQLの適用順を確定 |
| `6_共通処理/scripts/Common.ps1` | configの読み込み、DB認証、sqlcmd実行 |
| `6_共通処理/scripts/Paths.ps1` | DB最新化記録の保存先の解決と記録の保存 |
| `6_共通処理/scripts/Git.ps1` | Gitの確定コミットから適用対象のSQLを読み込み |

<a id="collect"></a>

## 4_環境情報の収集（機能ID：Collect）

### 機能説明

対象環境のDDL・DMLと、設定で対象にしたFILE・S3を収集します。DDL・DMLは常に収集し、FILEは `Collect_FileRoots`、S3は `Collect_S3Roots` に起点がある場合だけ収集します。両方空ならDBのみです。収集結果は `4_環境情報の収集/outputs/<環境ID>/` に、WindowsではZIP、Linuxではtar.gz形式で、それぞれ1ファイルにまとめて出力します。

#### ■ 収集する資材と内容

| 区分 | 対象 | 収集内容 |
|---|---|---|
| DB(DDL) | 指定スキーマ | スキーマ名 |
| DB(DDL) | テーブル | 列・型・NULL可否・既定値・計算列、主キー・一意制約・CHECK制約・外部キー制約、インデックス等の構造化定義。外部キーは参照先スキーマ・テーブル、列の対応と順序、更新・削除時の動作、有効・信頼状態も含む |
| DB(DDL) | シーケンス | 型・開始値・増分・最小値・最大値・循環・キャッシュ設定。シーケンスごとに独立した資材として収集 |
| DB(DML) | 指定テーブル | `Collect_DmlTables.ExcludeColumns` で除外した列を除く全登録行。行順に依存せず、重複行の件数も比較 |
| FILE・S3 | 指定起点配下のファイル・オブジェクト | 相対パス・内容のSHA-256と、FILEの最終更新日時またはS3の `LastModified`。拡張子が `sh,json,py,txt,conf,env` のものは本文も保持。指定アーカイブ以外のバイナリはハッシュで比較 |
| FILE | Linuxの収集起点配下のフォルダ | 空フォルダを含むフォルダの相対パス。Gitの配布予定または同じ比較IDの収集先Linux間で有無を照合 |
| FILE・S3 | `Compare_ArchiveFiles` で指定したJAR・ZIP | 内部比較用にアーカイブ本体のバイト列も保持。Linuxでは展開せず、比較実行Windowsで内部を読み取る |
| S3 | 0byte・末尾 `/` オブジェクト | 実在するオブジェクトの相対パス・ハッシュ・`LastModified`。通常ファイルとは別に存在を比較 |

テーブル作成・定義変更日時は参考情報として記録し、定義ハッシュには含めません。シーケンス現在値等の実行状態も定義比較から除きます。FILE・S3の拡張子は大文字小文字を区別せず、改行コード・BOM・空白も内容として扱います。

DDLの主キーインデックス名が `PK__テーブル名__自動生成ID` の形式で、末尾のIDが16進数の場合は、収集時に末尾の `__自動生成ID` を除いて `PK__テーブル名` として出力・ハッシュ計算します。テーブル名に含まれる `__` は保持します。PK以外のインデックスや、この形式に当てはまらない名前は変更しません。この変更を比較へ反映するには、比較する各環境を更新した収集ツールで再収集してください。

DMLのSQL NULLは引用符なしの `null`、文字列のnullは `"null"` として出力し、別の値として比較します。空文字・空白だけの文字列・前後の空白も保持します。sqlcmdの出力行の前後に付く空白を除去する処理は、16進数で転送する明細の外側にだけ適用し、JSON内の値には適用しません。

#### ■ DDLの対象テーブルの決め方

DDLのテーブル比較対象は、`LocalDb_SqlFiles.DDL` に指定したSQLの `CREATE TABLE` から自動抽出します。DB最新化と同じ指定を使うため、比較対象のSQLを別途指定する必要はありません。選んだテーブルのインデックス・外部キー制約も含みます。スキーマ名とシーケンスは引き続き `Collect_Schemas` の範囲を収集し、DMLは `Collect_DmlTables` の指定を使用します。DDLのSQLを省略・空配列にした設定では、従来どおり指定スキーマの全テーブルを収集します。

DDL比較対象テーブル一覧は `2_Git資材の取得/実行.cmd` でGitの確定コミットから抽出し、`1_設定/ddl-targets.json` に保存します。JSONにはテーブルのスキーマ名・名前、抽出元SQLファイルとコミット、設定・内容の整合性確認用ハッシュを記録します。各環境はコピー済みの一覧を使って対象テーブルを決めます。設定や対象テーブルの一覧を変更したら、2で更新し、`1_設定` をコピーして再収集します。収集結果の対象一覧と比較時の対象一覧が異なる場合はエラーにします。

抽出は直接記載した `CREATE TABLE` に対応し、コメント・文字列中の記述と一時テーブルを除外します。スキーマ省略時は `dbo` とし、`Collect_Schemas` にないスキーマはエラーにします。角括弧・二重引用符付きの名前も扱います。動的SQLやストアドプロシージャ内のテーブル作成には対応しません。ファイル一致0件、重複指定、抽出テーブル0件はエラーにします。

#### ■ 収集結果ファイルの中身

収集結果のZIP／tar.gzには `snapshot.txt` が1つ入っています。先頭の `---` で囲ったJSONフロントマターに、環境ID（`Environment`）、収集日時（`CollectedUTC`）と次の情報を記録します。

- `PlanId` は「1_設定」の※4でそろえた収集対象と、`Compare_FileSets`・`Compare_S3Sets` のLOCAL側の比較IDから計算したハッシュです。収集時と比較時に同じ指定を使ったかを確認します。
- `Scopes` は、その環境で実際に収集した区分です。たとえばCICDでDBだけ収集した場合は `ddl`・`data` です。

続く `V|2` の行以降に、資材名・ハッシュ・本文チャンク・入力情報・FILE／S3の日時を記録します。先頭が `V|2` の旧形式の収集結果は、新しい収集ツールで取り直してください。SQL本文・名前はUTF-16LE、ファイル本文は元バイト列です。比較時に本文・チャンク番号・DML件数も検査します。

指定したJAR・ZIPは本体を収集結果に含めるため、収集結果の容量と転送時間が増えます。Linuxにjar・unzipコマンドを追加する必要はありません。

#### ■ 収集に使う設定ファイル

収集時は `1_設定` にある2つの設定ファイルを使います。`LOCAL.psd1` で、各環境でそろえるDDL・DMLの対象と、内部まで比較するJAR・ZIPを指定します。`<環境ID>.psd1` で、その環境のDB・SSHの接続先と、FILE・S3の比較IDごとの収集起点を指定します。

対象環境の設定ファイルが1つなら環境IDを自動選択し、複数ある場合は起動時に入力します。

#### ■ Linuxへの接続と認証

SSH接続・ログインはツール付属のTTLで行います。1段目は `Collect_SshHost`、2段目は `Collect_SecondSshHost` で指定し、2段目が省略・空文字なら1段目で収集します。設定したSSH接続先へのログイン後に収集を開始します。S3の認証・プロファイルは、収集先LinuxのAWS CLI標準設定（環境変数・設定ファイル・IAMロール等）を使用します。

SSHのユーザー名・パスワードは `Collect_SshUser / Collect_SshPassword` と `Collect_SecondSshUser / Collect_SecondSshPassword` を使用します。パスワード未設定時はTera TermやLinuxのSSHで認証します。公開鍵・ワンタイムパスワード等を使う場合もパスワード欄を空にし、必要な認証操作を行ってください。DB認証は `Common_DBUser / Common_DBPassword`、AWS認証は最終接続先Linuxに設定済みのものを使用します。

二段階SSHでは、1段目LinuxにOpenSSHクライアントが必要です。2段目のホスト鍵は1段目Linuxのknown_hostsへ登録済みであることが必要です。SSH認証情報はWindowsの生成マクロで使用し、Linuxへの収集用アーカイブやExcelには含めません。

#### ■ LinuxからWindowsへの結果受信

1段・二段階SSHとも、結果の受信はTera Termの自動ログ保存を使います。認証とLinuxの起動確認が終わった後、収集資材の送信前にバイナリログを開くため、結果の出力がすぐ始まっても受信できます。認証中の画面や既存のスクロール履歴はログに含めません。

結果データはBase64の500文字単位で送り、マクロによる行ごとの切り出し・書き込みを行いません。Windows側の `ResultDecoder.cs` がログを固定サイズのバッファで読み、復元とSHA-256の計算を同時に行います。アーカイブ全体を一括してメモリへ読み込む処理もありません。

アーカイブのハッシュを受け取った時点でTera Termを非同期モードに切り替えます。結果を自動ログに保存している間は、マクロの受信バッファが埋まっても通信が止まりません。踏み台Windowsの実行画面では、この区間を `Receiving collection result from Linux...` と表示します。

ログを閉じた後に、ハッシュ、今回の実行ID・環境ID、Linuxの削除完了と収集完了の通知を照合します。すべて一致した場合だけtar.gzを確定し、受信ログを削除します。途中で切れたログや異常終了のログからは結果を確定しません。1段目の中継Linuxにファイルを置く必要はありません。

#### ■ Linuxへの転送と後片付け

##### ▸ 転送するファイルと送り方

踏み台Windowsで次のファイルを `payload.tar.gz` にまとめ、Tera Termマクロで収集先Linuxの `/tmp/asset-integrity-check/` に送ります。送り方はSSHの段数によって変わります。

- **SSHが1段の場合**は、踏み台Windowsから収集先Linuxに直接接続し、SCPで `payload.tar.gz` を送ります。
- **二段階SSHの場合**は、中継サーバ上で `ssh` を起動し、収集先Linuxに接続します。Tera TermのSCPの宛先は1段目の中継サーバです。中継サーバにファイルを置かずに転送するため、踏み台Windowsから2段目に接続した端末へBase64の文字列を1行ずつ送ります。収集先Linuxで `payload.b64` として受け取り、`payload.tar.gz` に戻します。

収集先Linuxでは、アーカイブのSHA-256を照合し、同フォルダの `payload/` に展開して実行します。SQL結果・取得ファイル・生成アーカイブは `work/` に置きます。

| 転送する内容 | アーカイブ内のファイル |
|---|---|
| DB・FILE・S3の収集用SH | `scripts/linux/collect-linux.sh`・`collect-files.sh`・`collect-s3.sh` |
| 対象スキーマ・テーブル・除外列を反映したDDL・DML収集SQL | `scripts/common/ddl.sql`・`data.sql` |
| DB接続先・ユーザー名・パスワード、FILE/S3起点、AWSプロファイルなどの実行設定 | `config/<環境ID>.env` |
| レポートに記録する環境・DB・収集起点などの入力情報 | `scripts/common/input.records` |
| 転送ファイルと収集条件の整合性確認情報 | `checksums.txt`・`package.id`・`plan.id` |

##### ▸ 一時ファイルの削除と確認

マクロは `linux-session.sh` を端末経由で送り、収集先Linuxから1行ずつ受信確認を待ちます。受信したサイズ・SHA-256・シェル構文を検証してからメモリ上で起動し、一時フォルダ作成と監視を開始します。起動処理の受信や検証に失敗した場合は、端末に `MC_LAUNCH_ABORT` または `MC_BOOT_ABORT` と理由を表示します。

起動用のスクリプト・実行情報・収集資材の送信データは、非対話の受信処理が読み込むため、Bashのコマンド履歴には入りません。SSH接続・ログイン確認・受信処理を開始するコマンドは、対話シェルの履歴設定に従います。

正常終了・収集エラー・中断時には収集プロセスを停止し、`/tmp/asset-integrity-check/` 自体を削除します。SSH切断や終了処理の強制停止時は監視プロセスが後片付けし、実行時間の上限は1時間です。Linuxの `/proc` と `nohup` を使用します。

Linux側の削除確認を受信するまで、Windows側では収集結果を確定せず、SUCCESSも表示しません。削除失敗・確認できない切断時はエラーにし、`/tmp/asset-integrity-check/` の残存確認を案内します。確認できない場合はLinuxへ再接続し、フォルダが残っていないことを確認してから作業を終えてください。既に同名のフォルダがある場合は、別の実行との競合や誤削除を防ぐため収集を開始しません。

サーバ停止や監視プロセスも含む強制終了では、後片付け処理が実行されないため自動削除を保証できません。この場合も残存確認・削除が必要です。Windowsに確定した収集結果のZIP／tar.gzは比較用に `outputs/<環境ID>/` へ保持します。Windows側の `.partial` は比較に使用しません。

#### ■ 比較起点の対応付け

FILE・S3の資材は **比較ID＋起点からの相対パス** で照合します。同じ資材を照合したい環境には、同じ比較IDで収集起点を設定します。ローカル資材も照合する場合は、`Compare_FileSets`・`Compare_S3Sets` に同じ比較IDで起点を設定します。

| 種別・Id | ローカルの起点 | IT1の起点 | 同じ比較名になる例 |
|---|---|---|---|
| FILE、app | C:/source/shell/scripts | /opt/product/bin | app/start.sh |
| S3、assets | C:/source/static | s3://it1-bucket/release/static/ | assets/css/main.css |

S3の `release/static` がGitに存在する必要はありません。起点配下の階層が異なる場合だけ別の比較IDと起点を指定します。各階層を1つずつ設定する必要はありません。

各環境では、その環境の `Collect_FileRoots`・`Collect_S3Roots` に設定した起点を収集します。たとえば `logs` というFILEの比較IDをIT1とIT2だけに設定すれば、その2環境で照合します。IT1にだけ設定すれば、IT1の収集内容がExcelに載り、起点を設定していない環境の欄は `（点検対象外）` になります。両方の環境で同じ比較IDを収集し、片方にだけファイルがある場合は `（なし）` として不一致になります。

S3の起点は末尾に `/` を付けます。収集範囲内に実在する0byte・末尾 `/` のオブジェクトは、一覧と必要に応じた `head-object` で存在を確認し、マーカーとして記録します。比較時に存在を期待するマーカーは、LOCALの `Compare_S3Sets.<比較ID>.Markers` で指定します。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` と `1_設定/<環境ID>.psd1` を作成・編集し、次の項目を設定します。

   | 設定ファイル | 「1_設定」の参照先 | 設定する項目 |
   |---|---|---|
   | `LOCAL.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_Schemas`、`Collect_DmlTables.Table`。`Schema`・`ExcludeColumns` は必要な場合だけ指定 |
   | `LOCAL.psd1` | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_SqlGitRoot`、`LocalDb_SqlFiles.DDL`（DDL対象テーブルの抽出元） |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ArchiveFiles`（内部も比較するJAR・ZIPのType・Id・Path。指定変更後は各環境で再収集） |
   | `<環境ID>.psd1` | [共通設定（Common_）](#config-common) | `Common_EnvironmentId`、`Common_Platform`、DB接続先・認証の `Common_DBServer`・`Common_DBName`・`Common_DBUser`・`Common_DBPassword`、必要に応じて `Common_DBTrustServerCertificate` |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_FileRoots`、`Collect_S3Roots` の起点（対象外は `@{}`） |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SshHost`（Linuxでは必須）。`Collect_TeraTermPath` は標準以外の配置の場合だけ指定 |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SshUser`・`Collect_SshPassword`（SSH認証）。`Collect_SshPort`・`Collect_SshPrompt` は既定値を変える場合だけ指定 |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_SecondSshHost`・`Collect_SecondSshUser`・`Collect_SecondSshPassword`（二段階SSHの場合）。ポート・プロンプトは既定値を変える場合だけ指定 |

2. `LocalDb_SqlFiles.DDL` を指定している場合は、比較実行Windowsで `2_Git資材の取得/実行.cmd` を実行し、`1_設定/ddl-targets.json` を作成します。

3. 対象環境の踏み台WindowsへRDPで入り、次の3フォルダを同じ親フォルダ配下にコピーします。Linux用も置き先は踏み台Windowsです。`1_設定` にはLOCALと対象環境のconfig、DDLのSQLを指定した場合は `ddl-targets.json` を含め、各 `scripts` 配下をすべてコピーします。LOCALに記載したDB接続先・認証情報・Git URLもそのまま配置されますが、環境収集でLOCALから参照するのはDDL・DMLの対象、JAR・ZIPの指定と `PlanId` の計算に使うLOCAL側の比較IDです。LOCALのDB・Gitには接続しません。`4_環境情報の収集/outputs` にある過去の収集結果はコピー対象外です。

   ```text
   配置先の任意フォルダ/
   ├─ 1_設定/
   │  ├─ LOCAL.psd1
   │  ├─ <環境ID>.psd1
   │  └─ ddl-targets.json（DDLのSQL指定時）
   ├─ 4_環境情報の収集/
   │  ├─ 実行.cmd
   │  └─ scripts/
   └─ 6_共通処理/
      └─ scripts/
   ```

4. `4_環境情報の収集/実行.cmd` をダブルクリックします。環境IDの入力を求められた場合は、対象configの `Common_EnvironmentId` の値を入力します。Linuxの場合はTera Termが起動し、設定に従ってログインします。ホスト鍵の確認や未設定の認証情報の入力が求められた場合は、Tera Termで操作してください。接続後の資材転送・収集・結果ファイルの取得・Linux一時フォルダの削除は自動です。

   LinuxのDB収集で `sqlcmd` が失敗した場合は、Tera Termに出た `Sqlcmd:` または `Msg` の詳細を確認します。`MC_ERROR` の `collecting ddl` はDDL、`collecting data` はDMLの収集中であることを示します。

   Tera Termの `Collecting data table 3/10...` は、`Collect_DmlTables` に記載した順で3番目のテーブルを読み始めたことを示します。全テーブルを読み終えるとSQL結果の書き出し、その後に対象のFILE・S3の収集、圧縮、Windowsへの送信の開始を表示します。

   S3収集では、比較IDごとに一覧の取得、対象件数、一括ダウンロードの開始、処理中のオブジェクト番号とサイズ、収集後の一覧の再確認を表示します。一括ダウンロードには、比較IDごとの対象ファイルの合計サイズに見合うLinuxの一時領域が必要です。取得したファイルは、SHA-256などの収集明細を記録した後に削除します。

   DDL・DMLの収集SQLは、XMLの参照などに必要な `QUOTED_IDENTIFIER` を収集時の接続内で有効にします。

5. SUCCESSが表示され、**踏み台Windows上**の `4_環境情報の収集/outputs/<環境ID>/` に今回の収集アーカイブ（ZIP／tar.gz）が出力されたことを確認します。再実行すると日時付きで別ファイルが増えます。`.partial` は未確定のファイルのため、比較に使用しません。

6. 今回使用するアーカイブ1つを、**比較実行Windows上**の `4_環境情報の収集/outputs/<環境ID>/` へコピーします。比較側のこのフォルダには1環境につき1つだけ配置し、以前のアーカイブは必要に応じて別の場所へ保管します。複数あると5はエラーになります。配置後は[5_比較レポート作成](#compare)を実行します。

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
| `4_環境情報の収集/scripts/5_共通処理/linux-bootstrap.sh` | メモリ上で起動し、`linux-session.sh` を受信・検証して実行 |
| `4_環境情報の収集/scripts/5_共通処理/linux-session.sh` | `/tmp/asset-integrity-check/` 内で転送待ち・展開・収集を管理。終了処理と独立した監視プロセスで収集プロセスを停止し、一時フォルダを削除 |
| `4_環境情報の収集/scripts/5_共通処理/collect-linux.sh` | Linuxで収集結果を作成し、踏み台Windowsへ送信。作業ファイルは管理された一時フォルダのwork配下に作成 |
| `4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1`・`ResultDecoder.cs` | 受信ログのストリーム復元・ハッシュと完了通知の検査・結果ファイルの確定。正常終了時に受信用の一時ファイルを削除。旧Base64ファイルの復元にも対応 |

<a id="compare"></a>

## 5_比較レポート作成（機能ID：Compare）

### 機能説明

ローカル資材と各環境の収集結果ファイルを比較し、`5_比較レポート作成/outputs/<実行日時>/` に保存します。フォルダ名は比較実行Windowsの実行開始時刻を `yyyyMMdd-HHmmss-fff` で表します（例 `20261205-143000-125`）。同名のフォルダがある場合は末尾に連番を付けます。

`comparison.xlsm` と `diff.html` を同じ実行日時フォルダに保存します。比較に使った各環境の明細は `snapshots/<環境ID>_snapshot.txt` に保存します。ローカル資材を使用した回は `snapshots/LOCAL_snapshot.txt` も保存します。

#### ■ 比較に使う収集データ

比較時点でLOCALの実ファイルを収集します。比較専用DBは、DB最新化記録の状態が成功の場合に収集します。Git管理・コミット済みかでファイルを除外しません。Git管理下ならブランチ・HEADを参考情報として記録します。DB最新化SQLは確定コミットを使用し、DB最新化記録との整合性を確認します。

ローカル資材を比較に含める場合、`5_比較レポート作成/実行.cmd` の実行時に、照合に先立ってローカル資材を収集し、`LOCAL_snapshot.txt` にまとめます。各環境の `snapshot.txt` と同じく、先頭にJSONフロントマターを置き、その後に資材の明細を記録します。ローカル側は `Environment` を `LOCAL` とし、DB最新化日時・適用SQL一覧・Git取得記録も、取得できたものを同じJSONに保存します。書き込みが完了してから比較処理が読み取ります。

収集結果のZIP／tar.gzは、比較実行Windows上の `4_環境情報の収集/outputs` から読みます。DB収集SQLの生成は6の共通処理を使用します。

DDLの対象をSQLファイルで指定した場合は、2で生成済みの「DDL比較対象テーブル一覧」を使用します。ローカルDBも比較する場合は、一覧の抽出元コミットとDBの最新化コミットを照合します。一致しない場合は、`2_Git資材の取得/実行.cmd` で一覧を更新してください。

ローカル収集を有効にした場合、FILE・S3の比較元は `Compare_FileSets / Compare_S3Sets` で指定したフォルダの実ファイルです。`2_Git資材の取得/outputs` 配下を指定すれば、そのGit資材を読みます。DB比較元は3で最新化したローカルDBです。

#### ■ 比較の前提とローカルDBの扱い

比較には、IT1とIT2、またはローカル資材とIT1のように、通常は収集元が2つ以上必要です。1環境でDB・FILE・S3を収集した場合も、その環境を1つの収集元として数えます。LOCALで存在を指定したS3マーカーは、収集範囲に含む環境が1つあれば照合できます。`Compare_CollectLocal=$true` の場合は、比較のたびにローカル資材を収集します。

`db-update.json` には、DBに適用したGitコミットと最新化設定のハッシュを記録しています。ローカルDBも収集する場合は、`LocalDb_SqlGitRoot` に指定したリポジトリの現在のHEADと、`LOCAL.psd1` の最新化設定から計算したハッシュを使い、記録と照合します。

| 条件 | ローカルDB・比較の扱い | 実行前の確認 |
|---|---|---|
| `Compare_CollectLocal=$false` | IT1・IT2等の収集済み環境同士で比較 | 3の実行は不要。比較する環境のアーカイブを配置 |
| ローカル収集が有効で、DB最新化記録がない | ローカルDBは未収集。FILE・S3は設定に従って収集 | ローカルDBも比較する場合は3を実行 |
| ローカル収集が有効で、DB最新化が成功し、記録が現在のHEAD・最新化設定と一致 | ローカルDBも収集して比較 | DB最新化時のコミット・設定を確認 |
| ローカル収集が有効で、DB最新化記録の状態が成功以外、または記録が現在のHEAD・最新化設定と不一致 | 比較をエラーで停止 | 原因を修正し、3を再実行 |

3の再実行が必要になる設定は、DB接続先・DB名・ユーザー名・照合順序・SQL資材のGitルート・適用SQL一覧など、DB最新化記録との整合性を確認する項目です。列順を変えるだけで3をやり直す必要はありません。

#### ■ レポートの内容

| シート | 内容 |
|---|---|
| 比較結果 | 上部にレポートの読み方と判定別の件数を表示します。一覧は「区分」「資材名」「判定」「比較状況」に続き、環境ごとの「ハッシュ・状態」と「資材日時」を横に並べます。差分は該当する環境の「差分を開く」で確認できます。 |
| 比較に使ったデータ | Excelの作成日時、リポジトリごとの用途・ブランチ・コミット・DB最新化日時、各環境の収集日時・範囲を表示します。FILE・S3の起点は、比較IDごとに各環境とGitを横に並べた表で確認できます。「判定・状態の見方」には、判定の色、各状態を比較に使うか、日時や資材名の読み方を記載します。 |

「比較結果」の一覧にはフィルターが設定され、出力直後は全行が表示されます。「判定」は「一致」「不一致」「比較不可」の3つから絞り込めます。「区分」や環境ごとの「ハッシュ・状態」などでも絞り込めます。スクロールしても一覧の見出しと先頭の4列は表示されます。シート上部の「判定・状態の見方を開く」で凡例に移動し、凡例の「比較結果へ戻る」で一覧に戻れます。

Gitのリポジトリ名は `origin` のURLから取得し、URLでエンコードされた日本語は表示時にデコードします。`origin` がない場合はリポジトリのフォルダ名を使います。比較に使ったブランチやコミットが異なる場合は行を分けます。起点の対応表では、Git側はリポジトリ内の相対パス、各環境は収集した起点を記載します。比較IDを設定していない欄は「設定なし」と表示します。

##### ▸ ハッシュと日時の表示

ローカル収集を行った場合、またはS3マーカーの期待値を設定している場合は、`Compare_ReportOrder` 順の環境列の前に `LOCAL` を表示します。ローカル収集では、DBは比較専用DBから取得した定義・登録済みデータ、FILE・S3は `Compare_FileSets`・`Compare_S3Sets` で指定したローカルフォルダにある実ファイルを使います。

「ハッシュ・状態」欄にはSHA-256の先頭12桁を表示します。全64桁は「比較結果」の右端に環境ごとにまとめ、初期状態では折りたたんでいます。列見出しの上にある「＋」を押すと展開できます。並べ替え時は、折りたたんだハッシュも資材と同じ行で移動します。判定には全64桁を使うため、表示上の先頭12桁が同じ場合も、実際のハッシュが異なれば不一致になります。

「資材日時」には、DB(DDL)のテーブルの作成日時を各SQL Serverの時刻で、FILEの最終更新日時とS3の `LastModified` をJSTで表示します。JAR・ZIPは本体の日時を表示します。資材の情報はあるものの日時の記録がない場合は「未取得」、フォルダやJAR・ZIP内部のファイルなど、日時を表示しない欄は「—」です。日時は確認用で、判定には資材の内容や有無を使います。FILE・S3の日時が必要な環境は、更新した収集ツールで再収集してください。

##### ▸ 比較基準と判定表示

「判定」欄は一致が緑、不一致が赤、比較不可が黄です。「比較状況」欄には、行ごとに比較した収集元、比較基準、または比較不可の理由を表示します。ローカル側がその行の比較対象に含まれる場合は、ローカルを基準にします。それ以外の行では、その資材を比較できる収集済み環境のうち、Excelで最も左の環境を基準にします。

- **対象外** は、収集対象外の区分、起点を設定していない比較ID、環境の除外キーで除外した資材、または `Recursive=false` で対象範囲より下位にある資材です。その環境の欄はグレーで表示し、比較から除外します。
- **未収集** は、結果ファイルがない環境や、今回収集していないローカル区分です。比較から除外します。
- **比較元なし** は、アーカイブの `UseReference=false` を指定した行のLOCAL欄に表示します。収集済み環境同士で比較します。
- **なし** は、起点を収集済みで、その資材が存在しない状態です。比較対象の片方にだけ資材があれば不一致です。
- **あり** は、収集先にフォルダがあることを示します。LOCAL欄では、Gitの配布予定に含まれるフォルダに表示します。
- **あり（設定）** は、LOCALの設定で存在を期待するS3マーカーです。収集範囲内の環境にマーカーがなければ不一致になります。
- **ハッシュ値** は、ファイルの中身やDBの定義・登録データなどから算出したSHA-256です。
- **比較不可** は、その行の比較対象が2つ未満の場合や対象アーカイブが全収集元にない場合です。

差分のある資材の本文は、該当する環境の「差分を開く」から確認できます。

##### ▸ Linuxのフォルダの有無

各環境の `Collect_FileRoots` に設定した起点の配下で、フォルダの相対パスを照合します。同じ比較IDのGit側を再帰検索で収集した場合は、`Exclude` と `PathMapping` を反映した配布ファイルの親フォルダを、その環境の配布予定として扱います。たとえば配布予定にない空の `cache/` がIT1とIT2の両方にあれば、Excelの `app/cache/` はLOCAL「なし」、IT1・IT2「あり」で不一致になります。

運用上作成するフォルダは、`Compare_FileSets` の `Exclude` に `logs/` のように指定できます。指定したフォルダ自体の行を除外し、配下のファイルとサブフォルダは引き続き照合します。各パスは比較IDの起点からの相対パスです。

Git側の比較IDを収集していない場合や、Git側の起点が `Recursive=$false` の場合は、収集済みのLinux環境間でフォルダの有無を比較します。その場合、ExcelのLOCAL欄は「対象外」と表示します。収集先の起点が `Recursive=$false` の場合は、起点直下のフォルダまでを比較します。

フォルダを記録していない過去の収集結果は、フォルダの有無を `未収集` として扱います。フォルダの有無も比較する場合は、新しい収集ツールで対象のLinux環境を再収集してください。

#### ■ 設定変更後の再収集

収集時と比較時で `PlanId` が異なる場合はエラーにします。`PlanId` に含まれる指定を変更した場合は、更新後の設定で各環境を収集し直してください。各環境の `Collect_FileRoots`・`Collect_S3Roots` で比較ID、`PathAliases`、除外キーを変更した場合は、その環境を収集し直してください。`UseReference`・LOCALの `Exclude`・`PathMapping`・`PathAliases`・`Markers` だけの変更では、対象環境の収集結果を再利用できます。

収集結果に記録されたDBの接続先・DB名、FILEの起点、S3のバケット・プレフィックスが、比較時の環境設定と異なる場合は、コマンドウィンドウに対象環境、設定項目、収集時と現在の値を表示します。比較は配置済みの収集結果で続けます。現在の接続先や起点を点検する場合は、その環境を再収集してください。

<a id="release-paths"></a>

#### ■ 環境別の配置パス

Git側の `config/` から、共通の `logging.conf` と環境別の設定ファイルを配布する例です。IT1・IT2はそれぞれの設定ファイルを `settings.conf` として配置し、IT2は `ops.conf` も同じ名前で配置します。`draft.txt` は配布対象から除外します。

```powershell
Compare_FileSets = @{
    app = @{
        Path = '../2_Git資材の取得/outputs/app/config'
        Exclude = @('draft.txt', 'logs/')
        PathMapping = @{
            IT1 = @{ 'settings-it1.conf' = 'settings.conf' }
            IT2 = @{ 'settings-it2.conf' = 'settings.conf'; 'ops.conf' = 'ops.conf' }
        }
    }
}
```

- `PathMapping` の左辺はGit側の `Path` から、右辺は各環境の `Collect_FileRoots` または `Collect_S3Roots` にある同じ比較IDの起点からの相対パスです。`/` 区切りでファイル名まで記載し、環境IDとパスは大文字・小文字まで合わせます。元のパスで配布する環境には、左右に同じパスを指定します。
- 比較実行Windowsの `1_設定` に、`PathMapping` で指定した各環境のconfigを配置してください。対応する環境設定が見つからない場合は、比較IDと環境IDを表示して、Excelの作成前にエラーで停止します。環境設定があり、収集結果ファイルがない環境は「未収集」として扱います。
- `PathMapping` の元ファイルは全環境共通の配布予定から外れ、指定した各環境の配置先と照合します。Git側に同じ配置パスの共通ファイルがある場合は、その環境の `PathMapping` を優先します。`Exclude` は配布しないGit側のファイルに指定します。収集先に配布予定のないファイルがあれば不一致です。
- Git側の `Recursive=$false` でも、`PathMapping` に明示したサブフォルダの元ファイルを使用します。配置後のパスは対象環境の収集範囲に含めてください。元ファイルが見つからない場合や同じ環境の配置先が重複する場合はエラーになります。
- 「比較結果」では配置先を環境ごとの行に分け、「比較に使ったデータ」の「環境別の配置パス」に元のパスと配置後のパスを表示します。ローカル資材を収集しない回では、その行は「比較不可」です。
- FILEの配置先の親フォルダも、各環境の配布予定に含めます。たとえばIT1専用の配置先に同名の空フォルダがIT2にもあれば、Gitの配布予定との比較ではIT2の不一致として表示します。
- 既存の設定は `Rename` を `PathMapping` に変更し、元ファイルを `Exclude` から削除してください。

`Compare_S3Sets` でも同じ設定を使えます。JAR・ZIPの内部まで照合する場合は、`Compare_ArchiveFiles.Path` に配置後の相対パスを指定し、`UseReference=$true` にします。内容の置換やテンプレート展開を伴う資材は、加工後のファイルを比較元として用意します。

<a id="collection-path-rules"></a>

#### ■ 照合名の読み替えと、環境ごとの収集除外

`PathAliases` は、同じ比較IDの中で、環境ごとに異なる実ファイル名を共通の照合名にそろえます。左辺と右辺は起点からの相対パスです。左辺のファイル名部分には `*` を使用でき、`/` をまたがず、大文字・小文字を区別します。同じ環境で複数のファイルが同じ照合名になる場合は、該当する実ファイル名を表示して停止します。レポートの「比較に使ったデータ」で、照合名と実ファイル名を確認できます。

```powershell
# IT1.psd1 の FILE 設定
Collect_FileRoots = @{
    app  = @{ Path='/opt/app'; PathAliases=@{ 'lib/app-*.jar'='lib/app.jar' }; ExcludeFiles=@('draft.txt'); ExcludeFolders=@('jobs') }
    jobs = '/opt/app/jobs'
}

# IT2.psd1 の FILE 設定
Collect_FileRoots = @{
    app  = @{ Path='/srv/app'; PathAliases=@{ 'lib/service-*.jar'='lib/app.jar' }; ExcludeFiles=@('draft.txt'); ExcludeFolders=@('batch-jobs') }
    jobs = '/srv/app/batch-jobs'
}

# LOCAL.psd1 のアーカイブ設定。環境間だけで内部を比較する例
Compare_ArchiveFiles = @(
    @{ Type='FILE'; Id='app'; Path='lib/app.jar'; UseReference=$false }
)
```

この例では、`app` の収集からジョブの配置フォルダを外し、同じ `jobs` の比較IDでフォルダの中身を照合します。環境側の除外はその起点にだけ適用し、レポートではその環境の該当範囲を「対象外」と表示します。除外キーはワイルドカードを使わず、フォルダ名やプレフィックスだけで配下全体を指定できます。S3では `ExcludeObjects` と `ExcludePrefixes` を使います。LOCALの `Exclude` に `'logs/'` と指定する場合は、引き続きフォルダ自体の有無だけを対象外にします。

`PathMapping` と併用する場合は、左辺をGit側の実ファイルの相対パス、右辺を対象環境での照合名で指定します。Git側のファイル名も読み替える場合は、LOCALの `Compare_FileSets` または `Compare_S3Sets` に `PathAliases` を指定します。

#### ■ S3マーカーの欠落を設定だけで点検する

```powershell
# LOCAL.psd1
Compare_CollectLocal = $false
Compare_S3Sets = @{ assets=@{ Markers=@('', 'logs/') } }
```

環境側の `Collect_S3Roots.assets` が `s3://example-it1/assets/` なら、`''` は `assets/` 自体、`'logs/'` は `assets/logs/` を指します。レポートではLOCALに「あり（設定）」と表示し、収集範囲内でマーカーが見つからなかった環境に「なし」と表示します。収集済みの全環境で欠落していても「不一致」になります。

#### ■ 環境・起点ごとの再帰検索

各環境configの `Collect_FileRoots / Collect_S3Roots` の値に `Path` と `Recursive` を指定します。同じIDでも、IT1はfalse・IT2はtrueのように別々に設定できます。省略時と、`app='/opt/app'` のような文字列形式は再帰検索します。LOCALの比較元は `Compare_FileSets / Compare_S3Sets` 内の `Recursive` で独立して指定します。

FILEで `Recursive=$false` を指定すると、Linuxでは起点直下のファイルとフォルダを、ローカル側では起点直下のファイルを収集します。

S3の通常ファイルは `aws s3 cp --recursive` で比較IDごとに一括ダウンロードします。`Recursive=$false` の場合は `--exclude '*/*'` を付けます。AWS CLIは配下全体を列挙し、ダウンロードは直下のファイルに絞ります。`ExcludeObjects` と `ExcludePrefixes` は引き続き適用します。S3キーがLinux上でファイルとフォルダの両方に当たるなど、一括取得で安全に展開できない起点は `get-object --if-match` で個別取得します。

収集前後の照合用一覧は、`Recursive=$false` の場合に `--delimiter /` を付けて直下に絞ります。起点自身のマーカーは一覧から、直下の末尾 `/` オブジェクトは `head-object` で確認します。権限エラーは収集エラーになります。一括取得ではダウンロードしたファイルの有無とサイズを照合し、前後の一覧でキー・ETag・サイズ・更新日時が変わった場合は収集をエラーにします。

`Recursive=false` の起点には、「比較に使ったデータ」の起点の対応表で「直下のみ」と表示します。対象環境の `Recursive` を変更した場合は、その環境だけ再収集してください。LOCALだけの変更は次回比較時のローカル収集に反映します。

#### ■ JAR・ZIPの内部比較

`LOCAL.psd1` の `Compare_ArchiveFiles` に指定したJAR・ZIPは、本体のハッシュに加えて内部ファイルごとのハッシュを比較します。資材名は `app/lib/app.jar!/conf/app.json` のように表示し、FILE・S3の区分と既存の環境列を使用します。内部ファイルの追加・削除も不一致です。`sh,json,py,txt,conf,env` の本文は差分詳細へ表示します。

##### ▸ JAR内のクラスの逆コンパイル

JAR内で差分がある `.class` は、比較実行WindowsのEclipseに入っている Enhanced Class Decompiler 同梱のCFRをコマンドラインで実行し、Javaコードに復元します。差分を表示するHTMLから比較基準側と比較先側それぞれのJavaコードの全文を開けます。[Enhanced Class Decompiler](https://ecd-plugin.github.io/)

比較実行WindowsのEclipseに Enhanced Class Decompiler のCFRを入れ、必要に応じて `Compare_EclipseFolder` を設定します。CLIは `eclipse.ini` の `-vm`、`JAVA_HOME`、`PATH` の順で利用できる `java.exe` を探します。CFRを実行できない場合は、差分詳細に原因を表示します。一致判定には `.class` のSHA-256を使い、復元したコードが同じでもハッシュが違えば不一致です。収集済みのJARを使うため、CFRの導入や設定変更後はレポートを作り直すだけで反映できます。

##### ▸ 比較元の指定と判定

Gitに比較元がないJARには `UseReference=$false`、GitのZIPを正本にする場合は `$true` を指定します。比較対象が2つ未満の場合や対象アーカイブが全収集元にない場合は、「判定」欄に「比較不可」、「比較状況」欄に理由を表示します。差分がなく、比較不可のアーカイブがある場合は終了コード2です。`UseReference=$true` の場合、収集済みのGit側に資材がなく環境側にあれば、Git側を「なし」として不一致にします。

アーカイブ本体のハッシュは圧縮情報・タイムスタンプ等でも変わります。本体の行が不一致で内部の各行が一致する場合は、内部ファイルの内容は同じです。空ディレクトリは内部比較から除外し、内部にさらにJAR・ZIPがある場合は、そのファイルのハッシュまでを比較します。再帰的な展開はしません。

### 実行手順

1. [1_設定](#settings)の説明に従って `1_設定/LOCAL.psd1` と比較する各環境の `1_設定/<環境ID>.psd1` を作成・編集し、次の項目を設定します。ローカルDBも比較する場合は、上の条件表に従って3の成功記録・コミット・設定を確認します。

   | 設定ファイル | 「1_設定」の参照先 | 設定する項目 |
   |---|---|---|
   | `LOCAL.psd1` | [共通設定（Common_）](#config-common) | `Common_EnvironmentId='LOCAL'`、`Common_Platform='Windows'` |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_FileSets`、`Compare_S3Sets` の比較ID・パス。環境別の配置先は `PathMapping`、配布しないGit側のファイルや有無を点検しないFILEのフォルダは `Exclude` で指定。必要に応じて `Markers`、`Compare_CollectLocal`、`Compare_DiffMaxLines` を指定 |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ArchiveFiles`（JAR・ZIPの内部も比較する場合。対象追加・パス変更後は各環境で再収集） |
   | `LOCAL.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_EclipseFolder`（JAR内のクラスを逆コンパイルするEclipseを指定する場合） |
   | `LOCAL.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_Schemas`、`Collect_DmlTables`（各環境の収集時と同じ内容） |
   | `LOCAL.psd1` | [共通設定（Common_）](#config-common) | ローカルDBも比較する場合に `Common_DBServer`、`Common_DBName`、`Common_DBUser`、`Common_DBPassword`、必要に応じて `Common_DBTrustServerCertificate` |
   | `LOCAL.psd1` | [ローカルDB最新化（LocalDb_）](#config-localdb) | `LocalDb_SqlGitRoot`、`LocalDb_SqlFiles.DDL`（DDL比較対象の抽出元。各環境と同じ生成済み一覧を使用）、`LocalDb_SqlFiles.DML`、`LocalDb_Collation`（ローカルDBも比較する場合は、3章のDB最新化時の設定を維持） |
   | `<環境ID>.psd1` | [共通設定（Common_）](#config-common) | `Common_EnvironmentId`、`Common_Platform`（収集時と同じ内容） |
   | `<環境ID>.psd1` | [環境情報の収集（Collect_）](#config-collect) | `Collect_FileRoots`、`Collect_S3Roots` の起点（対象外は `@{}`）（収集時と同じ内容） |
   | `<環境ID>.psd1` | [比較レポート作成（Compare_）](#config-compare) | `Compare_ReportOrder`（列順を指定する場合） |

2. 踏み台Windowsで作成した収集アーカイブのZIP／tar.gzを展開せず、比較実行Windows上の `4_環境情報の収集/outputs/<環境ID>/` に配置します。各環境で今回使用する結果を1つだけ残し、過去分は別の場所に保管します。複数あるとエラーになり、最新の1つが自動選択されることはありません。未収集の環境は空で構いません。

3. `5_比較レポート作成/実行.cmd` をダブルクリックします。コマンドウィンドウに `HTML report:` と `Excel report:` に続いて各ファイルの保存先が表示されます。続く判定表示に応じて確認してください。

   | コマンドウィンドウの表示 | 終了コード | 確認すること |
   |---|---|---|
   | `MATCH` | 0 | 比較できた資材は一致しています。「比較結果」で判定を確認します。 |
   | `DIFFERENT` | 1 | 「比較結果」で不一致の資材を探し、該当する環境の「差分を開く」で内容を確認します。 |
   | `UNCOMPARABLE` | 2 | 比較不可のアーカイブがあります。「比較結果」の「比較状況」欄で理由を確認します。 |
   | エラーメッセージ | 2 | 今回のレポートを確定する前に停止します。収集結果ファイルの重複、収集時と比較時の設定の不一致、DB最新化記録など、表示された原因を確認します。 |

   メッセージの表示後はキー入力待ちになります。

### 統合HTMLの閲覧

`5_比較レポート作成/outputs/<実行日時>/diff.html` をブラウザーで開きます。右上のタブで次の画面を切り替えます。

| タブ | 確認できる内容 |
|---|---|
| 比較結果 | 資材ごとの判定、比較状況、各環境のハッシュ・状態と資材日時を表示します。資材名・区分・判定で絞り込めます。 |
| 差分詳細 | 変更箇所、比較基準側と比較先側の本文、原本への案内を表示します。 |
| 比較に使ったデータ | Git資材、各環境の収集日時と収集範囲、FILE・S3の起点、環境別の配置パス、判定・状態の見方を表示します。 |

最初に「比較結果」を表示します。環境欄の「差分を開く」を選ぶと「差分詳細」の該当箇所へ移動します。右上の「比較結果」に戻ると、そのブラウザーで開いている間の絞り込み条件とスクロール位置を引き継ぎます。

#### ■ Excelから開く場合

`comparison.xlsm` と `diff.html` を同じフォルダに置きます。マクロの実行が許可されているWindows版Excelでは、環境欄の「差分を開く」からMicrosoft Edgeで「差分詳細」の該当箇所を開けます。

### 差分詳細の確認

#### ■ HTMLに表示する差分

差分のHTMLには、ハッシュ比較で不一致となった比較基準側と比較先側の変更箇所を並べます。片側にしかない資材やS3マーカーの有無も確認できます。

比較基準と比較先の本文を、各行の行番号とともに左右に並べます。同じ変更ブロックで削除行と追加行が同数の場合は、対応する行の変更文字を強調します。変更が大きい場合は、行頭・行末の共通部分を残して変更範囲をまとめて強調します。最初は変更行だけが表示されます。「前後2行を表示」で各変更の前後の一致行を最大2行ずつ、「全文を表示」ですべての一致行を同じ表の中に展開します。選択中のボタンをもう一度押すと、変更行だけの表示に戻ります。

差分表をスクロールしている間は、ファイル名・比較環境・表示切り替えボタン・列見出しが上部に残ります。

#### ■ 資材ごとの比較形式

DDLは構造化定義を整形したJSON、DMLは列名を復元し登録行を文字列順に整列したJSONで比較します。DMLの重複行は保持します。差分と全文には同じ行番号を表示します。FILE・S3のテキスト本文は元のバイト列もHTML内に収録します。

#### ■ 差分の表示上限

削除行と追加行の合計が `Compare_DiffMaxLines`（未指定は200行）を超える場合は、変更行の表示を省略し「全文・参照情報」へ案内します。この設定値は1以上の整数で指定でき、2,000行の固定上限やレポート全体の行数制限はありません。本文が1MiB超、総行数が20,000行超、変更行が200文字超、差分計算量が上限を超えた場合も理由を表示します。

改行コード・BOM等だけが異なる場合は、その違いを案内します。ハッシュのみを収集したバイナリ等は、HTMLに表示されたパスとハッシュを手掛かりに原本を確認します。

#### ■ 差分一覧と全文・参照情報

「差分詳細」の左側にある「差分一覧」では、資材名・比較先環境・区分・差分の種類で絞り込めます。「内容変更」は両側にある資材のハッシュが異なる場合、「片側のみ」はどちらか一方にだけ資材がある場合です。開いた差分は一覧で強調表示されます。

同じ資材の環境別の差分は資材名の下にまとめます。JAR・ZIPは本体と内部ファイルの差分を同じグループで確認できます。画面が狭い場合は、差分一覧が本文の上に表示されます。

変更行を表示できない場合は、差分表の「全文・参照情報を表示」から、比較基準と比較先の本文や案内を確認できます。テキスト本文の左端には行番号を表示します。本文が表示上限を超えた場合や、文字コードを判別できない場合は「元のデータを保存」から取得できます。ブラウザーで閲覧するレポートは `diff.html` 単体で共有できます。

### モジュール構成

| 入口・モジュール（ツール最上位からの相対パス） | 役割 |
|---|---|
| `5_比較レポート作成/実行.cmd` → `5_比較レポート作成/scripts/Run-Comparison.ps1` | 環境の収集結果ファイルを探し、比較処理を起動 |
| `5_比較レポート作成/scripts/Collect-LocalInputs.ps1` | ローカルDB・比較元フォルダを収集し、Git情報とGit取得記録・DB最新化記録を確認 |
| `5_比較レポート作成/scripts/Compare-Results.ps1` | 出力先をロックしてから必要に応じてローカル資材を収集。比較後、Excel・統合HTML・収集データを実行日時フォルダへ保存 |
| `5_比較レポート作成/scripts/1_共通処理/FolderAssets.ps1` | 比較元フォルダから相対パス・ハッシュ・指定テキストの本文を取得 |
| `5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1` | ZIP／tar.gzの読み込み、本文の復元・ハッシュ・件数の検証、比較用データの組み立て |
| `5_比較レポート作成/scripts/1_共通処理/ArchiveAssets.ps1` | 指定JAR・ZIPをメモリ上で読み取り、内部ファイルのハッシュ・対象テキスト本文を比較用データへ追加 |
| `5_比較レポート作成/scripts/1_共通処理/AssetPolicies.ps1` | 環境・起点ごとの再帰設定を収集結果から読み取り、対象範囲外の資材を比較から除外。設定変更後の未再収集も検出 |
| `5_比較レポート作成/scripts/1_共通処理/AssetReleaseRules.ps1` | 共通の配布予定から除外するGit資材と、環境別に読み替える資材を比較用に整理 |
| `5_比較レポート作成/scripts/1_共通処理/InputInformation.ps1` | Git資材・各環境の収集データ・起点の対応を整形し、資材日時を取得 |
| `5_比較レポート作成/scripts/1_共通処理/Write-ExcelReport.ps1` | 2シートの比較レポートにフィルター、差分リンク、リンクを処理するマクロを組み込む |
| `5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1` | 変更資材の本文を整形し、表示上限を適用して差分と参照資料を作成 |
| `5_比較レポート作成/scripts/1_共通処理/Write-HtmlReport.ps1` | 比較結果・差分・比較に使ったデータを `diff.html` にまとめ、Excel用の差分リンクIDを返す |
| `5_比較レポート作成/scripts/1_共通処理/DifferenceReport.html` | 3つのタブ、絞り込み、差分一覧、本文の展開と保存に使用するHTMLひな形 |
| `5_比較レポート作成/scripts/1_共通処理/JavaClassDetails.ps1` | 差分のあるJAR内のクラスを取り出し、Eclipseプラグイン同梱のCFRをCLIから実行してJavaコードの参照用テキストを作成 |
| `5_比較レポート作成/scripts/2_Excelひな形/ReportTemplate.xlsx` | Excel出力に使用するシート・書式のひな形 |
| `5_比較レポート作成/scripts/2_Excelひな形/vbaProject.bin`・`ThisWorkbook.vba` | ブックに組み込むVBAとそのソース。差分リンクのIDと現在のブックの位置からHTMLを開く |
| `6_共通処理/scripts/Common.ps1` | configの読み込み、DB認証、sqlcmd実行、ハッシュ計算 |
| `6_共通処理/scripts/Paths.ps1` | 収集結果・出力先の解決、環境一覧とGit取得記録・DB最新化記録の読み込み |
| `6_共通処理/scripts/Git.ps1` | Gitのコミット情報取得とDB最新化記録との整合性確認に使用 |
| `6_共通処理/scripts/DdlTableSelection.ps1` | Git資材の取得で作成した対象一覧を読み、設定やローカルDBの最新化コミットと照合 |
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
| `7_開発・検証/scripts/1_テスト/ddl-selection.ps1` | Git資材の取得での対象一覧の生成、生成済み一覧の収集・比較での利用、DMLとの独立性、古い一覧の拒否を検証 |
| `7_開発・検証/scripts/1_テスト/config-simplification.ps1` | 簡易書式と既存書式の比較条件・SQLの一致、役割・DML・SSHの省略値、起点による収集判定、再帰設定・マーカー、誤記・認証・環境名の検査を検証 |
| `7_開発・検証/scripts/1_テスト/asset-release-rules.ps1` | FILE・S3の `Exclude`・`PathMapping`、FILEのフォルダの有無、環境別の判定と資材日時、JAR・ZIP内部の照合、収集先変更時の案内と環境configの検証 |
| `7_開発・検証/scripts/1_テスト/difference-details.ps1` | 差分計算・変更資材の選別・表示上限・参照リンク・数値精度・出力の後片付けに加え、Excelの案内・判定件数・凡例とシート間リンクを検証 |
| `7_開発・検証/scripts/1_テスト/linux-cleanup.sh` | テスト出力先に隔離してLinuxの正常終了・収集失敗・転送失敗・切断・強制終了・削除失敗時の後片付けを検証。run.ps1でも実際の収集処理との接続に使用 |
| `7_開発・検証/scripts/1_テスト/ssh-login.ps1` | 1段・二段階SSHの設定、ログイン処理の生成、認証情報の引用符・転送資材への混入防止を検証 |
| `7_開発・検証/scripts/1_テスト/archives.ps1` | GitのZIP・比較元なしJARの内部比較、CFRとExcelの参照リンク、変更・追加・欠落、LinuxのFILE/S3収集、破損・不正パス・比較不可の検出を検証。CFRの検証に使うEclipseは `-EclipseFolder` で指定可 |
| `7_開発・検証/scripts/1_テスト/recursion.ps1`・`mock-s3-recursion.sh` | 環境・起点ごとの再帰設定、FILE/S3直下収集、S3の一括取得・マーカー・収集中の一覧変更、権限エラー、対象外表示、再収集の必要性を検証 |
| `7_開発・検証/scripts/1_テスト/asset-selection.ps1` | FILE・S3の照合名、実ファイル名の表示、環境別の除外、照合名の重複、設定だけで指定したS3マーカーの欠落を検証 |
| `7_開発・検証/scripts/1_テスト/fixtures.ps1` | 模擬DBデータ・テストconfigの生成と、検証用のExcel読み込み補助 |
| `7_開発・検証/scripts/2_開発ツール/build-report-template.mjs` | Excelひな形の生成と、比較レポートの検証・プレビュー画像出力 |
| `7_開発・検証/scripts/2_開発ツール/run-spreadsheet-check.py` | Excel検証ツールをWindowsで実行するための互換処理 |

### 実行手順

テスト結果は `7_開発・検証/outputs` に保存します。

#### ■ Windowsで実行するテスト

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
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/asset-release-rules.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/asset-release-rules.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/ssh-login.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/ssh-login.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/archives.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/archives.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/recursion.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/recursion.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/asset-selection.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/asset-selection.ps1'
```

#### ■ 結果ファイル受信の検証

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/result-transfer.ps1'
```

正常受信、160・500文字の行と復元バッファの境界、破損・途中切れ・実行ID不一致・削除失敗、既存ファイルの保護、1段・二段階SSHのマクロ生成を検証します。`-BenchmarkMiB 32` を追加すると、32MiBのローカル受信ログを復元して所要時間を測定します。この測定にはTera Term本体やSSH回線の時間は含みません。

#### ■ DBエクスポートの検証

NULL・空白を含むDMLの保存・読み込み・ハッシュ判定・差分表示を検証します。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/db-export.ps1'
```

ローカルSQL Serverでも検証する場合は `-Server 'lpc:localhost'` を追加します。Windows認証でtempdbへ接続し、一意のテスト表をトランザクション内で作成して、各クエリ終了時にロールバックします。自動生成PKのIDを変えたDDLのハッシュ一致と、sqlcmdを通したDMLのNULL・空白保持を確認します。

#### ■ Linuxで実行するテスト

Linuxの後片付けの検証は、Bashで次を実行します。本番の `/tmp/asset-integrity-check/` には触れず、指定したテスト出力先内に同名のフォルダを作成して検証します。

```bash
bash '7_開発・検証/scripts/1_テスト/linux-cleanup.sh' '4_環境情報の収集/scripts/5_共通処理/linux-session.sh' "7_開発・検証/outputs/linux-cleanup-$(date +%Y%m%d-%H%M%S)"
```

#### ■ 主な検証項目

模擬SQL/AWS・ローカルGitでDB再作成の繰り返しと失敗検知、3フォルダのコピーでの収集、Windows/Linuxでの設定に応じた収集、本文・ハッシュ・マーカー・破損検出、比較・Excelと統合HTMLの出力、Git取得・変更破棄の範囲制限を検証します。外部キー・シーケンスの定義差分とシーケンスの欠落、4のscriptsがない状態での環境間比較、ローカルDB・Git資材を含む比較、共通SQL生成の一致、資材日時の環境別表示も確認します。Excel本体・Python・jqの追加はレポートの生成に不要です。

## 動作条件・対応範囲

### 実行環境と権限

実行場所と使用する機能に応じて、次のコマンドや権限を用意します。

| 実行場所・機能 | 必要なもの |
| --- | --- |
| Windows | PowerShell 5.1以上。DBの最新化や収集に `sqlcmd`、Git資材の取得・DB最新化・Git情報の取得にGitを使います。 |
| 比較レポート・差分の閲覧 | 統合HTMLはブラウザーで開きます。Windows版Excelの「差分を開く」から統合HTMLに移動する場合は、マクロ実行の許可とMicrosoft Edgeが必要です。 |
| 踏み台WindowsからLinuxへの転送 | `tar.exe` とTera Term 5が必要です。 |
| 収集先Linux | Bash 4以上、GNU coreutils・findutils、`iconv`、`tar`、`gzip`、`base64`、`nohup`、`sqlcmd` が必要です。実行ユーザーは `/proc` から自身のプロセス情報を読み取れる必要があります。 |
| S3の収集 | 収集先Linuxで `awk` とAWS CLIを使います。AWS CLIは `aws s3api list-objects-v2`、`aws s3 cp`、必要に応じて `aws s3api head-object`・`get-object` を実行します。List/Get権限と、暗号化されている場合は必要な復号権限を用意します。 |
| SQL Server | SQL Server 2016以上が対象です。収集にはDBの `VIEW DEFINITION` と対象テーブルの `SELECT`、LOCALのDB最新化にはDBの削除・作成とSQL適用の権限も必要です。 |

### 点検対象と収集時点

DB・FILE・S3は、区分ごとに次の資材を収集・比較します。

| 区分 | 点検対象 | 対象外・エラーになるもの |
| --- | --- | --- |
| DB | 通常の行ストアテーブル、インデックス、シーケンス | メモリ最適化テーブル、テンポラルテーブル、FileTable、特殊インデックス、パーティションなどはエラーです。 |
| FILE | 指定起点配下の通常ファイルとフォルダの有無 | 収集起点の欠落、リンク、特殊ファイルはエラーです。 |
| S3 | 現在のオブジェクトと、0byteでキーの末尾が `/` のマーカー | 過去バージョンやACLなどは比較対象外です。 |

比較結果には、各環境でDB・FILE・S3をそれぞれ収集した時点の状態が反映されます。比較する環境のリリースをそろえ、対象資材の更新を止めてから収集してください。DBは `SERIALIZABLE` で読み取るため、更新が待機する場合があります。

### 収集結果と内部比較のファイル形式

収集結果の読み込みと、指定したJAR・ZIPの内部比較では、形式と容量の上限を確認します。

| 対象 | 形式・上限 | エラーになるもの |
| --- | --- | --- |
| 環境の収集結果ファイル | ZIP／tar.gz内に `snapshot.txt` を1ファイル格納します。`snapshot.txt` の上限は512MiBで、内部比較のために収集したJAR・ZIPの本体もこの容量に含まれます。 | 余分なメンバー、リンク、不正な本文、512MiBを超える `snapshot.txt` |
| 内部比較するJAR・ZIP | 通常のZIP形式が対象です。アーカイブごとに50,000エントリ、内部の1ファイルにつき128MiB、展開したファイルの合計で512MiBまでです。 | 不正な相対パス、重複名、リンク、特殊エントリ、暗号化や未対応の圧縮方式などで読み込めないアーカイブ |

収集結果には指定したデータやファイル本文が含まれます。業務の保管・持ち出しルールに従ってください。

### 実機での検証範囲

開発時は模擬SQL・AWSとローカルGitを使って動作を確認しています。実SQL Serverのtempdbでも、自動生成PK名の正規化とDDLハッシュの一致、NULL・空白を含むDMLの収集・読み込み・差分表示を確認しています。業務DBの権限・規模、実AWS CLIでの権限や大量ページング、Linux実機、Tera Termでの対話操作やSCPは実機での確認が残っています。

関連する製品の仕様は公式資料で確認できます。[sqlcmd](https://learn.microsoft.com/en-us/sql/tools/sqlcmd/sqlcmd-utility)、[sys.objects](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-objects-transact-sql)、[S3の一括コピー](https://docs.aws.amazon.com/cli/latest/reference/s3/cp.html)、[Tera Term起動引数](https://teratermproject.github.io/manual/5/en/commandline/teraterm.html)

<a id="dependency-diagrams"></a>

## 詳細な依存関係図

矢印のラベルは「呼び出す」「読み込む」「生成する」等の関係を表します。サブグラフに機能フォルダ名がある場合、その中の `scripts`・`outputs` はその機能フォルダを起点とします。それ以外はツール最上位からの相対パスです。設定の実ファイル、outputs内のファイル、一時資材は作業時に作成されます。外部コマンド・DB・Git・S3は、ツールに含むファイルとは区別しています。

### Git資材の取得・ローカルDB最新化のファイル依存

Git取得とDB最新化は別の起動処理です。Git取得後にDB最新化を自動起動しません。SQLの参照先は `LocalDb_SqlGitRoot`、FILE/S3比較元は比較IDごとのパスで指定するため、取得済みの別リポジトリも使用できます。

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
    GLIB -->|指定パスを読む| SQL_SRC["LocalDb_SqlGitRoot 配下のDDL/DML.sql<br/>2のoutputs または既存Git"]
    G_REPO -->|その場所を設定した場合| SQL_SRC
    D_MAIN -->|Common.ps1経由で実行| SQL_BIN["比較実行Windowsのsqlcmd"]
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
    C_WIN -->|Common_DBServer・Common_DBNameへ接続| C_DB[("対象環境のSQL Server")]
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
        PACK["outputs/環境ID/linux-transfer-GUID/<br/>payload.tar.gz・生成マクロ・finalize.ps1"]
        TT["Tera Term / ttermpro.exe"]
        PART["outputs/IT1/<br/>IT1-20261204-153500-123.tar.gz.receive.log.partial<br/>自動ログのファイル名例"]
        FINAL["scripts/5_共通処理/Finalize-Result.ps1<br/>ResultDecoder.cs"]
        ARCHIVE["outputs/IT1/<br/>IT1-20261204-153500-123.tar.gz<br/>ファイル名は例"]
        LB -->|ひな形を読む| TTL
        LB -->|SSH設定からログイン処理を生成| AUTH
        LB -->|メモリ実行用に組み込む| SESSION
        LB -->|SQL・設定・shをまとめる| PACK
        LB -->|マクロ付きで起動| TT
        PACK -->|生成マクロ・転送資材| TT
        TT -->|受信データを自動ログへ保存| PART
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
    S3 -->|AWS CLIで一覧取得と一括ダウンロード| REM_S3[("Collect_S3RootsのS3")]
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

#### ■ 比較レポートの生成

`Run-Comparison.ps1` が4のoutputsから収集結果を探します。`Compare-Results.ps1` が出力先をロックしてから、ローカル収集・比較・Excel出力を行います。`Collect-LocalInputs.ps1` は `6_共通処理/scripts/DB/DbSnapshot.ps1` でDB収集SQLを生成します。FILE/S3比較元のGit資材、Git取得記録、DB最新化記録は設定した場所から読みます。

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
        P_TEMPLATE["scripts/2_Excelひな形/<br/>ReportTemplate.xlsx・vbaProject.bin"]
        P_DETAILS["scripts/1_共通処理/DifferenceDetails.ps1"]
        P_HTML["scripts/1_共通処理/Write-HtmlReport.ps1"]
        P_DETAIL_FILES["outputs/実行日時/diff.html<br/>比較結果・差分詳細・比較に使ったデータ"]
        P_BASE["outputs/実行日時/snapshots/<br/>LOCAL_snapshot.txt（メタ情報・明細）"]
        P_SNAPSHOT["outputs/実行日時/snapshots/<br/>環境ID_snapshot.txt"]
        P_XLSM["outputs/実行日時/comparison.xlsm<br/>比較結果・比較に使ったデータ"]
        P_CMD -->|起動| P_RUN
        P_COMPARE -->|出力先ロック取得後にローカル資材を収集| P_LOCAL
        P_RUN -->|比較を呼出| P_COMPARE
        P_LOCAL -->|ファイル収集・ハッシュ| P_FOLDER
        P_LOCAL -->|保存| P_BASE
        P_COMPARE -->|ローカル結果を読む| P_BASE
        P_COMPARE -->|アーカイブ・本文・ハッシュを検査| P_READER
        P_COMPARE -->|収集データを保存| P_SNAPSHOT
        P_COMPARE -->|JAR・ZIP内のファイルを読み取る| P_ARCHIVE
        P_COMPARE -->|環境ごとの対象範囲を確認| P_POLICIES
        P_COMPARE -->|入力情報を整形| P_INFO
        P_COMPARE -->|差分と参照資料を作成| P_DETAILS
        P_DETAILS -->|差分と本文を渡す| P_HTML
        P_COMPARE -->|比較結果と入力情報を渡す| P_HTML
        P_HTML -->|保存| P_DETAIL_FILES
        P_HTML -->|HTML内の差分IDを渡す| P_WRITER
        P_COMPARE -->|Excel作成| P_WRITER
        P_WRITER -->|ひな形とVBAを読む| P_TEMPLATE
        P_WRITER -->|出力| P_XLSM
    end
    P_RUN -->|収集結果ファイルを探す| P_RETURN["4_環境情報の収集/outputs/環境ID/<br/>ZIP・tar.gzを各環境1つ"]
    P_READER -->|読み取る| P_RETURN
    P_LOCAL -->|DB収集SQL生成を共用| P_SQLGEN["6_共通処理/scripts/<br/>DB/DbSnapshot.ps1"]
    P_LOCAL -->|DB最新化記録・Git取得記録を読む| P_STATE["2_Git資材の取得/outputs/git-sync.json<br/>3_ローカルDB最新化/outputs/db-update.json"]
    P_FOLDER -->|実ファイルを読む| P_SOURCE["Compare_FileSets / Compare_S3Sets<br/>比較IDごとのパスで指定したローカルフォルダ"]
    P_LOCAL -->|Git情報・更新元の整合性確認| P_GITLIB["6_共通処理/scripts/Git.ps1<br/>およびgitコマンド"]
    P_LOCAL -->|参照DBのDDL/DMLを読む| P_LDB[("LOCAL SQL Server")]
    P_RUN -->|設定を読む| P_CFG["1_設定/LOCAL.psd1"]
    P_COMPARE -->|環境名・列順・範囲を読む| P_TARGETCFG["1_設定/各環境.psd1"]
```

#### ■ 統合HTMLの生成

比較結果、差分と参照資料、比較に使ったデータを同じHTMLに収録する流れを示します。

```mermaid
flowchart LR
    E_MAIN["5_比較レポート作成/scripts/<br/>Compare-Results.ps1"]
    E_DIFF["scripts/1_共通処理/<br/>DifferenceDetails.ps1"]
    E_INPUT["検証済みの収集データ<br/>DDL・DML・FILE・S3の本文"]
    E_HTML["scripts/1_共通処理/<br/>Write-HtmlReport.ps1"]
    E_FILES["outputs/実行日時/diff.html<br/>比較結果・差分詳細・比較に使ったデータ"]
    E_WRITER["scripts/1_共通処理/<br/>Write-ExcelReport.ps1"]
    E_EXCEL["comparison.xlsm<br/>比較結果シートの差分リンク"]
    E_MAIN -->|実行.cmdから自動実行| E_DIFF
    E_INPUT -->|変更資材の本文を読む| E_DIFF
    E_DIFF -->|差分と本文を渡す| E_HTML
    E_MAIN -->|比較結果と入力情報を渡す| E_HTML
    E_HTML -->|統合HTMLを出力| E_FILES
    E_HTML -->|HTML内の差分IDを渡す| E_WRITER
    E_WRITER -->|シート・リンク・VBAを出力| E_EXCEL
    E_EXCEL -.->|Edgeで該当箇所を開く| E_FILES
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
    T_BUILD -->|検証時に読み込み・画像出力| T_REPORT["生成済みcomparison.xlsm<br/>プレビューは7のoutputsへ"]
    T_CHECK -->|開発用Pythonで実行| T_TOOLS["外部のExcel書式・計算・印刷設定用スクリプト"]
```

`README.md` は操作・構成・この依存図をまとめた説明書です。`.gitignore` は各outputs、実config等をGit管理から除外する設定です。PowerShell・シェルからは直接読み込まず、Gitが参照します。
