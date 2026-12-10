$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')

$testRoot=Join-Path $root ('7_開発・検証/outputs/winrm-test-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $testRoot 'config'
$returned=Join-Path $testRoot 'returned'
New-Item -ItemType Directory -Force -Path $configs | Out-Null
$encoding=[Text.UTF8Encoding]::new($true)
[IO.File]::WriteAllText((Join-Path $configs 'LOCAL.psd1'),"@{ Common_EnvironmentId='LOCAL'; Collect_Schemas=@('dbo'); Collect_DmlTables=@(@{ Table='CodeMaster' }) }",$encoding)
$cfg=Import-EnvironmentConfigData (Join-Path $root '1_設定/CICD.example.psd1')
$cfg.User='db-user'
$cfg.Password='db-password'
$cfg.WinRm=@{
    Jump=@{HostName='test-jump';UserName='jump-user';Password='jump-password';UseSSL=$true}
    Target=@{HostName='test-target';UserName='target-user';Password='target-password';Port=9185}
}

function New-PSSession {
    [CmdletBinding()]
    param($ComputerName,$Port,[switch]$UseSSL,[pscredential]$Credential)
    $session=[pscustomobject]@{HostName=$ComputerName;Temp=Join-Path $testRoot $ComputerName}
    New-Item -ItemType Directory -Force -Path $session.Temp | Out-Null
    $script:connections+=@("$($script:activeHost)>$ComputerName/$Port/$($UseSSL.IsPresent)/$($Credential.UserName)")
    if($Credential.GetNetworkCredential().Password -cne ($Credential.UserName -replace '-user$','-password')){throw 'Incorrect WinRM password.'}
    $session
}

function Invoke-Command {
    [CmdletBinding()]
    param($Session,[scriptblock]$ScriptBlock,[object[]]$ArgumentList)
    $oldHost=$script:activeHost
    $oldTemp=$env:TEMP
    $oldTmp=$env:TMP
    try{
        $script:activeHost=$Session.HostName
        $env:TEMP=$Session.Temp
        $env:TMP=$Session.Temp
        & $ScriptBlock @ArgumentList
    }finally{
        $script:activeHost=$oldHost
        $env:TEMP=$oldTemp
        $env:TMP=$oldTmp
    }
}

function Copy-Item {
    [CmdletBinding()]
    param([string]$LiteralPath,[string]$Destination,$FromSession)
    if((Split-Path -Parent $LiteralPath) -cne $FromSession.Temp){throw 'The wrong remote session was used to retrieve the ZIP.'}
    $script:copies+=@("$($FromSession.HostName)>$script:activeHost")
    Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination
    if($script:corruptTransfer -and $script:activeHost -ceq 'local'){[IO.File]::AppendAllText($Destination,'fixture corruption')}
}

function Remove-PSSession {
    [CmdletBinding()]
    param($Session)
    $script:closed+=@($Session.HostName)
}

function sqlcmd {
    $script:sqlHosts+=@($script:activeHost)
    if($env:SQLCMDPASSWORD -cne 'db-password' -or $args[[Array]::IndexOf($args,'-U')+1] -cne 'db-user'){
        throw 'The configured SQL login did not reach the execution host.'
    }
    Write-Utf8 $args[[Array]::IndexOf($args,'-o')+1] $records
    $global:LASTEXITCODE=0
}

$records=@(New-DataFixture)
$configPath=Join-Path $configs 'CICD.psd1'
$script:activeHost='local'
foreach($scenario in @('two-hops','damaged-zip','one-hop')){
    $script:connections=@()
    $script:copies=@()
    $script:closed=@()
    $script:sqlHosts=@()
    $script:corruptTransfer=$scenario -ceq 'damaged-zip'
    $twoHops=$scenario -cne 'one-hop'
    if(-not $twoHops){$cfg.WinRm.Remove('Target')}
    [IO.File]::WriteAllText($configPath,(ConvertTo-EnvironmentConfigText $cfg),$encoding)
    $outputDirectory=Join-Path $returned $scenario
    $result=$null
    try{$result=Invoke-EnvironmentCollection CICD $configs $outputDirectory}
    catch{if(-not $script:corruptTransfer -or $_.Exception.Message -notmatch 'SHA-256'){throw}}
    $files=@(Get-ChildItem -LiteralPath $outputDirectory -File -Force)
    if($script:corruptTransfer){
        if($result -or $files.Count){throw 'The damaged transfer left a published or partial ZIP.'}
    }else{
        if($files.Count -ne 1 -or $files[0].FullName -cne $result){throw 'Expected exactly one completed ZIP.'}
        $snapshot=Read-SnapshotDocument (Read-ArchiveSnapshot $result)
        if($snapshot.Metadata.Environment -cne 'CICD' -or $records[0] -cnotin $snapshot.RecordLines){throw 'Invalid returned snapshot.'}
    }
    $expectedConnections='local>test-jump/5986/True/jump-user'
    $expectedCopies='test-jump>local'
    $expectedClosed='test-jump'
    $executionHost='test-jump'
    if($twoHops){
        $expectedConnections+=',test-jump>test-target/9185/False/target-user'
        $expectedCopies='test-target>test-jump,'+$expectedCopies
        $expectedClosed='test-target,'+$expectedClosed
        $executionHost='test-target'
    }
    if(($script:connections -join ',') -cne $expectedConnections -or ($script:copies -join ',') -cne $expectedCopies -or
        ($script:closed -join ',') -cne $expectedClosed -or ($script:sqlHosts -join ',') -cne "$executionHost,$executionHost"){
        throw "Unexpected connection, collection, or transfer sequence for $scenario."
    }
    if(@(Get-ChildItem -Path (Join-Path $testRoot 'test-*') -Filter '*.zip' -File).Count){throw 'A remote ZIP was left behind.'}
    Write-Host "PASS: WinRM collection $scenario"
}
