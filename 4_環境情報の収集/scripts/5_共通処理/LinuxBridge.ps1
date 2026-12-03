function New-LinuxPayload($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg=$Context.Config
    if(-not $cfg.ExpectedHost){throw 'ExpectedHost is required for Linux.'}
    $runtime=Join-Path $Context.OutputDirectory ('runtime-'+[Guid]::NewGuid().ToString('N'))
    $payload=Join-Path $runtime 'payload'
    try {
    foreach($dir in @('scripts/common','scripts/linux','config')){New-Item -ItemType Directory -Force -Path (Join-Path $payload $dir)|Out-Null}
    foreach($name in @('ddl','data')){[IO.File]::WriteAllText((Join-Path $payload ('scripts/common/'+$name+'.sql')),$Sql[$name],[Text.Encoding]::Unicode)}
    foreach($source in @(@{From='5_共通処理/collect-linux.sh';To='collect-linux.sh'},@{From='3_FILE/collect-files.sh';To='collect-files.sh'},@{From='4_S3/collect-s3.sh';To='collect-s3.sh'})){
        Write-Utf8 (Join-Path $payload ('scripts/linux/'+$source.To)) ([IO.File]::ReadAllText((Join-Path $collectionRoot $source.From)).Replace("`r`n","`n"))
    }
    Write-Utf8 (Join-Path $payload 'scripts/common/input.records') @(New-InfoRecords ('input:'+$cfg.Name) $Info)
    $lines=@(('ENV_NAME='+(Quote-Sh $cfg.Name)),('COLLECT_SCOPES='+(Quote-Sh ($Scopes -join ','))),('EXPECTED_HOST='+(Quote-Sh $cfg.ExpectedHost)),('DB_SERVER='+(Quote-Sh $cfg.Server)),('DB_NAME='+(Quote-Sh $cfg.Database)),('DB_USER='+(Quote-Sh $cfg.User)),('DB_PASSWORD='+(Quote-Sh $cfg.Password)),('AWS_PROFILE_NAME='+(Quote-Sh $(if($cfg.ContainsKey('AwsProfile')){$cfg.AwsProfile}else{''}))))
    $fileIds=if('files' -in $Scopes){@($Context.Plan.FileSetIds)}else{@()}
    $s3Ids=if('s3' -in $Scopes){@($Context.Plan.S3SetIds)}else{@()}
    $lines+='FILE_IDS=('+(@($fileIds|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    $lines+='S3_IDS=('+(@($s3Ids|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    foreach($id in $fileIds){$lines+='FILE_'+$id+'='+(Quote-Sh $Info.FileRoots[$id])}
    foreach($id in $s3Ids){$lines+='S3_'+$id+'='+(Quote-Sh $Info.S3Roots[$id])}
    Write-Utf8 (Join-Path $payload ('config/'+$cfg.Name+'.env')) $lines
    # File integrity and comparison-plan identity are distinct for reusable collectors.
    [void](Write-PackageChecksums $payload)
    Write-Utf8 (Join-Path $payload 'plan.id') $Context.PlanId
    [void](Write-PackageChecksums $payload)
    $archive=Join-Path $runtime 'payload.tar.gz'
    & tar.exe -czf $archive -C $payload .
    if($LASTEXITCODE){throw 'Payload tar creation failed.'}
    $output=Join-Path ([IO.Path]::GetFullPath($Context.OutputDirectory)) ($cfg.Name+'-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.tar.gz')
    $status=Join-Path ([IO.Path]::GetFullPath($runtime)) 'status.txt'
    $finalizer=Join-Path ([IO.Path]::GetFullPath($runtime)) 'finalize.ps1'
    $quote={param([string]$value) "'"+$value.Replace("'","''")+"'"}
    $finalizeCode='param([string]$ExpectedSHA256)'+"`n"+'& '+(& $quote ([IO.Path]::GetFullPath((Join-Path $collectionRoot '5_共通処理/Finalize-Result.ps1'))))+' -EncodedPath '+(& $quote ($output+'.b64.partial'))+' -OutputPath '+(& $quote $output)+' -ExpectedSHA256 $ExpectedSHA256'+"`n"+'exit $LASTEXITCODE'
    [IO.File]::WriteAllText($finalizer,$finalizeCode,(New-Object Text.UTF8Encoding $true))
    $macro=[IO.File]::ReadAllText((Join-Path $collectionRoot '5_共通処理/collect-linux.ttl'))
    $replacements=@{'__ARCHIVE__'=[IO.Path]::GetFullPath($archive);'__OUTPUT__'=$output;'__STATUS__'=$status;'__FINALIZER__'=$finalizer;'__REMOTE__'=('/tmp/mc-'+[Guid]::NewGuid().ToString('N'));'__HASH__'=(Get-Sha $archive).ToLowerInvariant();'__ENV__'=$cfg.Name}
    foreach($key in $replacements.Keys){if($replacements[$key].Contains("'")){throw 'Tera Term runtime paths must not contain apostrophes.'};$macro=$macro.Replace($key,$replacements[$key])}
    $macroPath=Join-Path $runtime 'collect-linux.ttl'
    Write-Utf8 $macroPath $macro
    return @{Runtime=$runtime;Payload=$payload;Archive=$archive;Macro=[IO.Path]::GetFullPath($macroPath);Output=$output;Status=$status}
    } catch {Remove-LinuxRuntime $runtime $Context.OutputDirectory;throw}
}
function Remove-LinuxRuntime([string]$Runtime,[string]$OutputDirectory) {
    $runtimePath=[IO.Path]::GetFullPath($Runtime)
    $outputRoot=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if($runtimePath.StartsWith($outputRoot,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($runtimePath) -match '^runtime-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $runtimePath)){
        Remove-Item -LiteralPath $runtimePath -Recurse -Force
    }
}
function Invoke-LinuxCollection($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg=$Context.Config
    $exe=if($cfg.ContainsKey('TeraTermPath') -and $cfg.TeraTermPath){[string]$cfg.TeraTermPath}else{''}
    if(-not $exe){foreach($candidate in @((Join-Path $env:ProgramFiles 'teraterm5/ttermpro.exe'),(Join-Path ${env:ProgramFiles(x86)} 'teraterm5/ttermpro.exe'))){if(Test-Path -LiteralPath $candidate){$exe=$candidate;break}}}
    if(-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)){throw 'Set TeraTermPath to ttermpro.exe in the environment config.'}
    $hostName=if($cfg.ContainsKey('SshHost')){[string]$cfg.SshHost}else{[string]$cfg.ExpectedHost}
    if($hostName -notmatch '^[A-Za-z0-9._:-]+$'){throw 'Invalid SshHost.'}
    $runtime=New-LinuxPayload $Context $Sql $Scopes $Info
    try {
    # This is an interactive SSH login window; the macro is linked by Tera Term /M.
    $process=Start-Process -FilePath $exe -ArgumentList @($hostName,'/ssh',('/M="'+$runtime.Macro+'"')) -PassThru
    Write-Host 'Complete the SSH login in Tera Term. At the idle shell prompt, acknowledge the macro dialog.'
    $deadline=[DateTime]::UtcNow.AddHours(1)
    while([DateTime]::UtcNow -lt $deadline){
        if(Test-Path -LiteralPath $runtime.Status){$state=[IO.File]::ReadAllText($runtime.Status).Trim();if($state -eq 'OK'){if(-not (Test-Path -LiteralPath $runtime.Output)){throw 'The macro reported success without an archive.'};Write-Host "SUCCESS: Return $($runtime.Output)";return $runtime.Output};if($state -eq 'FAILED'){throw 'Tera Term collection failed. Check its terminal output.'}}
        if($process.HasExited){throw 'Tera Term exited before collection completed.'}
        Start-Sleep -Milliseconds 250
    }
    throw 'Collection timed out; do not return partial files.'
    } finally {
        Remove-LinuxRuntime $runtime.Runtime $Context.OutputDirectory
    }
}
