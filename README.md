# 資材整合性チェック

## 概要

Gitから取得したローカル資材と、各環境のリリース資材を比較します。対象はSQL ServerのDDL・登録済みデータ、RHELのファイル、S3オブジェクトです。SHA-256で照合し、Excelへ出力します。ローカルDBは、GitのDDL・DMLを適用する比較専用DBです。

| 環境の設定例 | DB(DDL) | DB(DML) | FILE | S3 |
|---|---|---|---|---|
| LOCAL（ローカルWindows） | 比較元の専用DB | 比較元の専用DB | 比較元フォルダ | 比較元フォルダ・マーカー指定 |
| CICD（Windows） | 収集 | 収集 | 対象外 | 対象外 |
| IT1・IT2（RHEL） | 収集 | 収集 | 収集 | 収集 |

Gitへ接続するのはローカルだけです。対象環境では、それぞれの担当者が踏み台へ入り、CMDをダブルクリックして収集します。返却はWindowsがZIP、RHELがtar.gzの1ファイルです。点検名の入力や、点検ごとの収集用ZIP作成はありません。

## 全体構成

機能フォルダを最上位に置いています。機能フォルダ直下のCMDから起動し、プログラムは `scripts`、生成物は同じ機能の `outputs` に置きます。`outputs` は実行時に自動作成し、Git管理から除外します。

```text
資材整合性チェック/
├─ README.md
├─ .gitignore
├─ 1_設定/
│  ├─ LOCAL.example.psd1
│  ├─ CICD.example.psd1
│  ├─ IT1.example.psd1
│  └─ IT2.example.psd1
├─ 2_Git資材の取得/
│  ├─ 実行.cmd
│  ├─ scripts/
│  │  ├─ Sync-GitSources.ps1
│  │  └─ GitSync.ps1
│  └─ outputs/
│     ├─ database/                     ← Git_SourcesのFolderで指定
│     ├─ shell/
│     ├─ python/
│     └─ git-sync.json                 ← 再実行・レポート用の取得記録
├─ 3_ローカルDB最新化/
│  ├─ 実行.cmd
│  ├─ scripts/
│  │  ├─ Update-LocalDb.ps1
│  │  └─ New-RebuildSql.ps1
│  └─ outputs/
│     └─ db-update.json                ← 再実行・レポート用の最新化記録
├─ 4_環境情報の収集/
│  ├─ 実行.cmd
│  ├─ scripts/
│  │  ├─ Collect.ps1
│  │  ├─ 3_FILE/
│  │  │  └─ collect-files.sh
│  │  ├─ 4_S3/
│  │  │  └─ collect-s3.sh
│  │  └─ 5_共通処理/
│  │     ├─ CollectionCommon.ps1
│  │     ├─ LinuxBridge.ps1
│  │     ├─ collect-linux.sh
│  │     ├─ collect-linux.ttl
│  │     └─ Finalize-Result.ps1
│  └─ outputs/
│     ├─ CICD/
│     │  └─ CICD-日時.zip
│     ├─ IT1/
│     │  └─ IT1-日時.tar.gz
│     └─ IT2/
│        └─ IT2-日時.tar.gz
├─ 5_比較レポート作成/
│  ├─ 実行.cmd
│  ├─ scripts/
│  │  ├─ Run-Comparison.ps1
│  │  ├─ Collect-LocalInputs.ps1
│  │  ├─ Compare-Results.ps1
│  │  ├─ Expand-Contents.ps1
│  │  ├─ 1_共通処理/
│  │  │  ├─ FolderAssets.ps1
│  │  │  ├─ SnapshotReader.ps1
│  │  │  ├─ InputInformation.ps1
│  │  │  ├─ Write-ExcelReport.ps1
│  │  │  └─ ReportCommon.ps1
│  │  └─ 2_Excelひな形/
│  │     └─ ReportTemplate.xlsx
│  └─ outputs/
│     ├─ comparison.xlsx
│     └─ 1_ローカル資材の収集結果/
│        ├─ baseline.txt
│        ├─ baseline.sha256
│        ├─ baseline.json
│        └─ sources.json
├─ 6_共通処理/
│  └─ scripts/
│     ├─ Common.ps1
│     ├─ Git.ps1
│     ├─ Paths.ps1
│     └─ DB/
│        ├─ DbSnapshot.ps1
│        ├─ ddl.sql
│        ├─ New-DataSql.ps1
│        └─ Emit-Snapshot.sql
└─ 7_開発・検証/
   ├─ scripts/
   │  ├─ 1_テスト/
   │  │  ├─ run.ps1
   │  │  ├─ git-sync.ps1
   │  │  └─ fixtures.ps1
   │  └─ 2_開発ツール/
   │     ├─ Export-Collector.ps1
   │     ├─ build-report-template.mjs
   │     └─ run-spreadsheet-check.py
   └─ outputs/
```

通常操作では日本語名のCMDを使います。英名のPS1・SH・TTL・SQLはCMD等から呼び出す処理です。`6_共通処理` は各機能の共通ライブラリで、直接実行する入口や出力はありません。今回の配置変更前のソースは `7_開発・検証/outputs/layout-before-function-folders-*` に保存しています。

### 最初に設定すること

`1_設定` の `.example.psd1` を、同じ場所へ `LOCAL.psd1`・`CICD.psd1`・`IT1.psd1`・`IT2.psd1` としてコピーして編集します。環境ごとに1ファイルです。PSD1の最上位キーのプレフィックスと `# ===== … =====` のコメントで機能を区別します。

