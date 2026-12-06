@{
    # IT2.psd1にコピーして編集。環境追加時も同じ方式のconfigをコピーできます。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_EnvironmentId = 'IT2' # コピー先のファイル名と一致させます。Excelの環境名にも使用します。
    Common_Platform = 'Linux'
    # Linuxから接続できるSQL Server・DB。収集操作だけを行います。
    Common_DBServer = 'it2-sql'
    Common_DBName = 'AppDb'
    # SQL認証は両方指定。統合認証は両方空文字（LinuxのKerberos設定が必要）。
    Common_DBUser = 'app_user'
    Common_DBPassword = 'REPLACE_WITH_DB_PASSWORD'
    # SQL Serverの証明書を検証せず信頼する場合は $true（sqlcmd -C）。省略時は $false。
    Common_DBTrustServerCertificate = $false

    # ===== 4_環境情報の収集（Collect_） =====
    # DB認証とは別のSSH認証。両方設定すれば自動ログインします。
    # パスワードを空にすれば、Tera Termの認証画面で入力・公開鍵等を選択します。
    Collect_SshUser = 'app_user'
    Collect_SshPassword = 'REPLACE_WITH_SSH_PASSWORD'
    # SSH接続先。二段階SSHでは1段目の中継Linuxを指定します。
    Collect_SshHost = 'it2.example.internal'
    # キーは比較ID。照合する起点には環境間で同じIDを使います。
    # この環境にだけあるIDも収集します。
    # 起点配下のファイルと、空フォルダを含むフォルダの有無を収集します。@{}ならFILEは点検対象外です。
    # Recursiveはこの環境・このIdにだけ適用。falseなら直下のみ。省略・文字列指定はtrueです。
    # 直下のみの例：@{ app=@{ Path='/opt/app'; Recursive=$false } }
    Collect_FileRoots = @{ app='/opt/app' }
    # IT1 の app-*.jar と同じ照合名にします。配置先の異なるジョブは jobs という比較IDで対応させます。
    # Collect_FileRoots = @{
    #     app  = @{ Path='/opt/app'; PathAliases=@{ 'lib/service-*.jar'='lib/app.jar' }; ExcludeFiles=@('draft.txt'); ExcludeFolders=@('batch-jobs') }
    #     jobs = '/opt/app/batch-jobs'
    # }
    # バケット・プレフィックスは環境別。URIの末尾/は必須。
    # S3の認証は、収集先LinuxのAWS CLI標準設定を使用します。
    # falseでも起点自身と直下の末尾/オブジェクトは対象。下位のオブジェクトは取得しません。
    Collect_S3Roots = @{ assets='s3://example-it2/assets/' }
    # ExcludeObjects は個別の相対キー、ExcludePrefixes は配下も含みます。
    # Collect_S3Roots = @{
    #     assets = @{ Path='s3://example-it2/assets/'; PathAliases=@{ 'package-*.zip'='release.zip' }; ExcludeObjects=@('draft.txt'); ExcludePrefixes=@('batch-jobs/') }
    #     jobs   = 's3://example-it2/assets/batch-jobs/'
    # }

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_ReportOrder = 30 # Excelの環境列を小さい順に並べます。

    # ===== 追加設定（必要な場合だけコメントを外す） =====
    # 二段階SSHでは、上のCollect_SshHostを中継先（例：gateway.example.internal）へ変更します。
    # Collect_SecondSshHost = 'it2.example.internal'
    # Collect_SecondSshUser = 'app_user'
    # Collect_SecondSshPassword = 'REPLACE_WITH_SECOND_SSH_PASSWORD'
    # SSHポートは省略時22。Tera Termは標準インストール先を検索します。
    # Collect_SshPort = 2222
    # Collect_TeraTermPath = 'C:/Program Files/teraterm5/ttermpro.exe'
}
