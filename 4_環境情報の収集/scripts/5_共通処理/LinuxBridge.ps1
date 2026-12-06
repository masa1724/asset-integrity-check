function New-LinuxPayload($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg=$Context.Config
    $sshSettings=Get-LinuxSshSettings $cfg
    $runtime=Join-Path $Context.OutputDirectory ('linux-transfer-'+[Guid]::NewGuid().ToString('N'))
    $payload=Join-Path $runtime 'payload'
    try {
    foreach($dir in @('scripts/common','scripts/linux','config')){New-Item -ItemType Directory -Force -Path (Join-Path $payload $dir)|Out-Null}
    foreach($name in @('ddl','data')){[IO.File]::WriteAllText((Join-Path $payload ('scripts/common/'+$name+'.sql')),$Sql[$name],[Text.Encoding]::Unicode)}
    foreach($source in @(@{From='5_共通処理/collect-linux.sh';To='collect-linux.sh'},@{From='3_FILE/collect-files.sh';To='collect-files.sh'},@{From='4_S3/collect-s3.sh';To='collect-s3.sh'})){
        Write-Utf8 (Join-Path $payload ('scripts/linux/'+$source.To)) ([IO.File]::ReadAllText((Join-Path $collectionRoot $source.From)).Replace("`r`n","`n"))
    }
    Write-Utf8 (Join-Path $payload 'scripts/common/input.records') @(New-InfoRecords ('input:'+$cfg.Name) $Info)
    $lines=@(('ENV_NAME='+(Quote-Sh $cfg.Name)),('COLLECT_SCOPES='+(Quote-Sh ($Scopes -join ','))),('DB_SERVER='+(Quote-Sh $cfg.Server)),('DB_NAME='+(Quote-Sh $cfg.Database)),('DB_USER='+(Quote-Sh $cfg.User)),('DB_PASSWORD='+(Quote-Sh $cfg.Password)))
    $lines+='DB_TRUST_SERVER_CERTIFICATE='+$(if($cfg['TrustServerCertificate']){'1'}else{'0'})
    $fileIds=@($Info.FileRoots.Keys | Sort-Object)
    $s3Ids=@($Info.S3Roots.Keys | Sort-Object)
    $lines+='FILE_IDS=('+(@($fileIds|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    $lines+='S3_IDS=('+(@($s3Ids|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    $archiveSpecs=if($Context.Plan.ContainsKey('ArchiveFiles')){@($Context.Plan.ArchiveFiles)}else{@()}
    foreach($kind in @('FILE','S3')){
        $names=@($archiveSpecs|Where-Object{$_.Type -ceq $kind}|ForEach-Object{Quote-Sh ($_.Id+'/'+$_.Path)})
        $lines+='ARCHIVE_'+$kind+'_PATHS=('+($names -join ' ')+')'
    }
    foreach($id in $fileIds){$lines+='FILE_'+$id+'='+(Quote-Sh $Info.FileRoots[$id])}
    foreach($id in $s3Ids){$lines+='S3_'+$id+'='+(Quote-Sh $Info.S3Roots[$id])}
    foreach($scope in @(@{Type='FILE';Ids=$fileIds;Key='FileRecursive';Roots='FileRoots'},@{Type='S3';Ids=$s3Ids;Key='S3Recursive';Roots='S3Roots'})){
        foreach($id in $scope.Ids){
            $recursive=$true
            if($Info.Contains($scope.Key) -and $Info[$scope.Key].ContainsKey($id)){$recursive=$Info[$scope.Key][$id]}
            $lines+=$scope.Type+'_RECURSIVE_'+$id+'='+$(if($recursive){'1'}else{'0'})
            $setting=Get-RootCollectionSetting $cfg[$scope.Roots][$id] $scope.Type
            $patterns=[string[]]@($setting.Aliases.Keys);[Array]::Sort($patterns,[StringComparer]::Ordinal)
            $destinations=@(foreach($pattern in $patterns){$setting.Aliases[$pattern]})
            $expressions=@(foreach($pattern in $patterns){'^'+(ConvertTo-AssetPathRegex $pattern)+'$'})
            $exactPaths=@(foreach($path in $setting.ExcludedPaths){$id+'/'+$path})
            foreach($list in @(
                @{Name='EXCLUDE_PATHS';Values=$exactPaths},
                @{Name='EXCLUDE_TREES';Values=$setting.ExcludedTrees},
                @{Name='ALIAS_PATTERNS';Values=$expressions},
                @{Name='ALIAS_PATHS';Values=$destinations}
            )){
                $quoted=@(foreach($value in $list.Values){Quote-Sh $value})
                $lines+=$scope.Type+'_'+$list.Name+'_'+$id+'=('+($quoted -join ' ')+')'
            }
        }
    }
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
    $progress=Join-Path ([IO.Path]::GetFullPath($runtime)) 'progress.txt'
    $receiveLog=$output+'.receive.log.partial'
    $runId=[Guid]::NewGuid().ToString('N')
    $finalizer=Join-Path ([IO.Path]::GetFullPath($runtime)) 'finalize.ps1'
    $quote={param([string]$value) "'"+$value.Replace("'","''")+"'"}
    $finalizeCode='param([string]$ExpectedSHA256)'+"`n"+'& '+(& $quote ([IO.Path]::GetFullPath((Join-Path $collectionRoot '5_共通処理/Finalize-Result.ps1'))))+' -TranscriptPath '+(& $quote $receiveLog)+' -OutputPath '+(& $quote $output)+' -ExpectedRunId '+(& $quote $runId)+' -ExpectedEnvironment '+(& $quote $cfg.Name)+' -ExpectedSHA256 $ExpectedSHA256'+"`n"+'exit $LASTEXITCODE'
    [IO.File]::WriteAllText($finalizer,$finalizeCode,(New-Object Text.UTF8Encoding $true))
    $macro=[IO.File]::ReadAllText((Join-Path $collectionRoot '5_共通処理/collect-linux.ttl'))
    $archiveHash=(Get-Sha $archive).ToLowerInvariant()
    $twoHop=$null -ne $sshSettings.Second
    $bootstrap=Get-LinuxBootstrapMacro $runId $cfg.Name $archiveHash $twoHop
    $upload="scpsend archive '/tmp/asset-integrity-check/payload.tar.gz'"
    if($twoHop){
        $uploadFile=Join-Path ([IO.Path]::GetFullPath($runtime)) 'payload.b64'
        $uploadEncoded=[Convert]::ToBase64String([IO.File]::ReadAllBytes($archive))
        $uploadLines=for($offset=0;$offset -lt $uploadEncoded.Length;$offset+=160){$uploadEncoded.Substring($offset,[Math]::Min(160,$uploadEncoded.Length-$offset))}
        Write-Utf8 $uploadFile $uploadLines
        $upload=Get-TerminalUploadMacro $uploadFile $runId
    }
    $finalizeCommand='powershell.exe -NoProfile -ExecutionPolicy Bypass -File "'+$finalizer+'" -ExpectedSHA256 "%s"'
    $probeId=[Guid]::NewGuid().ToString('N')
    $replacements=@{'__ARCHIVE__'=(ConvertTo-TtlLiteral ([IO.Path]::GetFullPath($archive)));'__OUTPUT__'=(ConvertTo-TtlLiteral $output);'__STATUS__'=(ConvertTo-TtlLiteral $status);'__PROGRESS__'=(ConvertTo-TtlLiteral $progress);'__RECEIVE_LOG__'=(ConvertTo-TtlLiteral $receiveLog);'__FINALIZE_COMMAND__'=(ConvertTo-TtlLiteral $finalizeCommand);'__BOOTSTRAP__'=$bootstrap;'__UPLOAD__'=$upload;'__RUN_ID__'=$runId;'__LOGIN__'=(New-SshLoginMacro $sshSettings $probeId)}
    # Replace once so a literal value cannot introduce another template expansion.
    $macro=[regex]::Replace($macro,'__[A-Z_]+__',{param($match) if(-not $replacements.ContainsKey($match.Value)){throw 'Unknown Linux macro placeholder.'};$replacements[$match.Value]})
    $macroPath=Join-Path $runtime 'collect-linux.ttl'
    Write-Utf8 $macroPath $macro
    return @{Runtime=$runtime;Payload=$payload;Archive=$archive;Macro=[IO.Path]::GetFullPath($macroPath);Output=$output;Status=$status;Progress=$progress;ReceiveLog=$receiveLog;RunId=$runId;Transport=$(if($twoHop){'terminal'}else{'scp'})}
    } catch {Remove-LinuxRuntime $runtime $Context.OutputDirectory;throw}
}
function Get-LinuxBootstrapMacro([string]$RunId,[string]$Environment,[string]$ArchiveHash,[bool]$TwoHop) {
    $scripts=Join-Path $collectionRoot '5_共通処理'
    $loader=[IO.File]::ReadAllText((Join-Path $scripts 'linux-bootstrap.sh')).Replace("`r`n","`n")
    $loaderBase64=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($loader))
    $supervisor=[IO.File]::ReadAllText((Join-Path $scripts 'linux-session.sh')).Replace("`r`n","`n")
    $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($supervisor))
    $hash=(Get-BytesSha ([Text.Encoding]::ASCII.GetBytes($encoded))).ToLowerInvariant()
    $uploadLimit=if($TwoHop){'600'}else{'120'}
    $transport=if($TwoHop){'terminal'}else{'scp'}
    $loaderHash=(Get-BytesSha ([Text.Encoding]::ASCII.GetBytes($loaderBase64))).ToLowerInvariant()
    $arguments=@($loaderHash,[string]$loaderBase64.Length,$RunId,$hash,[string]$encoded.Length,$Environment,$ArchiveHash,'3600',$uploadLimit,$transport) -join ' '
    # Only this fixed command goes to the interactive shell. The settings and scripts are read as data.
    $receiver=@'
abort_launch() { printf "MC_%s:v1: %s\n" LAUNCH_ABORT "$1"; exit 2; }
printf "MC_%s:v1\n" LAUNCH_READY
IFS=" " read -r -t 30 loader_hash loader_length run_id sha length environment archive_hash time_limit upload_limit transport || abort_launch "could not read launch settings"
transport=${transport%$'\r'}
printf "MC_%s:v1\n" LAUNCH_ARGS
IFS= read -r -t 30 loader || abort_launch "loader transfer interrupted"
loader=${loader%$'\r'}
[[ ${#loader} == "$loader_length" ]] || abort_launch "loader transfer incomplete"
checksum=$(printf "%s" "$loader" | sha256sum) || abort_launch "could not check the loader"
[[ ${checksum%% *} == "$loader_hash" ]] || abort_launch "loader checksum mismatch"
program=$(printf "%s" "$loader" | base64 -d) || abort_launch "could not decode the loader"
bash -n <<< "$program" || abort_launch "invalid loader shell syntax"
exec bash --noprofile --norc -c "$program" -- "$run_id" "$sha" "$length" "$environment" "$archive_hash" "$time_limit" "$upload_limit" "$transport"
'@
    $startup='bash --noprofile --norc -c '+(Quote-Sh (($receiver -split '\r?\n') -join '; '))
    if([Text.Encoding]::UTF8.GetByteCount($startup) -gt 3072 -or $loaderBase64.Length -gt 3072){
        throw 'Linux launcher or loader exceeds the terminal input limit.'
    }
    $commands=New-Object 'Collections.Generic.List[string]'
    $commands.AddRange([string[]]@(ConvertTo-TtlSendLine $startup))
    $commands.Add('timeout = 30')
    $commands.Add("waitln 'MC_LAUNCH_READY:v1' 'MC_LAUNCH_ABORT:v1'")
    $commands.Add('if result = 2 goto bootstrapfailed')
    $commands.Add('if result <> 1 goto receivefailed')
    $commands.Add('sendln '+(ConvertTo-TtlLiteral $arguments))
    $commands.Add("waitln 'MC_LAUNCH_ARGS:v1' 'MC_LAUNCH_ABORT:v1'")
    $commands.Add('if result = 2 goto bootstrapfailed')
    $commands.Add('if result <> 1 goto receivefailed')
    $commands.AddRange([string[]]@(ConvertTo-TtlSendLine $loaderBase64))
    $commands.Add('timeout = 30')
    $commands.Add("waitln 'MC_BOOT_READY:$RunId' 'MC_BOOT_ABORT:$RunId' 'MC_LAUNCH_ABORT:v1'")
    $commands.Add('if result >= 2 goto bootstrapfailed')
    $commands.Add('if result <> 1 goto receivefailed')
    $sequence=0
    for($offset=0;$offset -lt $encoded.Length;$offset+=160){
        $piece=$encoded.Substring($offset,[Math]::Min(160,$encoded.Length-$offset))
        $sequence++
        $commands.Add("sendln '$piece'")
        $commands.Add("waitln 'MC_BOOT_ACK:${RunId}:$sequence' 'MC_BOOT_ABORT:$RunId'")
        $commands.Add('if result = 2 goto bootstrapfailed')
        $commands.Add('if result <> 1 goto receivefailed')
    }
    $commands.Add("sendln 'MC_BOOT_END:$RunId'")
    return $commands -join "`n"
}
function ConvertTo-TtlSendLine([string]$Line) {
    for($offset=0;$offset -lt $Line.Length;$offset+=160){
        $piece=$Line.Substring($offset,[Math]::Min(160,$Line.Length-$offset))
        $keyword=if($offset+$piece.Length -eq $Line.Length){'sendln'}else{'send'}
        $keyword+' '+(ConvertTo-TtlLiteral $piece)
    }
}
function ConvertTo-TtlLiteral([string]$Value) {
    if($Value -match '[\x00-\x1f\x7f]' -or [Text.Encoding]::UTF8.GetByteCount($Value) -gt 480){throw 'Tera Term value contains a control character or exceeds the supported length.'}
    $parts=$Value.Split([char]39)
    return (@(for($index=0;$index -lt $parts.Count;$index++){if($index){'#39'};"'"+$parts[$index]+"'"}) -join '')
}
function Get-TerminalUploadMacro([string]$Path,[string]$RunId) {
    $lines=@(('fileopen uploadhandle '+(ConvertTo-TtlLiteral $Path)+' 0'))
    $lines+=@'
if uploadhandle = -1 goto receivefailed
uploadopen = 1
uploadsequence = 0
:uploadnext
filereadln uploadhandle uploadpiece
if result = 1 goto uploadend
uploadsequence = uploadsequence + 1
sendln uploadpiece
sprintf2 uploadack 'MC_UP_ACK:__RUN_ID__:%d' uploadsequence
timeout = 30
waitln uploadack 'MC_ABORT:' 'MC_CLEANUP_FAILED:'
if result <> 1 goto receivefailed
goto uploadnext
:uploadend
fileclose uploadhandle
uploadopen = 0
sendln 'MC_UPLOAD_END:__RUN_ID__'
timeout = 30
waitln 'MC_UPLOADED:__RUN_ID__' 'MC_ABORT:' 'MC_CLEANUP_FAILED:'
if result <> 1 goto receivefailed
'@.Replace('__RUN_ID__',$RunId)
    return $lines -join "`n"
}
function Remove-LinuxRuntime([string]$Runtime,[string]$OutputDirectory) {
    $runtimePath=[IO.Path]::GetFullPath($Runtime)
    $outputRoot=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if($runtimePath.StartsWith($outputRoot,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($runtimePath) -match '^linux-transfer-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $runtimePath)){
        Remove-Item -LiteralPath $runtimePath -Recurse -Force
    }
}
function Invoke-LinuxCollection($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg=$Context.Config
    $exe=if($cfg.ContainsKey('TeraTermPath') -and $cfg.TeraTermPath){[string]$cfg.TeraTermPath}else{''}
    if(-not $exe){foreach($candidate in @((Join-Path $env:ProgramFiles 'teraterm5/ttermpro.exe'),(Join-Path ${env:ProgramFiles(x86)} 'teraterm5/ttermpro.exe'))){if(Test-Path -LiteralPath $candidate){$exe=$candidate;break}}}
    if(-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)){throw 'Set TeraTermPath to ttermpro.exe in the environment config.'}
    Write-TaskProgress ('環境収集: '+$cfg.Name) 'Linuxへ送る収集用ファイルを準備しています'
    $runtime=New-LinuxPayload $Context $Sql $Scopes $Info
    $process=$null
    $macroFinished=$false
    try {
    Write-TaskProgress ('環境収集: '+$cfg.Name) 'Tera Termを起動し、SSH接続・認証を開始します'
    # The linked macro connects after startup; never pass SSH passwords here.
    $process=Start-Process -FilePath $exe -ArgumentList @('/DS','/E','/NOLOG',('/M="'+$runtime.Macro+'"')) -PassThru
    Write-Host 'SSH login and collection are controlled by the bundled Tera Term macro. If SSH credentials are empty, complete authentication in Tera Term.'
    $started=[DateTime]::UtcNow
    $deadline=$started.AddHours(1)
    $nextHeartbeat=$started.AddSeconds(30);$lastProgress='SSH接続・認証待ち'
    while([DateTime]::UtcNow -lt $deadline){
        $progressMessage=''
        if(Test-Path -LiteralPath $runtime.Progress){
            try{
                $progressLines=[IO.File]::ReadAllLines($runtime.Progress)
                if($progressLines.Length){$progressMessage=$progressLines[0].Trim()}
            }catch [IO.IOException]{}
        }
        if($progressMessage -and $progressMessage -cne $lastProgress){
            $lastProgress=$progressMessage
            Write-TaskProgress ('環境収集: '+$cfg.Name) $progressMessage
            $nextHeartbeat=[DateTime]::UtcNow.AddSeconds(30)
        }elseif([DateTime]::UtcNow -ge $nextHeartbeat){
            $elapsed=[int]([DateTime]::UtcNow-$started).TotalSeconds
            Write-TaskProgress ('環境収集: '+$cfg.Name) ("実行中（経過 {0} 秒）: {1}" -f $elapsed,$lastProgress)
            $nextHeartbeat=[DateTime]::UtcNow.AddSeconds(30)
        }
        if(Test-Path -LiteralPath $runtime.Status){
            $state=[IO.File]::ReadAllText($runtime.Status).Trim()
            if($state -eq 'OK'){$macroFinished=$true;if(-not (Test-Path -LiteralPath $runtime.Output)){throw 'The macro reported success without an archive.'};Write-TaskProgress ('環境収集: '+$cfg.Name) '受信・検証とLinuxの一時ファイル削除が完了しました';Write-Host "SUCCESS: $($runtime.Output) (Linux temporary directory removed)";return $runtime.Output}
            if($state -eq 'FAILED'){$macroFinished=$true;throw 'Tera Term collection failed. Check its terminal output.'}
            if($state -eq 'CLEANUP_UNCONFIRMED'){$macroFinished=$true;throw 'Linux cleanup could not be confirmed. Reconnect and verify /tmp/asset-integrity-check is absent before finishing the work.'}
        }
        if($process.HasExited){throw 'Tera Term exited before collection completed.'}
        Start-Sleep -Milliseconds 250
    }
    throw 'Collection timed out; do not return partial files.'
    } finally {
        if(-not $macroFinished -and $process){
            # Close only the SSH process created here. Disconnect triggers Linux cleanup.
            try {if(-not $process.HasExited){$process.Kill()}} catch {Write-Warning $_}
            Write-Warning 'Linux cleanup was not confirmed. Reconnect and verify /tmp/asset-integrity-check is absent before finishing the work.'
        }
        Remove-LinuxRuntime $runtime.Runtime $Context.OutputDirectory
    }
}
. (Join-Path $PSScriptRoot 'SshLogin.ps1')