| プレフィックス | セクション | 主なキー |
|---|---|---|
| Common_ | 共通設定 | Common_Name、Common_Server、Common_Database、Common_User、Common_Password |
| Git_ | 2_Git資材の取得 | Git_Sources |
| LocalDb_ | 3_ローカルDB最新化 | LocalDb_GitRoot、LocalDb_DatabaseCollation、LocalDb_UpdateScripts |
| Collect_ | 4_環境情報の収集 | Collect_Schemas、Collect_DmlTables、Collect_FileEnabled、Collect_S3Enabled、Collect_FileRoots、Collect_S3Roots |
| Compare_ | 5_比較レポート作成 | Compare_CollectLocal、Compare_FileSets、Compare_S3Sets、Compare_DisplayName、Compare_ReportOrder |

DB認証は `Common_` に一度だけ記載します。SQL認証は `Common_User / Common_Password` の両方を指定し、統合認証は両方空文字にします。都度入力はありません。実configはGit管理対象外です。収集フォルダに含む認証情報は、その環境の担当者へ渡してください。Excelには認証情報を載せません。

相対パスはconfigのあるフォルダを起点にします。配列内の `Folder / Url / Branch / Commit`、`Schema / Table / ExcludeColumns`、`Id / SourcePath / Markers` 等にはプレフィックスを付けません。従来のプレフィックスなしconfigも読めますが、同じ項目を新旧両方のキーで記載するとエラーです。

環境追加は同じ方式のconfigをコピーし、ファイル名と `Common_Name`、接続先等を変更します。環境IDは半角英字始まりの英数字・`_`・`-`で、LOCALは予約済みです。`Compare_DisplayName` がExcelの環境名、`Compare_ReportOrder` が列順です。環境名はエンジンに固定していません。最大60環境です。

### 作業の順番

1. 依頼者がconfigを設定し、必要ならGit資材取得・ローカルDB最新化を実行します。
2. 収集担当者へ `1_設定`・`4_環境情報の収集`・`6_共通処理` を同じ階層のまま渡します。
3. 担当者が各環境の踏み台で収集し、今回のZIP／tar.gzを1つ返します。
4. 依頼者が返却ファイルを `4_環境情報の収集/outputs/<環境ID>/` に置きます。
5. `5_比較レポート作成/実行.cmd` を実行します。この時点でローカル資材も収集し、Excelを出力します。

点検ごとのフォルダや資材コピーは自動作成しません。各機能の `outputs` は最新分を扱います。過去分が必要なら別途保管してください。Git取得・DB最新化の記録は各機能の `outputs` に置き、比較時に読み取ってExcelへ集約します。専用のツール管理情報フォルダは作りません。

## 2_Git資材の取得

### モジュール構成

`実行.cmd` → `scripts/Sync-GitSources.ps1` → `scripts/GitSync.ps1` の順に動きます。共通のconfig処理は `6_共通処理/scripts` を使用します。

### 担当者向け手順：依頼者

LOCALの `Git_Sources` を設定し、`2_Git資材の取得/実行.cmd` をダブルクリックします。

```powershell
Git_Sources = @(
    @{ Folder='database'; Url='https://example.com/team/database.git'; Branch='main'; Commit='' }
    @{ Folder='shell'; Url='https://example.com/team/shell.git'; Branch='release'; Commit='HEAD' }
    @{ Folder='python'; Url='https://example.com/team/python.git'; Branch='main'; Commit='0123456789abcdef0123456789abcdef01234567' }
)
LocalDb_GitRoot = '../2_Git資材の取得/outputs/database'
```

未取得なら `2_Git資材の取得/outputs/<Folder>` へcloneし、取得済みならfetch・ブランチ切替・pullを実行します。Commitが未指定・空・HEADならブランチ最新、ハッシュ指定ならそのブランチ内の指定コミットへ切り替えます。Git認証は既存のGit認証設定を使います。

同期時は、検証済み管理先のローカル変更・未追跡・Git無視ファイルを破棄します。異なるorigin・非Gitフォルダ・リンク・外部worktree・範囲外パスは拒否します。Folderは英数字始まりの英数字・`.`・`_`・`-`による一階層の名前です。取得記録名 `git-sync.json` は使用できません。

既存フォルダを直接比較元に指定する場合、この操作は省略できます。シェル・Python・SQLでリポジトリが別でも指定できます。Git取得だけではDB最新化・収集・比較は行いません。

## 3_ローカルDB最新化

### モジュール構成

`実行.cmd` → `scripts/Update-LocalDb.ps1` が、`scripts/New-RebuildSql.ps1` のDB再作成SQLとGitのSQLを実行します。

### 担当者向け手順：依頼者

LOCALのDB接続先、`LocalDb_GitRoot`、`LocalDb_UpdateScripts` を設定し、`3_ローカルDB最新化/実行.cmd` をダブルクリックします。毎回専用DBを削除・再作成し、DDL→DMLの指定順で適用します。既存データは残りません。通常のCREATE・INSERTを繰り返し実行できます。

SQLはGitの確定コミットから読み、全SQLが読めることを確認してからDBを再作成します。ローカル接続だけを許可し、システムDBは拒否します。空DBから構築できるSQL一式を指定してください。GOは使えますが、USE・SQLCMD指令・SQLCMD変数は使用しません。

結果は `3_ローカルDB最新化/outputs/db-update.json` に保存します。DBの履歴テーブルは作りません。この操作だけでは収集・比較しません。途中失敗時に旧DBは自動復元しません。修正後に再実行すると最初から作り直します。失敗・Gitコミットや設定との不一致がある場合は、再最新化するまでローカル資材を含む比較を止めます。

## 4_環境情報の収集

### モジュール構成

