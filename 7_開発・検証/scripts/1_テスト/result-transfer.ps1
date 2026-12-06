param([int]$BenchmarkMiB=0)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
Add-Type -Path (Join-Path $collectionRoot '5_共通処理/ResultDecoder.cs')
$finalizer=Join-Path $collectionRoot '5_共通処理/Finalize-Result.ps1'
$output=Join-Path $root ('7_開発・検証/outputs/result-transfer-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($output)
$runId='1234567890abcdef1234567890abcdef'
function Get-TestHash([byte[]]$Bytes){Get-BytesSha $Bytes}
function New-LogLines([string]$Encoded,[string]$Hash,[int]$Width=500){
    'MC_UPLOADED:'+$runId
    'Collecting data table 1/2...'
    'MC_HASH:'+$Hash
    for($offset=0;$offset -lt $Encoded.Length;$offset+=$Width){'MC_PART:'+$Encoded.Substring($offset,[Math]::Min($Width,$Encoded.Length-$offset))}
    'MC_CLEANED:'+$runId
    'MC_DONE: IT1'
    'test-shell$ '
}
foreach($length in @(1,2,3,119,120,121,374,375,376,49151,49152,49153,98306)){
    $bytes=New-Object byte[] $length
    for($i=0;$i -lt $bytes.Length;$i++){$bytes[$i]=[byte](($i*31+7)%256)}
    $hash=Get-TestHash $bytes;$encoded=[Convert]::ToBase64String($bytes)
    foreach($width in @(160,500)){
        $log=Join-Path $output ("boundary-$length-$width.log")
        $archive=Join-Path $output ("boundary-$length-$width.tar.gz")
        [IO.File]::WriteAllText($log,(@(New-LogLines $encoded $hash $width) -join "`r`n"))
        $written=[AssetIntegrityTransfer.ResultDecoder]::Restore($log,$archive,$hash,$true,$runId,'IT1')
        if($written -ne $length -or (Get-Sha $archive) -cne $hash){throw 'Streaming decoding changed bytes at a line or buffer boundary.'}
    }
    $legacy=Join-Path $output ("legacy-$length.b64")
    $archive=Join-Path $output ("legacy-$length.tar.gz")
    [IO.File]::WriteAllText($legacy,$encoded)
    [void][AssetIntegrityTransfer.ResultDecoder]::Restore($legacy,$archive,$hash,$false,'','')
    if((Get-Sha $archive) -cne $hash){throw 'Unbroken legacy Base64 decoding changed bytes.'}
}
Write-Host 'PASS: 160/500-character records, Base64 padding and 64-KiB buffer boundaries restore identical bytes'

$bytes=[Text.Encoding]::UTF8.GetBytes('verified collection result')
$hash=Get-TestHash $bytes;$encoded=[Convert]::ToBase64String($bytes)
$good=@(New-LogLines $encoded $hash)
$hashLine='MC_HASH:'+$hash;$part='MC_PART:'+$encoded;$cleaned='MC_CLEANED:'+$runId;$done='MC_DONE: IT1'
$failures=@{
    MissingHash=@($part,$cleaned,$done)
    DuplicateHash=@($hashLine,$hashLine,$part,$cleaned,$done)
    WrongHash=@(('MC_HASH:'+('0'*64)),$part,$cleaned,$done)
    MissingData=@($hashLine,$cleaned,$done)
    MissingCleanup=@($hashLine,$part,$done)
    WrongRun=@($hashLine,$part,('MC_CLEANED:'+('f'*32)),$done)
    MissingDone=@($hashLine,$part,$cleaned)
    WrongEnvironment=@($hashLine,$part,$cleaned,'MC_DONE: IT2')
    WrongOrder=@($hashLine,$part,$done,$cleaned)
    DuplicateCleanup=@($hashLine,$part,$cleaned,$cleaned,$done)
    DuplicateDone=@($hashLine,$part,$cleaned,$done,$done)
    LateData=@($hashLine,$part,$cleaned,$done,$part)
    InvalidBase64=@($hashLine,'MC_PART:!bad!',$cleaned,$done)
    IncompleteBase64=@($hashLine,'MC_PART:abc',$cleaned,$done)
    DataAfterPadding=@($hashLine,'MC_PART:YQ==','MC_PART:Yg==',$cleaned,$done)
    CorruptedData=@($hashLine,('MC_PART:A'+$encoded.Substring(1)),$cleaned,$done)
    SqlError=@($hashLine,$part,'MC_ERROR: SQL failed',$cleaned,$done)
    Abort=@($hashLine,$part,'MC_ABORT: stopped',$cleaned,$done)
    CleanupFailure=@($hashLine,$part,'MC_CLEANUP_FAILED: denied',$cleaned,$done)
}
foreach($case in $failures.Keys){
    $log=Join-Path $output ($case+'.log');$archive=Join-Path $output ($case+'.tar.gz')
    [IO.File]::WriteAllText($log,($failures[$case] -join "`n"));$logHash=Get-Sha $log
    $rejected=$false
    try{[void][AssetIntegrityTransfer.ResultDecoder]::Restore($log,$archive,$hash,$true,$runId,'IT1')}catch{$rejected=$true}
    if(-not $rejected -or (Test-Path -LiteralPath $archive) -or (Test-Path -LiteralPath ($archive+'.partial')) -or (Get-Sha $log) -cne $logHash){
        throw ('A bad receive log was published, leaked a decoded partial, or lost evidence: '+$case)
    }
}
$log=Join-Path $output 'existing.log';[IO.File]::WriteAllText($log,($good -join "`n"))
foreach($kind in @('result','partial')){
    $archive=Join-Path $output ('existing-'+$kind+'.tar.gz')
    $protected=if($kind -eq 'partial'){$archive+'.partial'}else{$archive}
    [IO.File]::WriteAllText($protected,'keep-existing-file');$originalHash=Get-Sha $protected
    $rejected=$false
    try{[void][AssetIntegrityTransfer.ResultDecoder]::Restore($log,$archive,$hash,$true,$runId,'IT1')}catch{$rejected=$true}
    if(-not $rejected -or (Get-Sha $protected) -cne $originalHash){throw 'Existing result or partial data was overwritten.'}
}
$log=Join-Path $output 'finalizer.log';$archive=Join-Path $output 'finalizer.tar.gz'
[IO.File]::WriteAllText($log,($good -join "`r`n"))
& $finalizer -TranscriptPath $log -OutputPath $archive -ExpectedSHA256 $hash -ExpectedRunId $runId -ExpectedEnvironment IT1
if($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath $log) -or (Get-Sha $archive) -cne $hash){throw 'The finalizer did not publish and clean up a valid receive log.'}
Write-Host 'PASS: corrupt, truncated, wrong-run and failed-cleanup logs cannot publish results; existing files and failure evidence are preserved'

