@{
    # LOCAL.psd1にコピーして編集。環境ごとに1ファイルです。
    # 最上位キーは機能別のプレフィックスで区別します。配列・連想配列の中のキーは共通です。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_EnvironmentId = 'LOCAL' # ファイル名と一致する環境ID。LOCALは比較元専用です。
    Common_Platform = 'Windows'
    # ローカルSQL Serverのみ。例：localhost、.\SQLEXPRESS、(localdb)\MSSQLLocalDB
    Common_DBServer = 'localhost'
    # 最新化のたびに削除・再作成します。既存テーブル・データはすべて消えます。
    # 比較専用DB名を指定します。master等のシステムDBは指定できません。
    Common_DBName = 'AppDb_Reference'
    # SQL認証は両方指定。Windows認証は両方空文字。都度入力はしません。
    # DBの削除・作成と適用SQLに必要な権限を持つアカウントを指定します。
    Common_DBUser = ''
    Common_DBPassword = ''
    # SQL Serverの証明書を検証せず信頼する場合は $true（sqlcmd -C）。省略時は $false。
    Common_DBTrustServerCertificate = $false

    # ===== 2_Git資材の取得（Git_） =====
    # URLから取得する場合だけ設定。取得の実行.cmdでclone/pullします。
    # 既存のGitリポジトリからDDL比較対象テーブル一覧だけ作る場合は、省略するか @() のままにします。
    # 取得先：2_Git資材の取得/outputs/<Folder>。各outputsはGit管理対象外です。
    # Branchは必須。Commit未指定・空・HEADならpull後のブランチ最新HEAD。
    # ハッシュ指定なら、そのブランチに含まれる指定コミットへ切り替えます。
    # 同期時は管理先のローカル変更・未追跡・無視されたファイルを破棄します。
    Git_Sources = @(
        # @{ Folder='shell'; Url='https://example.com/team/shell.git'; Branch='main' }
        # @{ Folder='python'; Url='https://example.com/team/python.git'; Branch='release' }
        # @{ Folder='database'; Url='https://example.com/team/database.git'; Branch='main' }
    )

    # ===== 3_ローカルDB最新化（LocalDb_） =====
    # DBに適用するSQL資材のGitルート。configのあるフォルダからの相対パス、または絶対パス。
    LocalDb_SqlGitRoot = '../2_Git資材の取得/outputs/database'
    # 照合順序を固定する場合だけ指定。省略時は既存DBの設定、初回はSQL Server既定値。
    # LocalDb_Collation = 'Japanese_CI_AS'
    # Gitルートからの相対パス。Gitの確定コミットにあるSQLをDDL→DMLの順に適用します。
    # ファイル名に *（0文字以上）・?（1文字）を指定できます。フォルダ名には指定できません。
    # 配列に記載した順で展開し、1つの指定に複数一致した場合はファイル名の文字コード順に適用します。
    # 例：DDL = @('database/ddl/00_*.sql', 'database/ddl/10_*.sql')
    # 大文字小文字を区別し、直下のファイルだけに照合します。末尾は.sqlとしてください。
    # 一致0件や同じSQLの重複指定は、DB再作成前にエラーにします。
    # 空DBから構築できるSQL一式を指定。毎回再作成するので通常のCREATE/INSERTで構いません。
    # 区分を省略するなら空配列@()。両区分空はエラーです。
    # DDLは比較対象テーブルの抽出元としても使用します。CREATE TABLEのテーブルを対象にします。
    # 2_Git資材の取得/実行.cmd で、1_設定/ddl-targets.json へ対象一覧を生成します。
    # 収集先へは、生成された一覧も含めて1_設定フォルダをコピーしてください。
    LocalDb_SqlFiles = @{
        DDL = @('database/ddl/*.sql')
        DML = @('database/dml/*.sql')
    }

    # ===== 4_環境情報の収集（Collect_：全環境共通の収集範囲） =====
    # 収集時はLOCAL.psd1から参照します。収集用資材にLOCAL.psd1を含めてください。
    Collect_Schemas = @('dbo')
    # 登録済みの全行が対象。除外する列だけ指定。@()なら全列を比較します。
    # Collect_Schemasが1件ならSchemaを省略可能。複数なら各テーブルにSchemaを指定します。
    # IncludeColumns で比較する列、ExcludeColumns で除外する列を指定します。
    # 例：@{ Table='OtherMaster'; IncludeColumns=@('Id', 'Value') }
    # 除外列名は大文字小文字まで一致させます。
    Collect_DmlTables = @(
        @{ Table='CodeMaster'; ExcludeColumns=@('UpdatedAt', 'UpdatedBy') }
    )
    # .txt を含め、本文を取得する拡張子をすべて列挙します。省略または空配列ならハッシュのみです。
    # 'txt' で .txt、.TXT、.txT のどれも対象になります。
    # 通常ファイルと、Compare_ArchiveFiles で指定したJAR・ZIPの内部に適用します。
    # Collect_TextExtensions = @('properties', 'sh', 'json', 'py', 'txt', 'conf', 'env')

    # ===== 5_比較レポート作成（Compare_） =====
    # キーが比較ID。値はconfig起点のフォルダパス、または絶対パス。
    # Git管理・コミット済みかは検査しません。シェル・Pythonで別リポジトリでも指定できます。
    # 比較IDは英小文字始まりの英小文字・数字・_。LOCALと照合する起点のCollect_FileRootsのキーに合わせます。
    # 環境間だけで照合する比較IDは、対象環境の起点に記載します。
    # RecursiveはLOCALの起点にだけ適用。true・省略なら再帰検索、falseなら直下のみ。
    # 対象環境は各環境configのCollect_FileRoots / Collect_S3Rootsで別々に指定します。
    # 直下のみの例：@{ python=@{ Path='C:/work/python-repo/src'; Recursive=$false } }
    Compare_FileSets = @{ app='../2_Git資材の取得/outputs/shell/scripts' }
    # Git側にもバージョン付きファイルがある場合は PathAliases で照合名を指定します。
    # Compare_FileSets = @{ app=@{ Path='C:/source/app'; PathAliases=@{ 'lib/app-*.jar'='lib/app.jar' } } }
    # 環境ごとに配布するファイルや配置先を指定する場合は、上の Compare_FileSets を次の例に置き換えます。
    # Exclude は配布しない Git 側のファイルを指定します。
    # Include に相対パスを列挙すると、この比較IDの対象を指定した資材に絞ります。重複時は Exclude を優先します。
    # FILE の Exclude で 'logs/' と書くと、そのフォルダ自体の行を除外します。配下の資材は比較します。
    # PathMapping の元ファイルは共通の配布予定から自動で外れ、指定した環境の配置先と照合します。
    # 左辺は Path からの実ファイルの相対パス、右辺は対象環境での照合名。/ 区切りで、左右に同じパスも指定できます。
    # Compare_FileSets = @{
    #     app = @{
    #         Path='../2_Git資材の取得/outputs/app/config'
    #         Exclude=@('draft.txt', 'logs/')
    #         PathMapping=@{
    #             IT1=@{ 'settings-it1.conf'='settings.conf' }
    #             IT2=@{ 'settings-it2.conf'='settings.conf'; 'ops.conf'='ops.conf' }
    #         }
    #     }
    # }
    # LOCALと照合するS3起点のCollect_S3Rootsのキーに合わせます。
    # Markersは期待する0byte・末尾/オブジェクト（プレフィックス相対）。
    # @()ならマーカーなし。@('', 'logs/')ならプレフィックス自体とlogs/の存在を期待します。
    # Markers だけ指定すればローカルフォルダは不要です。Compare_CollectLocal が false でも欠落を検知します。
    # LOCAL側のRecursive=falseは、この比較元フォルダとMarkersの範囲にだけ適用します。
    # 対象環境のS3は、それぞれのCollect_S3Rootsで再帰検索の有無を設定します。
    # この場合、Markersには''や'logs/'までを指定し、'logs/sub/'のような下位は指定しません。
    # マーカー指定例：@{ assets=@{ Path='C:/source/static'; Markers=@('', 'logs/') } }
    # マーカーだけの例：@{ assets=@{ Markers=@('', 'logs/') } }
    # S3 の Exclude にはファイルの相対パスを指定します。PathMapping の右辺は各環境の Collect_S3Roots のプレフィックスが起点です。
    Compare_S3Sets = @{ assets='../2_Git資材の取得/outputs/assets' }

    # 指定したJAR/ZIPは本体の有無と内部ファイルを比較します。本体のSHA-256は参考として表示します。
    # TypeはFILE/S3、Idは比較ID、Pathは起点からの相対パス（/区切り）。PathAliasesを使う場合は右辺の照合名を指定します。
    # UseReferenceはGit正本と比較するか。対象環境にだけあるIDはfalseにして環境間で比較します。
    # 例：@{ Type='FILE'; Id='app'; Path='lib/app.jar'; UseReference=$false }
    # 例：@{ Type='S3'; Id='assets'; Path='release.zip'; UseReference=$true }
    # 対象追加・Path変更時は各環境で再収集してください。UseReferenceだけの変更は再収集不要です。
    # Compare_ArchiveFiles = @(
    #     @{ Type='FILE'; Id='app'; Path='lib/app.jar'; UseReference=$false; Exclude=@('META-INF/MANIFEST.MF') }
    #     @{ Type='S3'; Id='release'; Path='app.zip'; UseReference=$false; Include=@('conf/app.json') }
    #     @{ Type='S3'; Id='assets'; Path='release.zip'; UseReference=$false }
    # )
    # 許容差分は各環境の実際の文字列を指定します。通常ファイルの Path は起点からの相対パスです。
    # 差分許容に使うファイルの拡張子は Collect_TextExtensions に指定します。
    # Compare_AllowedDifferences = @(
    #     @{
    #         Type = 'FILE'
    #         Id = 'app'
    #         Path = 'lib/app.jar!/conf/app.conf'
    #         AllowedText = @{ IT1='api-it1.example.test'; IT2='api-it2.example.test' }
    #         Reason = '接続先ホスト名が環境ごとに異なるため'
    #     }
    #     @{
    #         Type = 'FILE'
    #         Id = 'app'
    #         Path = 'lib/app.jar!/conf/app.conf'
    #         AllowedText = @{ IT1='timeout=30'; IT2='' } # IT2に行自体がない場合は、IT1の行全体を指定します。
    #         Reason = 'timeout はIT1だけ明示的に設定するため'
    #     }
    # )

    # ===== 追加設定（必要な場合だけコメントを外す） =====
    # 環境選択画面のLOCALの初期値です。省略時は含めます。画面から今回の比較だけ変更できます。
    # Compare_CollectLocal = $false
    # JAR内の差分クラスを逆コンパイルするEclipse。eclipse.exe があるフォルダを指定します。
    # Eclipseには Enhanced Class Decompiler の CFR が必要です。
    # 省略時はPATHのeclipse.exe、次に %LOCALAPPDATA%/Programs/Eclipse とその直下を検索します。
    # Compare_EclipseFolder = 'C:/tools/eclipse'

    # Git取得・DB最新化の結果はレポートに出力。必要な記録は各機能のoutputsに保存します。
    # DB未最新化ならDBの正本収集を省略。失敗・Git/config不一致の場合は比較を止めます。
}