| 入口・scripts配下のモジュール | 役割 |
|---|---|
| 実行.cmd → Collect.ps1 | DDL・DMLと、configで対象にしたFILE・S3を収集 |
| 6_共通処理/scripts/DB/DbSnapshot.ps1 | 共通のDDL・DML収集SQL生成。ddl.sql・New-DataSql.ps1・Emit-Snapshot.sqlを使用 |
| 3_FILE/collect-files.sh | 配置先から相対パス・ハッシュ・指定テキストの本文を取得 |
| 4_S3/collect-s3.sh | オブジェクトと0byte・末尾/マーカーを取得 |
| 5_共通処理/CollectionCommon.ps1 | config選択、共通SQL生成の呼び出し、Windows実行、ZIP化 |
| 5_共通処理/LinuxBridge.ps1・collect-linux.ttl | Tera Termマクロ起動とRHELへの転送 |
| 5_共通処理/collect-linux.sh | RHELの各収集処理を実行してtar.gzを返送 |
| 5_共通処理/Finalize-Result.ps1 | 返送データの復元とハッシュ検査 |

DDL・DMLは常に収集します。FILEは Collect_FileEnabled、S3は Collect_S3Enabled がtrueの場合だけ収集します。両方falseならDBのみです。実行ファイルによる範囲の切り替えはありません。

### 担当者向け手順：持参する資材

次の3フォルダを、同じ親フォルダの下へそのままコピーします。本体と持参先の階層は同じです。`outputs` の過去の結果を持参する必要はありません。

```text
持参先の任意フォルダ/
├─ 1_設定/
│  ├─ LOCAL.psd1                 ← 共通の収集範囲・比較Idを読み取る
│  ├─ CICD.psd1
│  ├─ IT1.psd1
│  └─ IT2.psd1
├─ 4_環境情報の収集/
│  ├─ 実行.cmd
│  └─ scripts/                 ← 配下をすべてコピー
└─ 6_共通処理/
   └─ scripts/                 ← 配下をすべてコピー
```

通常のコピーではLOCALの `Collect_` と比較Idの定義も必要です。LOCALのGitフォルダ・DBへ接続する処理は実行しません。対象環境のconfigとLOCALを残せば収集できます。対象環境のconfigが1つなら環境名は自動選択し、複数ある場合だけ起動時に環境IDを入力します。

対象環境のconfigだけで配布したい場合は、次の補助処理も使えます。共通の収集計画を環境configへ組み込み、同じ3フォルダ構成で作成します。作成先は未作成のフォルダを指定します。この作業は初回や設定・プログラム変更時だけです。

```powershell
& './7_開発・検証/scripts/2_開発ツール/Export-Collector.ps1' `
    -Environment IT1 -DestinationDirectory 'C:/transfer/IT1収集'
