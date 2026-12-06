function Get-LinuxSshSettings($Config) {
    $hops = @()
    foreach ($prefix in @('Ssh', 'SecondSsh')) {
        $hostName = [string]$Config[$prefix + 'Host']
        $user = [string]$Config[$prefix + 'User']
        $portValue = $Config[$prefix + 'Port']
        if (-not $hostName) {
            if ($prefix -eq 'SecondSsh' -and -not $user -and -not [string]$Config[$prefix + 'Password']) { continue }
            throw "このSSH接続には Collect_$($prefix)Host の指定が必要です。"
        }
        $address = $null
        if ($hostName -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z' -and
            ($hostName -cnotmatch '\A[0-9A-Fa-f:.]+\z' -or -not [Net.IPAddress]::TryParse($hostName, [ref]$address))) {
            throw "Collect_$($prefix)Host にはホスト名またはIPアドレスを指定してください。ポートは個別に設定します。"
        }
        if ($address) { $hostName = $address.ToString() }
        $port = 22
        if ($null -ne $portValue -and ([string]$portValue -notmatch '\A[0-9]+\z' -or
            -not [int]::TryParse([string]$portValue, [ref]$port) -or $port -lt 1 -or $port -gt 65535)) {
            throw "Collect_$($prefix)Port には1～65535を指定してください。"
        }
        if ($user -and $user -cnotmatch '\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z') {
            throw "Collect_$($prefix)User のSSHユーザー名が無効です。"
        }
        $hops += @{Host=$hostName.ToLowerInvariant(); Port=$port; User=$user; Password=$null}
    }
    return @{First=$hops[0]; Second=$(if ($hops.Count -eq 2) { $hops[1] } else { $null })}
}

function Read-LinuxSshCredentials($Settings, $Config) {
    $hops = [ordered]@{Ssh=$Settings.First; SecondSsh=$Settings.Second}
    foreach ($prefix in $hops.Keys) {
        $hop = $hops[$prefix]
        if ($null -eq $hop) { continue }
        $passwordKey = $prefix + 'Password'
        $password = [string]$Config[$passwordKey]
        if ($password) {
            if (-not $hop.User) {
                throw "Collect_$passwordKey を指定する場合は Collect_$($prefix)User も設定してください。"
            }
            if ($password -match '[\x00\r\n]' -or [Text.Encoding]::UTF8.GetByteCount($password) -gt 1023) {
                throw "Collect_$passwordKey には NUL や改行を含まない、UTF-8で1023バイト以下の値を指定してください。"
            }
            $hop.Password = ConvertTo-SecureString -String $password -AsPlainText -Force
            continue
        }
        $endpoint = "$($hop.Host):$($hop.Port)"
        if (-not $hop.User) {
            $hop.User = Read-Host "SSH ユーザー名 ($endpoint)"
            if ($hop.User -cnotmatch '\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z') {
                throw "SSHユーザー名が無効です: $endpoint"
            }
        }
        $hop.Password = Read-Host "SSH パスワード ($($hop.User)@$endpoint、公開鍵を使う場合は空欄)" -AsSecureString
    }
    if ($Settings.Second -and $Settings.First.Password.Length -and $Settings.Second.Password.Length -and
        $Settings.First.User -ceq $Settings.Second.User -and $Settings.First.Host -ceq $Settings.Second.Host) {
        throw '同じユーザー名とホスト名のパスワード要求を区別できません。'
    }
}

function Write-LinuxSshConfig($Settings, [string]$Path) {
    $target = if ($Settings.Second) { $Settings.Second } else { $Settings.First }
    $lines = @()
    foreach ($entry in @(@{Alias='aic-target'; Hop=$target}, @{Alias='aic-relay'; Hop=$Settings.First})) {
        if ($entry.Alias -eq 'aic-relay' -and -not $Settings.Second) { continue }
        $hop = $entry.Hop
        $lines += @('Host ' + $entry.Alias; '    HostName ' + $hop.Host; '    User ' + $hop.User; '    Port ' + $hop.Port)
        if ($hop.Password.Length) { $lines += '    PreferredAuthentications password' }
        else { $lines += '    PreferredAuthentications publickey' }
        if ($entry.Alias -eq 'aic-target' -and $Settings.Second) { $lines += '    ProxyJump aic-relay' }
    }
    $lines += @(
        'Host aic-target aic-relay', '    StrictHostKeyChecking yes', '    UpdateHostKeys no',
        '    ConnectTimeout 30', '    NumberOfPasswordPrompts 1',
        '    ServerAliveInterval 15', '    ServerAliveCountMax 3'
    )
    Write-Utf8 $Path $lines
}

function ConvertTo-OpenSshArgument([string]$Value) {
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    '"' + ($escaped -replace '(\\+)$', '$1$1') + '"'
}

function New-LinuxAskPass([string]$Path) {
    $source = Join-Path $collectionRoot '5_共通処理/SshAskPass.cs'
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Add-Type -Path $source -OutputType ConsoleApplication -OutputAssembly $Path
        return
    }
    # PowerShell 7 can compile libraries, while Windows PowerShell can emit the executable.
    $command = '& { Add-Type -Path ''' + $source.Replace("'", "''") +
        ''' -OutputType ConsoleApplication -OutputAssembly ''' + $Path.Replace("'", "''") + ''' -ErrorAction Stop }'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $desktopPowerShell = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
    & $desktopPowerShell -NoProfile -EncodedCommand $encoded
    if ($LASTEXITCODE -ne 0) { throw 'SSH_ASKPASS の補助プログラムを作成できませんでした。' }
}

function Start-LinuxSshProcess($Connection, [string]$Executable, [string[]]$Arguments, [switch]$ControlChannel) {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $Executable
    $start.Arguments = ($Arguments | ForEach-Object { ConvertTo-OpenSshArgument $_ }) -join ' '
    $start.WorkingDirectory = $Connection.Directory
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $ControlChannel
    $start.RedirectStandardOutput = $ControlChannel
    $environment = $start.EnvironmentVariables
    $environment['SSH_ASKPASS'] = $Connection.AskPass
    $environment['SSH_ASKPASS_REQUIRE'] = 'force'
    $environment.Remove('SSH_ASKPASS_PROMPT')
    try {
        foreach ($slot in @('First', 'Second')) {
            $hop = $Connection.Settings[$slot]
            $environment.Remove('ASSET_CHECK_' + $slot + '_LOGIN')
            $environment.Remove('ASSET_CHECK_' + $slot + '_PASSWORD')
            if ($null -eq $hop -or -not $hop.Password.Length) { continue }
            $environment['ASSET_CHECK_' + $slot + '_LOGIN'] = "$($hop.User)@$($hop.Host)"
            $environment['ASSET_CHECK_' + $slot + '_PASSWORD'] = [Net.NetworkCredential]::new('', $hop.Password).Password
        }
        [Diagnostics.Process]::Start($start)
    } finally {
        $environment.Remove('ASSET_CHECK_First_PASSWORD')
        $environment.Remove('ASSET_CHECK_Second_PASSWORD')
    }
}
