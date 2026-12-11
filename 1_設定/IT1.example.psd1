@{
    # IT1.psd1にコピーして編集。起動時の-Environment IT1に対応します。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_EnvironmentId = 'IT1' # ファイル名と一致する環境ID。レポートの環境名にも使用します。
    Common_Platform = 'Linux'
    # Linuxから接続できるSQL Server・DB。収集操作だけを行います。
    Common_DBServer = 'it1-sql'
    Common_DBName = 'AppDb'
    # SQL認証は両方指定。統合認証は両方空文字（LinuxのKerberos設定が必要）。
    Common_DBUser = 'app_user'
    Common_DBPassword = 'REPLACE_WITH_DB_PASSWORD'
    # SQL Serverの証明書を検証せず信頼する場合は $true（sqlcmd -C）。省略時は $false。
    Common_DBTrustServerCertificate = $false

    # ===== 4_環境情報の収集（Collect_） =====
    # SSHのパスワードは実行時に入力するか、実環境の設定ファイルに指定します。
    Collect_SshUser = 'app_user'
    # SSH接続先。二段階SSHでは1段目の中継Linuxを指定します。
    Collect_SshHost = 'it1.example.internal'
    # キーは比較ID、値はLinuxの絶対パス。照合する起点には環境間で同じIDを使います。
    # この環境にだけあるIDも収集します。例：@{ app='/opt/app'; logs='/var/log/app' }
    # 起点配下のファイルと、空フォルダを含むフォルダの有無を収集します。@{}ならFILEは点検対象外です。
    # Recursiveはこの環境・このIdにだけ適用。falseなら直下のみ。省略・文字列指定はtrueです。
    # 直下のみの例：@{ app=@{ Path='/opt/app'; Recursive=$false } }
    Collect_FileRoots = @{ app='/opt/app' }
    # ファイル名の * は同じフォルダ内で照合します。照合名は IT2 でも lib/app.jar にそろえます。
    # IncludeFiles / ExcludeFiles はファイル単位、IncludeFolders / ExcludeFolders は配下も含みます。
    # いずれも実際の相対パスで指定し、両方に該当した場合は Exclude を優先します。
    # Collect_FileRoots = @{
    #     app  = @{ Path='/opt/app'; PathAliases=@{ 'lib/app-*.jar'='lib/app.jar' }; ExcludeFiles=@('draft.txt'); ExcludeFolders=@('jobs') }
    #     jobs = '/opt/app/jobs'
    # }
    # 比較IDごとに、この環境のバケット・プレフィックスを指定。URIの末尾/は必須。
    # S3の認証は、収集先LinuxのAWS CLI標準設定を使用します。
    # falseでも起点自身と直下の末尾/オブジェクトは対象。下位のオブジェクトは取得しません。
    Collect_S3Roots = @{ assets='s3://example-it1/assets/' }
    # ExcludeObjects は個別の相対キー、ExcludePrefixes は配下も含みます。logs/ だけの除外は ExcludeObjects で指定します。
    # Collect_S3Roots = @{
    #     assets = @{ Path='s3://example-it1/assets/'; PathAliases=@{ 'release-*.zip'='release.zip' }; ExcludeObjects=@('draft.txt'); ExcludePrefixes=@('jobs/') }
    #     jobs   = 's3://example-it1/assets/jobs/'
    # }
    # ZIPを1つだけ取得してIT2と同じ照合名にする例。IncludePrefixes なら配下をまとめて取得します。
    # Collect_S3Roots = @{
    #     release = @{ Path='s3://example-it1/releases/'; IncludeObjects=@('2026/12/app-it1.zip'); PathAliases=@{ '2026/12/app-it1.zip'='app.zip' } }
    # }

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_ReportOrder = 20 # 環境列を小さい順に並べます。

    # ===== 追加設定（必要な場合だけコメントを外す） =====
    # 実行時の入力を省く場合は、実環境の設定ファイルにSSHパスワードを指定します。
    # Collect_SshPassword = 'REPLACE_WITH_SSH_PASSWORD'
    # 非対話のSSHで sqlcmd を検出できない場合は、収集先Linux上の絶対パスを指定します。
    # Collect_SqlcmdPath = '/opt/mssql-tools18/bin/sqlcmd'
    # Glueのジョブ名一覧は、Linuxで標準出力に1行1ジョブ名を出すコマンドで取得します。
    # Collect_Glue = @{
    #     JobNamesCommand = "aws glue list-jobs --query 'JobNames[]' --output text | tr '\t' '\n'"
    # }
    # 環境間で名前が異なる場合は JobNamesCommand から 実ジョブ名,比較用名称 を1行につき1件出力します。
    # コマンド例は "printf '%s\n' 'it1-sales-daily,sales-daily'" です。
    # 二段階SSHでは、上のCollect_SshHostを中継先（例：gateway.example.internal）へ変更します。
    # 二段階SSHを行う場合だけ、2段目の接続先とユーザー名を指定します。
    # Collect_SecondSshHost = 'it1.example.internal'
    # Collect_SecondSshUser = 'app_user'
    # Collect_SecondSshPassword = 'REPLACE_WITH_SECOND_SSH_PASSWORD'
    # 標準以外の設定を使用する場合。SSHポートは省略時22です。
    # Collect_SshPort = 2222
}