```

作成後も `IT1収集/4_環境情報の収集/実行.cmd` から起動します。CMDを親へ移動したり、scriptsの階層を組み替えたりしません。設定・プログラムが同じなら次回も再利用できます。プログラム更新時は空の持参先へコピーし直してください。

### 担当者向け手順：収集作業者

1. 対象環境の踏み台へRDPで入り、上記3フォルダを同じ親フォルダの下へ置きます。RHEL用も置き先は踏み台Windowsです。
2. `4_環境情報の収集/実行.cmd` をダブルクリックします。
3. RHELの場合はTera TermのSSHウィンドウが開きます。ログインし、シェルのプロンプトが出てからマクロのダイアログをOKにします。以降の転送・収集・返送は自動です。
4. SUCCESSを確認し、`4_環境情報の収集/outputs/<環境ID>/` に作成された今回のZIP／tar.gzを1ファイル返却します。途中の `.partial` は返却しません。

RHEL側のプログラムは実行時に一時ディレクトリへ転送し、通常終了時に削除します。SSH認証はTera Term、DB認証はconfig、AWS認証はRHELに設定済みのものを使用します。

### 比較起点の対応付け

LOCALの `Compare_FileSets / Compare_S3Sets` のIdと、各環境の `Collect_FileRoots / Collect_S3Roots` のキーを合わせます。比較名は **Id＋指定起点からの相対パス** です。

| 種別・Id | ローカルの起点 | IT1の起点 | 同じ比較名になる例 |
|---|---|---|---|
| FILE、app | C:/source/shell/scripts | /opt/product/bin | app/start.sh |
| S3、assets | C:/source/static | s3://it1-bucket/release/static/ | assets/css/main.css |

S3の `release/static` がGitに存在する必要はありません。起点配下の階層が異なる場合だけ別のIdと起点を指定します。各階層を1つずつ設定する必要はありません。必須Idの不足は収集前にエラーにし、共通計画にない余分なIdは収集しません。対象外にした区分の配置先は不要です。

S3の起点は末尾/を付けます。0byte・末尾/の実在オブジェクトも収集します。LOCALの `Compare_S3Sets.Markers` で期待するマーカーをプレフィックス相対で指定します。`@()` はマーカーなし、`@('', 'logs/')` はプレフィックス自体とlogs/の存在を期待します。Git上の通常ディレクトリとは別扱いです。

### 収集内容

DDLは実DBの構造化定義、DMLは指定テーブルの全登録行です。`Collect_DmlTables.ExcludeColumns` に除外する列だけ指定します。行順には依存せず、重複行の件数も比較します。テーブル作成・定義変更日時は参考情報として記録し、定義ハッシュには含めません。シーケンス現在値等の実行状態も定義比較から除きます。

FILE/S3は内容のSHA-256を収集します。拡張子が `sh,json,py,txt,conf,env` のものは本文も保持し、それ以外はハッシュだけです。拡張子の大文字小文字は区別しません。改行コード・BOM・空白も内容として扱います。

返却アーカイブ内は `snapshot.txt` 1つです。環境・範囲・時刻・共通計画の識別ハッシュ、資材名・ハッシュ、本文チャンク、入力情報を記録します。SQL本文・名前はUTF-16LE、ファイル本文は元バイト列です。比較時に本文・チャンク番号・DML件数も検査します。

## 5_比較レポート作成

### モジュール構成

`実行.cmd` → `scripts/Run-Comparison.ps1` が、`Collect-LocalInputs.ps1` で今回のローカル資材を収集し、`Compare-Results.ps1` で比較します。アーカイブ読み取り・入力情報整形・Excel作成は `scripts/1_共通処理`、ひな形は `scripts/2_Excelひな形` です。

### 担当者向け手順：比較担当者

1. 返却ZIP／tar.gzを展開せず、依頼者側の `4_環境情報の収集/outputs/<環境ID>/` に置きます。
2. 各環境で今回採用する結果を1つだけ残します。未収集の環境は空で構いません。
3. `5_比較レポート作成/実行.cmd` をダブルクリックします。
4. `5_比較レポート作成/outputs/comparison.xlsx` を確認します。

比較時点でLOCALの実ファイルと、最新化成功記録のある専用DBを収集します。Git管理・コミット済みかでファイルを除外しません。Git管理下ならブランチ・HEADを参考情報として記録します。DB最新化SQLは確定コミットを使用し、成功記録との整合性を確認します。

比較側は `4_環境情報の収集` のscriptsを参照しません。返却された収集ZIP／tar.gzは、従来どおり依頼者側の4のoutputsから読みます。DB収集SQLの生成は6の共通処理を使用します。

ローカル収集を有効にした場合、FILE・S3の比較元は `Compare_FileSets / Compare_S3Sets.SourcePath` の実ファイルです。`2_Git資材の取得/outputs` 配下を指定すれば、そのGit資材を読みます。DB比較元は3で最新化したローカルDBです。2の取得記録と3の最新化記録も読み、Excelへ反映します。これらは入力データの参照で、2・3の実行スクリプトは呼び出しません。

ローカルDB未最新化ならDB正本は未収集です。LOCALの `Compare_CollectLocal=$false` なら、IT1・IT2等の収集済み環境だけで比較します。専用モードはありません。全体で2つ以上の収集済みデータが必要です。古いローカル収集データは今回の代わりに再利用しません。

| シート | 内容 |
|---|---|
| 比較結果 | FILE／S3／DB(DDL)／DB(DML)、資材名、Git正本、config順の環境ハッシュ。標準はCICD・IT1・IT2の6列 |
| タイムスタンプ | ローカル収集、Git取得、DB最新化、各環境収集、レポート生成の日時（JST） |
| インプット情報 | DB・配置先、Gitのブランチ・コミット、Git取得・DB最新化情報、テーブル日時、使用した収集ファイル、比較条件・対象・判定 |

一致は緑、不一致は赤です。ローカルがその区分の比較対象ならローカル、なければ列順で最初の収集済み環境を基準にします。

- `（点検対象外）`：configで収集対象外にした区分。グレーで比較から除外します。
- `未収集`：結果ファイルがない環境・今回収集していないローカル区分。比較から除外します。
- `（なし）`：区分は収集済みですが、その資材がありません。片方にだけあれば不一致です。
- その行の比較対象が1つだけならグレーです。一致とは判定しません。

ブランチやコミットが分からない対象環境の資材から、元のGit情報を推定しません。テーブル日時はSQL Serverローカル時刻として表示し、DML更新日時とは扱いません。認証情報・本文の差分はExcelに載せません。

スキーマ・DML除外列・比較Idの共通計画が異なる収集結果はエラーにします。これらを変更した場合は同じ設定で収集し直してください。本文を取り出す場合は、新規フォルダを指定して次を実行します。資材名との対応は出力先のindex.csvで確認します。

```powershell
& './5_比較レポート作成/scripts/Expand-Contents.ps1' `
    -Archive './4_環境情報の収集/outputs/IT1/IT1-日時.tar.gz' `
    -OutputDirectory './5_比較レポート作成/outputs/contents-IT1'