foreach($route in @('direct','two-hop')){
    $cfg=@{Name='IT1';SshHost='gateway.example.internal';SshUser='operator';SshPassword='';Server='sql';Database='db';User='';Password='';FileRoots=@{};S3Roots=@{}}
    if($route -eq 'two-hop'){$cfg.SecondSshHost='target.example.internal'}
    $context=@{Config=$cfg;OutputDirectory=(Join-Path $output $route);Plan=@{Schemas=@('dbo');DmlTables=@();FileSetIds=@();S3SetIds=@()};PlanId=('A'*64)}
    $runtime=New-LinuxPayload $context @{ddl='SELECT 1;';data='SELECT 1;'} @('ddl','data') @{FileRoots=@{};S3Roots=@{}}
    try{
        $macro=[IO.File]::ReadAllText($runtime.Macro);$lines=$macro -split '\r?\n'
        $ready=[Array]::IndexOf($lines,"waitln 'MC_READY:$($runtime.RunId)' 'MC_ABORT:' 'MC_CLEANUP_FAILED:' 'MC_BOOT_ABORT:$($runtime.RunId)'")
        $start=[Array]::IndexOf($lines,'logopen receivelog 1 0 0 0 1 0')
        $upload=@(for($i=$ready+1;$i -lt $lines.Count;$i++){if($lines[$i] -match '^scpsend |^fileopen uploadhandle '){$i;break}})[0]
        if($start -le $ready -or $start -ge $upload -or $macro -match '(?m)^waitln .*MC_PART:|^filewriteln handle piece'){
            throw 'Native receive logging must start after authentication and before upload, without a per-part MACRO loop.'
        }
        $hashRead=@(for($i=$upload;$i -lt $lines.Count;$i++){
            if($lines[$i].Trim() -ceq 'strtrim archiveHash #13#10'){$i;break}
        })
        if($hashRead.Count -ne 1){throw 'The macro must read the archive hash before switching receive modes.'}
        $duringTransfer=@($lines[($hashRead[0]+1)..($hashRead[0]+8)] | ForEach-Object {$_.Trim()} |
            Where-Object {$_ -and -not $_.StartsWith(';')} | Select-Object -First 4)
        if(($duringTransfer -join '|') -cne "setsync 0|progressmessage = 'Receiving collection result from Linux...'|call writeprogress|goto receive"){
            throw 'The macro must release synchronous reception and report the download before processing more incoming data.'
        }
        $finish=[Array]::IndexOf($lines,':finished')
        $close=[Array]::IndexOf($lines,'call closereceivelog',$finish)
        $finalize=@(for($i=$finish;$i -lt $lines.Count;$i++){if($lines[$i] -match '^sprintf2 command '){$i;break}})[0]
        $wrapper=[IO.File]::ReadAllText((Join-Path $runtime.Runtime 'finalize.ps1'))
        if($close -le $finish -or $close -ge $finalize -or -not $wrapper.Contains('-TranscriptPath') -or -not $wrapper.Contains($runtime.RunId) -or -not $wrapper.Contains("-ExpectedEnvironment 'IT1'")){
            throw 'The receive log was not closed and bound to the expected run before finalization.'
        }
    }finally{Remove-LinuxRuntime $runtime.Runtime $context.OutputDirectory}
}
Write-Host 'PASS: direct and two-hop macros use native logging with run-bound finalization and preserved cleanup checks'

