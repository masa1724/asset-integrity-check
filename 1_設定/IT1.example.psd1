@{
    # IT1.psd1にコピーして編集。起動時の-Environment IT1に対応します。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_Name = 'IT1' # ファイル名と一致する環境ID。
    Common_Role = 'Target'
    Common_Platform = 'Linux'
    # RHELから接続できるSQL Server・DB。収集操作だけを行います。
    Common_Server = 'it1-sql'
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
    Collect_SshHost = 'it1.example.internal'
    # RHELのhostname -fの出力と完全一致させます。接続先の取り違え防止です。
    Collect_ExpectedHost = 'it1.example.internal'
    # LOCALのCompare_FileSetsのIdに対するRHELの絶対ディレクトリ。
    Collect_FileRoots = @{ app='/opt/app' }
    # LOCALのCompare_S3SetsのIdに対する配置先。URIの末尾/は必須。
    Collect_S3Roots = @{ assets='s3://example-it1/assets/' }
    # 既存AWS CLIプロファイル名。空なら標準の認証情報チェーン。
    Collect_AwsProfile = ''

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_DisplayName = 'IT1環境'
    Compare_ReportOrder = 20 # Excelの環境列を小さい順に並べます。
}