```

終了コードは0＝一致、1＝差分あり、2＝設定・収集・比較エラーです。

## 6_共通処理・7_開発・検証

共通処理の `scripts/Common.ps1` は認証・設定・SQL実行・ハッシュ、`Git.ps1` は確定コミット読み取り、`Paths.ps1` はフォルダの場所・実行記録・設定出力を扱います。各機能から呼び出すため、単独実行しません。

`scripts/DB/DbSnapshot.ps1` は4・5共用の読取用SQL生成処理です。同じフォルダの `ddl.sql` はテーブル・シーケンス・インデックス定義とテーブル日時、`New-DataSql.ps1` は除外列を反映した登録済みデータ、`Emit-Snapshot.sql` はハッシュ・本文チャンクの出力を扱います。環境選択・SSH・圧縮は4が担当し、DB再作成・DDL/DML適用は3が担当します。

開発・検証のコードは `7_開発・検証/scripts`、テストの結果は同じフォルダの `outputs` に集約します。通常の担当者操作では使用しません。

```powershell
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/run.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/run.ps1'
pwsh -NoProfile -File './7_開発・検証/scripts/1_テスト/git-sync.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './7_開発・検証/scripts/1_テスト/git-sync.ps1'
```

模擬SQL/AWS・ローカルGitでDB再作成の繰り返しと失敗検知、3フォルダのコピーでの収集、Windows/Linuxでの設定に応じた収集、本文・ハッシュ・マーカー・破損検出、比較・3シート出力、Git取得・変更破棄の範囲制限を検証します。4のscriptsがない状態での環境間比較、ローカルDB・Git資材を含む比較、共通SQL生成の一致も確認します。Excel本体・Python・jqの追加は通常実行に不要です。

### 動作条件・対応範囲

WindowsはPowerShell 5.1以上とsqlcmdを使用します。Git取得・DB最新化・Git情報取得にはGit、RHEL向け転送にはtar.exeとTera Term 5が必要です。

RHELはBash 4以上、GNU coreutils/findutils、iconv、hostname、tar/gzip/base64、sqlcmdを使用します。S3を収集するときだけAWS CLIが必要です。既存のaws s3と同じCLIのs3api list-objects-v2/get-objectを使用します。List/Getと、必要な復号権限を設定してください。

SQL Serverは2016以上、通常の行ストアテーブル・インデックス・シーケンスを対象にします。メモリ最適化・テンポラル・FileTable・特殊インデックス・パーティション等はエラーです。DBのVIEW DEFINITIONと対象テーブルのSELECTが必要で、LOCALにはDB削除・作成と適用SQLの権限も必要です。

FILEのリンク・特殊ファイルはエラーです。空の通常フォルダは比較しません。S3は現在のオブジェクトと0byte・末尾/マーカーを対象とし、過去バージョン・ACL等は比較しません。

環境横断の同時スナップショットではありません。同じリリースで対象更新を止めて収集してください。DBはSERIALIZABLEで読み、更新を待たせることがあります。DB・FILE・S3全体を一括固定する処理はありません。

比較ではアーカイブ内のsnapshot.txtだけを読みます。余分なメンバー・リンク・不正な本文・512MiB超のsnapshotは拒否します。収集結果には指定データ・本文が含まれるため、業務の保管・持ち出しルールに従ってください。

実SQL Server、実AWS CLIの権限・大量ページング、RHEL実機、Tera Termの対話・SCPは、この作業環境では未実機検証です。

参照資料：[sqlcmd](https://learn.microsoft.com/en-us/sql/tools/sqlcmd/sqlcmd-utility)、[sys.objects](https://learn.microsoft.com/en-us/sql/relational-databases/system-catalog-views/sys-objects-transact-sql)、[S3 GetObject](https://docs.aws.amazon.com/cli/latest/reference/s3api/get-object.html)、[Tera Term起動引数](https://teratermproject.github.io/manual/5/en/commandline/teraterm.html)。

## scripts・outputsの依存関係

2・3・4・5のscriptsは6のscriptsを利用し、5が各機能のoutputsを読み取って比較します。下表のscriptsの依存先は、最上位の機能フォルダを跨ぐ参照を示します。

| フォルダ | scriptsの依存先 | 読み取るoutputs | 自分のoutputsに出力するもの |
|---|---|---|---|
| 1_設定 | scriptsなし | なし | outputsなし。各環境のconfigを置く |
| 2_Git資材の取得 | 6のscripts | 2：取得済みリポジトリを再取得時に使用 | Git資材、Git取得記録（git-sync.json） |
| 3_ローカルDB最新化 | 6のscripts | 2：DBに適用するSQL資材 ※ | DB最新化記録（db-update.json） |
| 4_環境情報の収集 | 6のscripts | なし | 環境別の収集ZIP／tar.gz |
| 5_比較レポート作成 | 6のscripts | 2：Git資材・取得記録 ※<br>3：DB最新化記録<br>4：収集ZIP／tar.gz<br>5：今回作成したローカル収集結果 | Excel（comparison.xlsx）、今回のローカル収集結果 |
| 6_共通処理 | フォルダ内の共通処理 | 呼び出し元の処理に応じて読み取り | outputsなし |
| 7_開発・検証 | 2〜6のscripts | 検証用に生成したデータ・Excelなど | テストデータ、検証結果、ログ |

※ Git資材の参照先はconfigで指定します。3は `LocalDb_GitRoot`、5のFILE・S3比較元は `Compare_FileSets / Compare_S3Sets.SourcePath` を使用します。2のoutputs以外にある既存リポジトリも指定できます。

- **設定**：1のconfigは2〜5が使用します。環境名・接続先・収集範囲・比較元をここで指定します。
- **ローカルDB本体**：SQL Server内にあります。3が最新化し、5がDDL・DMLを読み取ります。3のoutputsには最新化記録を保存します。
- **5のローカル参照**：`Compare_CollectLocal=$true` の場合に、Git資材・ローカルDB・2／3の実行記録を読みます。古いローカル収集結果は再利用せず、今回作成した結果を同じ実行内で比較します。
- **5から4への参照**：4のoutputsにある収集結果を読みます。DB収集SQLは6の `scripts/DB/DbSnapshot.ps1` で生成するため、4のscriptsへの依存はありません。
- **収集結果の受け渡し**：作業者が各環境の4のoutputsからZIP／tar.gzを持ち帰り、依頼者側の同じ階層に配置します。5にinputsフォルダは設けません。
- **7の利用**：通常の収集・比較作業では不要です。開発時のExcelひな形再生成では、7から5の `scripts/2_Excelひな形/ReportTemplate.xlsx` を更新します。

## 依存関係図

矢印のラベルは「呼び出す」「読み込む」「生成する」等の関係を表します。パスはツール最上位からの相対パスです。設定の実ファイル、outputs内のファイル、一時資材は作業時に作成されます。外部コマンド・DB・Git・S3は、ツールに含むファイルとは区別しています。

### 全体の処理・データの流れ

収集担当者側と比較担当者側の `4_環境情報の収集/outputs` は、それぞれのコンピューター上の別のフォルダです。結果の持ち帰りは作業者が行います。

```mermaid
flowchart TB
    CFG["1_設定/<br/>LOCAL.psd1・各環境.psd1"]
    LIB["6_共通処理/scripts/<br/>Common.ps1・Paths.ps1・Git.ps1"]
    subgraph LOCAL["依頼者のローカルWindows"]
        GIT["2_Git資材の取得/<br/>実行.cmd → scripts/Sync-GitSources.ps1"]
        REPO["2_Git資材の取得/outputs/<br/>Git資材・git-sync.json"]
        UPDATE["3_ローカルDB最新化/<br/>実行.cmd → scripts/Update-LocalDb.ps1"]
        LDB[("LOCAL SQL Server<br/>比較専用DB")]
        STATE["3_ローカルDB最新化/outputs/<br/>db-update.json"]
        RETURNED["4_環境情報の収集/outputs/環境名/<br/>持ち帰ったZIP・tar.gz"]
        COMPARE["5_比較レポート作成/<br/>実行.cmd → scripts/Run-Comparison.ps1"]
        CAPTURE["scripts/Collect-LocalInputs.ps1<br/>今回のローカル資材を収集"]
        ENGINE["scripts/Compare-Results.ps1<br/>収集済みデータを比較"]
        BASE["5_比較レポート作成/outputs/<br/>1_ローカル資材の収集結果/"]
        XLSX["5_比較レポート作成/outputs/<br/>comparison.xlsx"]
        OTHER["設定した既存フォルダ・別リポジトリ<br/>LocalDb_GitRoot / SourcePath"]
    end
    REMOTE_GIT[("Gitリモート")]
    subgraph TARGET["各環境の踏み台Windows・SSH先RHEL"]
        COLLECT["4_環境情報の収集/<br/>実行.cmd → scripts/Collect.ps1"]
        RESOURCES["各環境のSQL Server<br/>RHELのFILE・S3"]
        RESULT["4_環境情報の収集/outputs/環境名/<br/>Windows: ZIP / Linux: tar.gz"]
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
    RESULT -->|作業者が持ち帰る| RETURNED
    COMPARE -->|呼出| CAPTURE
    COMPARE -->|呼出| ENGINE
    RETURNED -->|比較入力| ENGINE
    LDB -->|DDL・DML収集| CAPTURE
    REPO -->|実ファイル・Git取得記録| CAPTURE
    OTHER -->|実ファイル| CAPTURE
    STATE -->|最新化の整合性確認| CAPTURE
    CAPTURE -->|今回のローカル収集結果| BASE
    BASE -->|比較入力| ENGINE
    ENGINE -->|3シート出力| XLSX
