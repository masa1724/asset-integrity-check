@{
    # CICD.psd1にコピーして編集。起動時の-Environment CICDに対応します。

    # ===== 共通設定（Common_：全機能から使用） =====
    # 環境IDはファイル名と一致する半角英字始まりの英数字・_・-。
    Common_Name = 'CICD'
    Common_Role = 'Target'
    Common_Platform = 'Windows'
    # CI/CD環境から接続できるSQL Server・DB。収集操作だけを行います。
    Common_Server = 'ci-sql'
    Common_Database = 'AppDb'
    # SQL認証は両方指定。Windows認証は両方空文字。
    Common_User = ''
    Common_Password = ''

    # ===== 4_環境情報の収集（Collect_） =====
    # Windows収集はDBのみのため両方false。Excelでは点検対象外（グレー）にします。
    Collect_FileEnabled = $false
    Collect_S3Enabled = $false
    # スキーマ・DMLテーブルはLOCAL.psd1のCollect_セクションから配布時に組み込みます。

    # ===== 5_比較レポート作成（Compare_） =====
    Compare_DisplayName = 'CICD' # Excelの環境名。日本語も使用可能。
    Compare_ReportOrder = 10 # 環境列の順序。小さい順、同じ値なら環境ID順。
}
