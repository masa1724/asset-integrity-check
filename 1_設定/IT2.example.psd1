@{
    # IT2.psd1にコピーして編集。環境追加時も同じ方式のconfigをコピーできます。

    # ===== 共通設定（Common_：全機能から使用） =====
    Common_Name = 'IT2' # コピー先のファイル名と一致させます。
    Common_Role = 'Target'
    Common_Platform = 'Linux'
    # Linuxから接続できるSQL Server・DB。収集操作だけを行います。
    Common_Server = 'it2-sql'
    Common_Database = 'AppDb'
    # SQL認証は両方指定。統合認証は両方空文字（LinuxのKerberos設定が必要）。
    Common_User = 'app_user'
    Common_Password = 'REPLACE_WITH_DB_PASSWORD'

    # ===== 4_環境情報の収集（Collect_） =====
    # 収集対象。falseなら収集せずExcelで点検対象外。両方falseならDBのみ収集。
    Collect_FileEnabled = $true
    Collect_S3Enabled = $true
    # Tera Term 5のttermpro.exe。空なら標準インストール先を探します。
    Collect_TeraTermPath = ''
    # 1段目のSSH接続先。1段構成なら収集先、2段構成なら中継Linuxを指定します。
    # 省略・空文字ならExpectedHostを使用します。
    Collect_SshHost = 'it2.example.internal'
    Collect_SshPort = 22
    # DB認証とは別のSSH認証。両方設定すれば自動ログインします。
    # パスワードを空にすれば、Tera Termの認証画面で入力・公開鍵等を選択します。
    Collect_SshUser = 'app_user'
    Collect_SshPassword = 'REPLACE_WITH_SSH_PASSWORD'
    # ログイン後のシェルプロンプトを待つ正規表現。通常は変更不要です。
    Collect_SshPrompt = '[#$>] ?$'
    # ===== 2段目のSSH接続（不要ならHost・User・Passwordを空にする） =====
    # 設定した場合だけ1段目のLinuxから追加SSH。例: 'it2.example.internal'
    Collect_SecondSshHost = ''
    Collect_SecondSshPort = 22
    Collect_SecondSshUser = ''
    # 空ならLinuxのSSHで認証します。設定時はUserも必須です。
    Collect_SecondSshPassword = ''
    Collect_SecondSshPrompt = '[#$>] ?$'
    # ===== 最終接続先での収集 =====
    # 最終的な収集先Linuxのhostname -fと完全一致させます。1段目の名前ではありません。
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