```

### 設定ファイル・共通ライブラリ

`.example.psd1` は設定例です。コピー・編集した実configをプログラムが読みます。通常の3フォルダコピーではLOCALから共通の収集範囲を読み、対象環境から接続先・収集対象を読みます。配布補助処理で `Collect_Plan` を組み込んだconfigの場合は、その計画を使います。

```mermaid
flowchart LR
    subgraph C1["1_設定/"]
        EXL["LOCAL.example.psd1"]
        EXE["CICD.example.psd1<br/>IT1.example.psd1<br/>IT2.example.psd1"]
        CL["LOCAL.psd1<br/>Git・DB最新化・共通収集範囲・比較元"]
        CE["各環境.psd1<br/>環境名・DB認証・配置先・FILE/S3対象"]
        EXL -->|手動でコピー・編集| CL
        EXE -->|手動でコピー・編集| CE
    end
    subgraph C6["6_共通処理/scripts/"]
        COMMON["Common.ps1<br/>config読込・認証・sqlcmd・ハッシュ・ZIP"]
        PATHS["Paths.ps1<br/>場所の解決・実行記録・計画ID・config出力"]
        GITLIB["Git.ps1<br/>確定コミット・SQLの読み取り"]
        DBSNAP["DB/DbSnapshot.ps1<br/>4・5共用のDB読取SQL生成"]
        PATHS -->|ハッシュ・設定変換・書き込み関数を利用| COMMON
        DBSNAP -->|SQL文字列・ハッシュ関数を利用| COMMON
    end
    COMMON -->|設定を読む| CL
    COMMON -->|設定を読む| CE
    GITLIB -->|実行| GITCLI["gitコマンド"]
    COMMON -->|DB操作時に実行| SQLCLI["sqlcmdコマンド"]
```

共通ライブラリの通常実行での利用先は次のとおりです。収集処理は `Git.ps1` を呼ばず、対象環境からGitへ接続しません。

| 機能 | Common.ps1 | Paths.ps1 | Git.ps1 | DB/DbSnapshot.ps1 |
|---|---|---|---|---|
| 2_Git資材の取得 | 使用 | 使用 | 使用しない（GitSync.ps1からgitを実行） | 使用しない |
| 3_ローカルDB最新化 | 使用 | 使用 | 使用 | 使用しない |
| 4_環境情報の収集 | 使用 | 使用 | 使用しない | 使用 |
| 5_比較レポート作成 | 使用 | 使用 | ローカル収集で使用 | ローカルDB収集で使用 |

### Git資材の取得・ローカルDB最新化のファイル依存

Git取得とDB最新化は別の起動処理です。Git取得後にDB最新化を自動起動しません。SQLの参照先は `LocalDb_GitRoot`、FILE/S3比較元は `SourcePath` で指定するため、取得済みの別リポジトリも使用できます。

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
    D_MAIN -->|設定読込| CFG2
    G_CORE -->|実行| GIT_BIN["gitコマンド"]
    GIT_BIN -->|接続| GIT_REMOTE[("Gitリモート")]
    D_MAIN -->|確定コミットのSQLを読む| GLIB["6_共通処理/scripts/Git.ps1"]
    GLIB -->|指定パスを読む| SQL_SRC["LocalDb_GitRoot配下のDDL/DML.sql<br/>2のoutputs または既存Git"]
    G_REPO -->|その場所を設定した場合| SQL_SRC
    D_MAIN -->|Common.ps1経由で実行| SQL_BIN["ローカルWindowsのsqlcmd"]
    SQL_BIN -->|専用DBを再作成して適用| DB_LOCAL[("LOCAL SQL Server")]
```

### 収集の起動・SQL生成・Windows収集

Windows・Linuxとも同じ `Collect.ps1` から起動します。DDL・DMLは常に収集し、FILE/S3はconfigの有効設定に従います。SQL生成はWindows側で行い、Linuxでは生成済みSQLを転送してRHEL上のsqlcmdで実行します。