if($BenchmarkMiB -gt 0){
    $source=Join-Path $output 'benchmark-source.bin';$log=Join-Path $output 'benchmark.log';$archive=Join-Path $output 'benchmark.tar.gz'
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create();$stream=[IO.File]::Create($source)
    try{$buffer=New-Object byte[] 65536;for($remaining=[long]$BenchmarkMiB*1MB;$remaining -gt 0;$remaining-=$count){$count=[int][Math]::Min($remaining,$buffer.Length);$rng.GetBytes($buffer);$stream.Write($buffer,0,$count)}}finally{$stream.Dispose();$rng.Dispose()}
    $hash=Get-Sha $source;$sourceStream=[IO.File]::OpenRead($source);$writer=New-Object IO.StreamWriter $log,$false,([Text.Encoding]::ASCII),65536
    try{
        $writer.WriteLine('MC_HASH:'+$hash);$buffer=New-Object byte[] 37500
        while(($count=$sourceStream.Read($buffer,0,$buffer.Length)) -gt 0){
            $block=[Convert]::ToBase64String($buffer,0,$count)
            for($i=0;$i -lt $block.Length;$i+=500){$writer.Write('MC_PART:');$writer.WriteLine($block.Substring($i,[Math]::Min(500,$block.Length-$i)))}
        }
        $writer.WriteLine('MC_CLEANED:'+$runId);$writer.WriteLine('MC_DONE: IT1')
    }finally{$sourceStream.Dispose();$writer.Dispose()}
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $written=[AssetIntegrityTransfer.ResultDecoder]::Restore($log,$archive,$hash,$true,$runId,'IT1')
    $timer.Stop()
    if($written -ne [long]$BenchmarkMiB*1MB -or (Get-Sha $archive) -cne $hash){throw 'The benchmark restore changed data.'}
    $measurement=[pscustomobject]@{ArchiveMiB=$BenchmarkMiB;RestoreSeconds=[Math]::Round($timer.Elapsed.TotalSeconds,3);MiBPerSecond=[Math]::Round($BenchmarkMiB/$timer.Elapsed.TotalSeconds,2);Scope='Local log restoration and SHA-256; no Tera Term or SSH timing'}
    $measurement|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $output 'benchmark.json') -Encoding UTF8
    $measurement|Format-List
}
Write-Host ('All result transfer checks passed. Fixtures: '+$output)
