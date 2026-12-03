@{
    # IT2.psd1にコピーして編集。環境追加時も同じ方式のconfigをコピーできます。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_Name = 'IT2' # コピー先のファイル名と一致させます。
    Common_Role = 'Target'
    Common_Platform = 'Linux'
    # RHELから接続できるSQL Server・DB。収集操作だけを行います。
    Common_Server = 'it2-sql'
    Common_Database = 'AppDb'
    # SQL認証は両方指定。統合認証は両方空文字（RHELのKerberos設定が必要）。
    Common_User = 'check_reader'
    Common_Password = 'REPLACE_WITH_DB_PASSWORD'

    # ===== 4_環境情報の収集（Collect_） =====
    # 収集対象。falseなら収集せずExcelで点検対象外。両方falseならDBのみ収集。
    Collect_FileEnabled = $true
    Collect_S3Enabled = $true
    # Tera Term 5のttermpro.exe。空なら標準インストール先を探します。
    Collect_TeraTermPath = ''
    # SSH接続先。省略すればExpectedHostを使用。SSH認証はTera Termで行います。
    Collect_SshHost = 'it2.example.internal'
    # RHELのhostname -fの出力と完全一致させます。
    Collect_ExpectedHost = 'it2.example.internal'
    # キーはLOCALのCompare_FileSets / Compare_S3SetsのId。配置先だけ環境ごとに変更します。
    Collect_FileRoots = @{ app='/opt/app' }
    # バケット・プレフィックスは環境別。URIの末尾/は必須。
    Collect_S3Roots = @{ assets='s3://example-it2/assets/' }
    # 空文字ならAWS CLIの標準認証を使用します。
    Collect_AwsProfile = ''

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_DisplayName = 'IT2環境' # コピー先環境のExcel表示名。
    Compare_ReportOrder = 30 # Excelの環境列を小さい順に並べます。
}