```mermaid
flowchart TB
    subgraph F4["4_環境情報の収集/"]
        C_CMD["実行.cmd"]
        C_MAIN["scripts/Collect.ps1"]
        C_CORE["scripts/5_共通処理/CollectionCommon.ps1"]
        C_BRIDGE["scripts/5_共通処理/LinuxBridge.ps1"]
        C_SQL["実行時生成<br/>DDL収集SQL・DML収集SQL"]
        C_ZIP["outputs/環境名/環境名-日時.zip<br/>中身はsnapshot.txt"]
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

この図のshは、ツール内の元ファイルから転送したコピーをRHELで実行します。Windows側とRHEL側でsqlcmdの実行場所が異なりますが、DB接続先はどちらも各環境configで指定します。

```mermaid
flowchart TB
    subgraph W["踏み台Windows / 4_環境情報の収集/"]
        LB["scripts/5_共通処理/LinuxBridge.ps1"]
        TTL["scripts/5_共通処理/collect-linux.ttl<br/>マクロのひな形"]
        PACK["outputs/環境名/runtime-GUID/<br/>payload.tar.gz・生成マクロ・finalize.ps1"]
        TT["Tera Term / ttermpro.exe"]
        PART["outputs/環境名/<br/>結果.b64.partial"]
        FINAL["scripts/5_共通処理/Finalize-Result.ps1"]
        ARCHIVE["outputs/環境名/<br/>環境名-日時.tar.gz"]
        LB -->|ひな形を読む| TTL
        LB -->|SQL・設定・shをまとめる| PACK
        LB -->|マクロ付きで起動| TT
        PACK -->|生成マクロ・転送資材| TT
        TT -->|受信データを書き込む| PART
        TT -->|生成finalize.ps1経由で呼出| FINAL
        PART -->|Base64復元・SHA-256検証| FINAL
        FINAL -->|正式な結果ファイルを作成| ARCHIVE
    end
    subgraph R["SSH先RHEL / 一時ディレクトリ"]
        RUN["collect-linux.sh<br/>転送先: scripts/linux/"]
        SQL["sqlcmd<br/>転送したddl.sql・data.sqlを実行"]
        FILE["collect-files.sh<br/>Collect_FileEnabledがtrueのとき収集"]
        S3["collect-s3.sh<br/>Collect_S3Enabledがtrueのとき収集"]
        SNAP["snapshot.txt → result.tar.gz"]
        RUN -->|DDL・DML収集| SQL
        RUN -->|読み込み・条件付き収集| FILE
        RUN -->|読み込み・条件付き収集| S3
        RUN -->|結果をまとめて圧縮| SNAP
    end
    TT -->|SSH・SCP・解凍して実行| RUN
    SQL -->|接続| REM_DB[("RHELから到達できるSQL Server")]
    FILE -->|読み取り| REM_FILE["Collect_FileRootsのフォルダ"]
    S3 -->|aws s3apiで読み取り| REM_S3[("Collect_S3RootsのS3")]
    SNAP -->|Base64で端末へ返送| TT
```

| ツール内の元ファイル・生成元 | 転送資材内の場所 |
|---|---|
| 4_環境情報の収集/scripts/5_共通処理/collect-linux.sh | scripts/linux/collect-linux.sh |
| 4_環境情報の収集/scripts/3_FILE/collect-files.sh | scripts/linux/collect-files.sh |
| 4_環境情報の収集/scripts/4_S3/collect-s3.sh | scripts/linux/collect-s3.sh |
| 6_共通処理/scripts/DB/DbSnapshot.ps1で生成したSQL | scripts/common/ddl.sql・data.sql |
| configから抽出した環境設定 | config/環境名.env |
| 環境・DB等の入力情報 | scripts/common/input.records |
| 整合性確認・共通計画ID | checksums.txt・package.id・plan.id |

一時資材は実行時に内部で生成します。作業者が事前に転送用ZIPを作る操作はありません。Windows収集ではLinux用の転送資材を使いません。

### 比較・レポート・本文取り出しのファイル依存

`Run-Comparison.ps1` が4のoutputsから返却結果を探し、今回のローカル収集と比較を順番に呼びます。`Collect-LocalInputs.ps1` は `6_共通処理/scripts/DB/DbSnapshot.ps1` でDB収集SQLを生成します。5は4のscriptsを参照しません。FILE/S3比較元のGit資材、Git取得記録、DB最新化記録も引き続き設定した場所から読みます。

```mermaid
flowchart TB
    subgraph F5["5_比較レポート作成/"]
        P_CMD["実行.cmd"]
        P_RUN["scripts/Run-Comparison.ps1"]
        P_LOCAL["scripts/Collect-LocalInputs.ps1"]
        P_COMPARE["scripts/Compare-Results.ps1"]
        P_FOLDER["scripts/1_共通処理/FolderAssets.ps1"]
        P_READER["scripts/1_共通処理/SnapshotReader.ps1"]
        P_INFO["scripts/1_共通処理/InputInformation.ps1"]
        P_WRITER["scripts/1_共通処理/Write-ExcelReport.ps1"]
        P_TEMPLATE["scripts/2_Excelひな形/ReportTemplate.xlsx"]
        P_BASE["outputs/1_ローカル資材の収集結果/<br/>baseline.txt・baseline.sha256・baseline.json"]
        P_SOURCES["outputs/1_ローカル資材の収集結果/<br/>sources.json（補助記録）"]
        P_XLSX["outputs/comparison.xlsx<br/>比較結果・タイムスタンプ・インプット情報"]
        P_CMD -->|起動| P_RUN
        P_RUN -->|今回のローカル資材を収集| P_LOCAL
        P_RUN -->|比較を呼出| P_COMPARE
        P_LOCAL -->|ファイル収集・ハッシュ| P_FOLDER
        P_LOCAL -->|保存| P_BASE
        P_LOCAL -->|保存| P_SOURCES
        P_COMPARE -->|ローカル結果を読む| P_BASE
        P_COMPARE -->|アーカイブ・本文・ハッシュを検査| P_READER
        P_COMPARE -->|入力情報を整形| P_INFO
        P_COMPARE -->|Excel作成| P_WRITER
        P_WRITER -->|ひな形を読む| P_TEMPLATE
        P_WRITER -->|出力| P_XLSX
    end
    P_RUN -->|返却ファイルを探す| P_RETURN["4_環境情報の収集/outputs/環境名/<br/>ZIP・tar.gzを各環境1つ"]
    P_READER -->|読み取る| P_RETURN
    P_LOCAL -->|DB収集SQL生成を共用| P_SQLGEN["6_共通処理/scripts/<br/>DB/DbSnapshot.ps1"]
    P_LOCAL -->|最新化の状態・Git取得記録を読む| P_STATE["2_Git資材の取得/outputs/git-sync.json<br/>3_ローカルDB最新化/outputs/db-update.json"]
    P_FOLDER -->|実ファイルを読む| P_SOURCE["Compare_FileSets / Compare_S3Sets<br/>SourcePathで指定したローカルフォルダ"]
    P_LOCAL -->|Git情報・更新元の整合性確認| P_GITLIB["6_共通処理/scripts/Git.ps1<br/>およびgitコマンド"]
    P_LOCAL -->|参照DBのDDL/DMLを読む| P_LDB[("LOCAL SQL Server")]
    P_RUN -->|設定を読む| P_CFG["1_設定/LOCAL.psd1"]
    P_COMPARE -->|環境名・列順・範囲を読む| P_TARGETCFG["1_設定/各環境.psd1"]
