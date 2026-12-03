@{
    # LOCAL.psd1にコピーして編集。環境ごとに1ファイルです。
    # 最上位キーは機能別のプレフィックスで区別します。配列・連想配列の中のキーは共通です。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_Name = 'LOCAL' # ファイル名と一致する環境ID。LOCALは比較元専用です。
    Common_Role = 'Reference'
    Common_Platform = 'Windows'
    # ローカルSQL Serverのみ。例：localhost、.\SQLEXPRESS、(localdb)\MSSQLLocalDB
    Common_Server = 'localhost'
    # 最新化のたびに削除・再作成します。既存テーブル・データはすべて消えます。
    # 比較専用DB名を指定します。master等のシステムDBは指定できません。
    Common_Database = 'AppDb_Reference'
    # SQL認証は両方指定。Windows認証は両方空文字。都度入力はしません。
    # DBの削除・作成と適用SQLに必要な権限を持つアカウントを指定します。
    Common_User = ''
    Common_Password = ''

    # ===== 2_Git資材の取得（Git_） =====
    # URLから取得する場合だけ設定。取得の実行.cmdでclone/pullします。
    # 取得先：2_Git資材の取得/outputs/<Folder>。各outputsはGit管理対象外です。
    # Branchは必須。Commit未指定・空・HEADならpull後のブランチ最新HEAD。
    # ハッシュ指定なら、そのブランチに含まれる指定コミットへ切り替えます。
    # 同期時は管理先のローカル変更・未追跡・無視されたファイルを破棄します。
    Git_Sources = @(
        # @{ Folder='shell'; Url='https://example.com/team/shell.git'; Branch='main'; Commit='' }
        # @{ Folder='python'; Url='https://example.com/team/python.git'; Branch='release'; Commit='HEAD' }
        # @{ Folder='database'; Url='https://example.com/team/database.git'; Branch='main'; Commit='' }
    )

    # ===== 3_ローカルDB最新化（LocalDb_） =====
    # DBに適用するSQL資材のGitルート。configのあるフォルダからの相対パス、または絶対パス。
    LocalDb_GitRoot = '../2_Git資材の取得/outputs/database'
    # 空なら既存DBの照合順序を維持。初回はSQL Server既定値。固定例：Japanese_CI_AS
    LocalDb_DatabaseCollation = ''
    # Gitルートからの相対パス。Gitの確定コミットにあるSQLをDDL→DMLの順に適用します。
    # 空DBから構築できるSQL一式を指定。毎回再作成するので通常のCREATE/INSERTで構いません。
    # 区分を省略するなら空配列@()。両区分空はエラーです。
    LocalDb_UpdateScripts = @{
        DDL = @('database/ddl/refresh.sql')
        DML = @('database/dml/refresh.sql')
    }

    # ===== 4_環境情報の収集（Collect_：全環境共通の収集範囲） =====
    # 収集時はLOCAL.psd1から参照します。収集用資材にLOCAL.psd1を含めてください。
    Collect_Schemas = @('dbo')
    # 登録済みの全行が対象。除外する列だけ指定。@()なら全列を比較します。
    # Schema / Table / ExcludeColumnsは、この配列内の項目なのでプレフィックス不要です。
    # 除外列名は大文字小文字まで一致させます。
    Collect_DmlTables = @(
        @{ Schema='dbo'; Table='CodeMaster'; ExcludeColumns=@('UpdatedAt', 'UpdatedBy') }
    )

    # ===== 5_比較レポート作成（Compare_） =====
    # trueなら比較時にローカルDB・指定フォルダも収集。環境間だけを比較するならfalse。
    Compare_CollectLocal = $true
    # 差分詳細シートに表示する上限行数（1資材・比較先あたり、削除行＋追加行）。1～2000、未指定は200。
    # 上限を超える場合は、実行.cmdが自動出力する参照ファイルへの案内を表示します。
    Compare_DiffMaxLines = 200
    # SourcePathはconfig起点の相対パス、または絶対パス。フォルダ内の実ファイルを比較します。
    # Git管理・コミット済みかは検査しません。シェル・Pythonで別リポジトリでも指定できます。
    # Idは英小文字始まりの英小文字・数字・_。対象環境のCollect_FileRootsのキーと合わせます。
    # 例：@{ Id='python'; SourcePath='C:/work/python-repo/src' }
    Compare_FileSets = @(@{ Id='app'; SourcePath='../2_Git資材の取得/outputs/shell/scripts' })
    # S3比較元のIdは対象環境のCollect_S3Rootsと合わせます。
    # Markersは期待する0byte・末尾/オブジェクト（プレフィックス相対）。
    # @()ならマーカーなし。@('', 'logs/')ならプレフィックス自体とlogs/の存在を期待します。
    # Git上の通常ディレクトリとは別に指定します。
    Compare_S3Sets = @(@{ Id='assets'; SourcePath='../2_Git資材の取得/outputs/assets'; Markers=@() })

    # Git取得・DB最新化の結果はレポートに出力。必要な記録は各機能のoutputsに保存します。
    # DB未最新化ならDBの正本収集を省略。失敗・Git/config不一致の場合は比較を止めます。
}
