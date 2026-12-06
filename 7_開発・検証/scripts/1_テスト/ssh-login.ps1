param()
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
$collection=Join-Path $root '4_環境情報の収集/scripts/5_共通処理'
. (Join-Path $collection 'SshLogin.ps1')

function Assert-Rejected([scriptblock]$Action, [string]$Case) {
    try { & $Action } catch { return }
    throw "Invalid SSH settings accepted: $Case"
}

$settings=Get-LinuxSshSettings @{SshHost='GATEWAY.example.invalid';SshPort=2222;SshUser='relay';SshPassword='fixture-password'}
if ($settings.First.Host -cne 'gateway.example.invalid' -or $settings.First.Port -ne 2222 -or
    $settings.Second -or $null -ne $settings.First.Password) { throw 'Incorrect direct SSH settings.' }
foreach ($port in @(0,65536,'22 junk')) {
    Assert-Rejected {Get-LinuxSshSettings @{SshHost='gateway.example.invalid';SshPort=$port}} 'port'
}
foreach ($hostName in @('-bad','host;command','host name','host:22')) {
    Assert-Rejected {Get-LinuxSshSettings @{SshHost=$hostName}} 'host'
}
Assert-Rejected {Get-LinuxSshSettings @{SshHost='gateway.example.invalid';SecondSshUser='collector'}} 'missing second host'
Assert-Rejected {Get-LinuxSshSettings @{SshHost='gateway.example.invalid';SecondSshPassword='fixture-password'}} 'password without second host'
Assert-Rejected {Get-LinuxSshSettings @{SshHost='gateway.example.invalid';SshUser='invalid user'}} 'invalid user'
$ipv6 = Get-LinuxSshSettings @{SshHost='::1';SshUser='collector'}
if ($ipv6.First.Host -cne '::1' -or $ipv6.First.Port -ne 22) { throw 'IPv6 or default port changed.' }

$work=Join-Path (Join-Path $root '7_開発・検証/outputs') ('ssh-login-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$native=(Get-Command ssh.exe -CommandType Application | Select-Object -First 1).Source
try {
    $configFile=Join-Path $work 'IT1.psd1'
    Write-Utf8 $configFile @'
@{
    Collect_SshHost = 'gateway.example.invalid'
    Collect_SshUser = 'relay'
    Collect_SshPassword = ' fixture''s $password '
    Collect_SecondSshHost = 'target.example.invalid'
    Collect_SecondSshUser = 'collector'
    Collect_SecondSshPassword = 'second-fixture'
}
'@
    $fromFile=Import-EnvironmentConfigData $configFile
    $resolved=Get-LinuxSshSettings $fromFile
    try {
        & {
            function Read-Host { throw 'File-configured SSH users and passwords should never prompt.' }
            Read-LinuxSshCredentials $resolved $fromFile
        }
        if ([Net.NetworkCredential]::new('', $resolved.First.Password).Password -cne ' fixture''s $password ' -or
            [Net.NetworkCredential]::new('', $resolved.Second.Password).Password -cne 'second-fixture') {
            throw 'The environment file did not load both passwords verbatim.'
        }
    } finally {
        foreach ($hop in @($resolved.First, $resolved.Second)) {
            if ($hop.Password) { $hop.Password.Dispose() }
        }
    }
    $settings.First.Password=[Security.SecureString]::new()
    $config=Join-Path $work 'ssh_config'
    Write-LinuxSshConfig $settings $config
    $result=& $native -T -G -F $config aic-target
    if ($LASTEXITCODE -ne 0 -or 'hostname gateway.example.invalid' -cnotin $result -or
        'port 2222' -cnotin $result -or 'preferredauthentications publickey' -cnotin $result -or
        $result -cmatch '^proxyjump ') { throw 'Incorrect effective SSH options for the direct connection.' }

    $settings.Second=@{Host='target.example.invalid';User='collector';Port=2200;Password=(ConvertTo-SecureString 'dummy' -AsPlainText -Force)}
    Write-LinuxSshConfig $settings $config
    $result=& $native -T -G -F $config -oBatchMode=no -obatchmode=yes aic-target
    foreach ($expected in @('proxyjump aic-relay','hostname target.example.invalid','user collector','port 2200',
        'preferredauthentications password','stricthostkeychecking true','batchmode no')) {
        if ($expected -cnotin $result) { throw "Incorrect effective second-hop SSH option: $expected" }
    }
    $result=& $native -T -G -F $config aic-relay
    if ('hostname gateway.example.invalid' -cnotin $result -or 'preferredauthentications publickey' -cnotin $result) {
        throw 'Incorrect effective relay SSH options.'
    }
    'PASS: direct and jump-host SSH configuration, file-provided passwords, endpoint validation and public-key mode'
} finally {
    if ($settings.First.Password) { $settings.First.Password.Dispose() }
    if ($settings.Second) { $settings.Second.Password.Dispose() }
    [IO.File]::Delete((Join-Path $work 'ssh_config'))
    [IO.File]::Delete((Join-Path $work 'IT1.psd1'))
    [IO.Directory]::Delete($work)
}