```

`Compare_CollectLocal=false` の場合はローカル収集を省略します。`sources.json` は補助記録で、比較処理が直接読むローカル入力はbaselineの3ファイルです。収集アーカイブの本文を別途取り出す補助処理は次の関係です。

```mermaid
flowchart LR
    E_MAIN["5_比較レポート作成/scripts/<br/>Expand-Contents.ps1"]
    E_COMMON["scripts/1_共通処理/ReportCommon.ps1"]
    E_READER["scripts/1_共通処理/SnapshotReader.ps1"]
    E_ARCHIVE["収集結果のZIP・tar.gz"]
    E_OUT["指定した新規出力フォルダ/<br/>index.csv・DDLのjson・DMLのjsonl・テキスト本文"]
    E_MAIN -->|共通関数を利用| E_COMMON
    E_MAIN -->|本文を検証して読む| E_READER
    E_READER -->|読み取り| E_ARCHIVE
    E_MAIN -->|書き出す| E_OUT
```

### 開発・検証・配布補助の依存

この部分は通常の収集実行には不要です。`Export-Collector.ps1` はフォルダのコピーと収集計画の組み込みだけを行います。DB最新化やGit取得の実行はしません。手作業で同じ3フォルダをコピーする場合は、この補助処理も不要です。

```mermaid
flowchart TB
    subgraph F7["7_開発・検証/scripts/"]
        T_RUN["1_テスト/run.ps1"]
        T_FIX["1_テスト/fixtures.ps1"]
        T_GIT["1_テスト/git-sync.ps1"]
        T_EXPORT["2_開発ツール/Export-Collector.ps1"]
        T_BUILD["2_開発ツール/build-report-template.mjs"]
        T_CHECK["2_開発ツール/run-spreadsheet-check.py"]
    end
    T_RUN -->|模擬データ・Excel読取補助| T_FIX
    T_RUN -->|模擬SQL/AWSで実行確認| T_TARGET["3_ローカルDB最新化<br/>4_環境情報の収集<br/>5_比較レポート作成<br/>6_共通処理"]
    T_RUN -->|配布補助も確認| T_EXPORT
    T_GIT -->|模擬Gitで実行確認| T_GITCORE["2_Git資材の取得/scripts/<br/>GitSync.ps1・Sync-GitSources.ps1"]
    T_RUN -->|結果・ログ| T_OUT["7_開発・検証/outputs/"]
    T_GIT -->|結果・ログ| T_OUT
    T_EXPORT -->|計画・環境設定を読む| T_CFG["1_設定/LOCAL.psd1・対象環境.psd1"]
    T_EXPORT -->|収集計画の作成・設定確認| T_COLLECT["4_環境情報の収集/scripts/<br/>5_共通処理/CollectionCommon.ps1"]
    T_EXPORT -->|元ファイルをコピー| T_SRC["4_環境情報の収集/<br/>6_共通処理/<br/>outputsはコピーしない"]
    T_EXPORT -->|同じ階層で作成| T_DIST["指定した新規フォルダ/<br/>1_設定・4_環境情報の収集・6_共通処理"]
    T_BUILD -->|開発用ライブラリ| T_ART["Node.js・artifact-tool"]
    T_BUILD -->|ひな形を生成| T_XLSX["5_比較レポート作成/scripts/<br/>2_Excelひな形/ReportTemplate.xlsx"]
    T_BUILD -->|検証時に読み込み・画像出力| T_REPORT["生成済みcomparison.xlsx<br/>プレビューは7のoutputsへ"]
    T_CHECK -->|開発用Pythonで実行| T_TOOLS["外部のExcel書式・計算・印刷設定用スクリプト"]
```

`README.md` は操作・構成・この依存図をまとめた説明書です。`.gitignore` は各outputs、実config等をGit管理から除外する設定です。PowerShell・シェルからは直接読み込まず、Gitが参照します。
