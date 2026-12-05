$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/ssh-login-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $output|Out-Null
function Assert-Rejected($Action,[string]$Label) {
    $rejected=$false
    try{& $Action|Out-Null}catch{$rejected=$true}
    if(-not $rejected){throw "Accepted invalid SSH settings: $Label"}
}
$secret='unique-ssh-'+[char]39+'"; $%\tail'
$secondSecret='second-ssh-'+[char]39+'"% $\tail'
$base=@{Name='IT1';SshHost='gateway.example.internal';SshPort=2222;SshUser='ssh_operator';SshPassword=$secret;Server='sql';Database='db';User='db_operator';Password='only-db-secret';FileRoots=@{};S3Roots=@{}}
$direct=Get-LinuxSshSettings $base
if($direct.First.Port -ne 2222 -or $null -ne $direct.Second){throw 'Direct SSH selected a second hop.'}
$missing=$base.Clone();$missing.Remove('SshHost');Assert-Rejected {Get-LinuxSshSettings $missing} 'missing SSH host'
$empty=$base.Clone();$empty.SshHost='';Assert-Rejected {Get-LinuxSshSettings $empty} 'empty SSH host'
foreach($data in @(@{Collect_ExpectedHost='removed'},@{Collect_AwsProfile='removed'})){Assert-Rejected {ConvertFrom-EnvironmentConfig $data} 'removed config key'}
$interactive=$base.Clone();$interactive.SshUser='';$interactive.SshPassword=''
$manual=New-SshLoginMacro (Get-LinuxSshSettings $interactive) ('a'*32)
if(-not $manual.Contains('/ask4passwd') -or $manual.Contains('/passwd=')){throw 'Interactive authentication was not retained when credentials were empty.'}
$two=$base.Clone();$two.SecondSshHost='final.example.internal';$two.SecondSshPort=2200;$two.SecondSshUser='final_operator';$two.SecondSshPassword=$secondSecret
$route=Get-LinuxSshSettings $two
if($route.Second.Host -ne $two.SecondSshHost -or $route.Second.Port -ne 2200){throw 'Second-hop SSH settings were lost.'}
$macro=New-SshLoginMacro $route ('b'*32)
if(-not $macro.Contains('/passwd="unique-ssh-') -or -not $macro.Contains('StrictHostKeyChecking=yes') -or -not $macro.Contains('LOGIN2:') -or -not $macro.Contains((ConvertTo-TtlLiteral $secondSecret))){throw 'SSH credentials, host key validation or final-shell verification was lost.'}
foreach($badPort in @(0,65536,'abc','22 /passwd=bad')){$invalid=$base.Clone();$invalid.SshPort=$badPort;Assert-Rejected {Get-LinuxSshSettings $invalid} 'port'}
foreach($badHost in @('-bad','host;touch-file','host name','host:2222')){$invalid=$base.Clone();$invalid.SshHost=$badHost;Assert-Rejected {Get-LinuxSshSettings $invalid} 'host'}
$invalid=$two.Clone();$invalid.SecondSshHost='';Assert-Rejected {Get-LinuxSshSettings $invalid} 'orphaned second-hop credentials'
$invalid=$two.Clone();$invalid.SecondSshUser='';Assert-Rejected {Get-LinuxSshSettings $invalid} 'second-hop password without username'
$invalid=$base.Clone();$invalid.SshPassword="invalid`npassword";Assert-Rejected {Get-LinuxSshSettings $invalid} 'password with newline'
$public=@{Collect_SshHost='gateway';Collect_SshPort=22;Collect_SshUser='u';Collect_SshPassword='p';Collect_SshPrompt='[$] $';Collect_SecondSshHost='final';Collect_SecondSshPort=22;Collect_SecondSshUser='v';Collect_SecondSshPassword='q';Collect_SecondSshPrompt='[#] $'}
$mapped=ConvertFrom-EnvironmentConfig $public
if($mapped.SecondSshPassword -ne 'q' -or $mapped.SshPort -ne 22){throw 'Prefixed SSH config keys were not imported.'}
$plan=@{Schemas=@('dbo');DmlTables=@();FileSetIds=@();S3SetIds=@()}
foreach($entry in @(@{Name='direct';Config=$base;Transport='scp'},@{Name='two-hop';Config=$two;Transport='terminal'})){
    $cfg=$entry.Config
    $context=@{Config=$cfg;OutputDirectory=(Join-Path $output $entry.Name);Plan=$plan;PlanId=('A'*64)}
    $info=@{FileRoots=@{};S3Roots=@{};Name=$cfg.Name}
    $payload=New-LinuxPayload $context @{ddl='SELECT 1;';data='SELECT 1;'} @('ddl','data') $info
    try{
        if([IO.Path]::GetFileName($payload.Runtime) -cnotmatch '^linux-transfer-[a-f0-9]{32}$'){throw 'Linux transfer folder name is incorrect.'}
        $rendered=[IO.File]::ReadAllText($payload.Macro)
        if($rendered -match '__[A-Z_]+__' -or $payload.Transport -ne $entry.Transport){throw 'SSH macro rendering did not preserve the selected route.'}
        $environmentText=[IO.File]::ReadAllText((Join-Path $payload.Payload 'config/IT1.env'))
        if($environmentText.Contains('EXPECTED_HOST=') -or $environmentText.Contains('AWS_PROFILE_NAME=')){throw 'Removed configuration was included in the Linux payload.'}
        if($environmentText.Contains('unique-ssh-') -or $environmentText.Contains('second-ssh-') -or $environmentText.Contains('ssh_operator') -or $environmentText.Contains('final_operator')){throw 'SSH credentials were included in the Linux payload.'}
        if($entry.Transport -eq 'terminal' -and ($rendered -match '(?m)^scpsend ' -or -not $rendered.Contains('MC_UPLOAD_END:'))){throw 'Two-hop route did not use final-terminal upload.'}
        if($entry.Transport -eq 'scp' -and $rendered.Contains('LOGIN2:')){throw 'The direct route executed a second login.'}
    }finally{Remove-LinuxRuntime $payload.Runtime $context.OutputDirectory}
    if(Test-Path -LiteralPath $payload.Runtime){throw 'The Linux transfer folder remained after cleanup.'}
}
Write-Host "PASS: SSH config validation, direct/second-hop login, quoted credentials, interactive fallback and payload credential separation. Fixtures: $output"
