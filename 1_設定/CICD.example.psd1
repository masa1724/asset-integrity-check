@{
    # CICD.psd1にコピーして編集。起動時の-Environment CICDに対応します。

    # ===== 共通設定（Common_：全機能から使用） =====
    # 環境IDはファイル名と一致する半角英字始まりの英数字・_・-。レポートの環境名にも使用します。
    Common_EnvironmentId = 'CICD'
    Common_Platform = 'Windows'
    # CI/CD環境から接続できるSQL Server・DB。収集操作だけを行います。
    Common_DBServer = 'ci-sql'
    Common_DBName = 'AppDb'
    # SQL認証は両方指定。Windows認証は両方空文字。
    Common_DBUser = ''
    Common_DBPassword = ''
    # SQL Serverの証明書を検証せず信頼する場合は $true（sqlcmd -C）。省略時は $false。
    Common_DBTrustServerCertificate = $false

    # ===== 4_環境情報の収集（Collect_） =====
    # WinRM経由でWindowsのDBを収集する場合に設定します。Targetは踏み台で直接収集する場合は省略します。
    # Collect_WinRm = @{
    #     Jump = @{
    #         HostName = 'jump.example.com'
    #         UserName = 'DOMAIN\jump_user'
    #         Password = 'REPLACE_WITH_JUMP_PASSWORD'
    #     }
    #     Target = @{
    #         HostName = 'target.example.com'
    #         UserName = 'DOMAIN\collector'
    #         Password = 'REPLACE_WITH_TARGET_PASSWORD'
    #     }
    # }
    # HTTPSリスナーには接続先ごとに UseSSL = $true を指定します。標準以外のポートでは Port も指定します。
    # 空の起点は点検対象外です。Windows収集はDBのみです。
    Collect_FileRoots = @{}
    Collect_S3Roots = @{}
    # スキーマ・DMLテーブルは、収集時に同じ1_設定配下のLOCAL.psd1から読み取ります。

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_ReportOrder = 10 # 環境列の順序。小さい順、同じ値なら環境ID順。
}
