function New-LinuxPayload($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg=$Context.Config
    $sqlcmdPath=[string]$cfg['SqlcmdPath']
    if($sqlcmdPath -and -not $sqlcmdPath.StartsWith('/')){
        throw 'Collect_SqlcmdPath には収集先Linux上の絶対パスを指定してください。'
    }
    $runtime=Join-Path $Context.OutputDirectory ('linux-transfer-'+[Guid]::NewGuid().ToString('N'))
    $payload=Join-Path $runtime 'payload'
    try {
    foreach($dir in @('scripts/common','scripts/linux','config')){New-Item -ItemType Directory -Force -Path (Join-Path $payload $dir)|Out-Null}
    foreach($name in @('ddl','data')){[IO.File]::WriteAllText((Join-Path $payload ('scripts/common/'+$name+'.sql')),$Sql[$name],[Text.Encoding]::Unicode)}
    foreach($source in @(@{From='5_共通処理/collect-linux.sh';To='collect-linux.sh'},@{From='3_FILE/collect-files.sh';To='collect-files.sh'},@{From='4_S3/collect-s3.sh';To='collect-s3.sh'})){
        Write-Utf8 (Join-Path $payload ('scripts/linux/'+$source.To)) ([IO.File]::ReadAllText((Join-Path $collectionRoot $source.From)).Replace("`r`n","`n"))
    }
    Write-Utf8 (Join-Path $payload 'scripts/common/input.records') @(New-InfoRecords ('input:'+$cfg.Name) $Info)
    if('glue' -in $Scopes){
        Write-Utf8 (Join-Path $payload 'scripts/linux/collect-glue.sh') ([IO.File]::ReadAllText((Join-Path $collectionRoot '5_共通処理/collect-glue.sh')).Replace("`r`n","`n"))
        Write-Utf8 (Join-Path $payload 'scripts/common/glue-job-names.sh') ($cfg.Glue.JobNamesCommand.Replace("`r`n","`n"))
    }
    $lines=@(('ENV_NAME='+(Quote-Sh $cfg.Name)),('COLLECT_SCOPES='+(Quote-Sh ($Scopes -join ','))),('DB_SERVER='+(Quote-Sh $cfg.Server)),('DB_NAME='+(Quote-Sh $cfg.Database)),('DB_USER='+(Quote-Sh $cfg.User)),('DB_PASSWORD='+(Quote-Sh $cfg.Password)))
    $lines+='DB_TRUST_SERVER_CERTIFICATE='+$(if($cfg['TrustServerCertificate']){'1'}else{'0'})
    $lines+='COLLECT_SQLCMD_PATH='+(Quote-Sh $sqlcmdPath)
    $fileIds=@($Info.FileRoots.Keys | Sort-Object)
    $s3Ids=@($Info.S3Roots.Keys | Sort-Object)
    $lines+='FILE_IDS=('+(@($fileIds|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    $lines+='S3_IDS=('+(@($s3Ids|ForEach-Object{Quote-Sh $_}) -join ' ')+')'
    $lines+='TEXT_EXTENSIONS=('+(@($Context.Plan['TextExtensions'] | Where-Object {$_} | ForEach-Object {Quote-Sh $_}) -join ' ')+')'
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
            $includedPaths=@(foreach($path in $setting.IncludedPaths){$id+'/'+$path})
            $lines+=$scope.Type+'_HAS_INCLUDE_'+$id+'='+$(if($includedPaths.Count -or $setting.IncludedTrees.Count){'1'}else{'0'})
            foreach($list in @(
                @{Name='EXCLUDE_PATHS';Values=$exactPaths},
                @{Name='EXCLUDE_TREES';Values=$setting.ExcludedTrees},
                @{Name='INCLUDE_PATHS';Values=$includedPaths},
                @{Name='INCLUDE_TREES';Values=$setting.IncludedTrees},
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
    if($LASTEXITCODE){throw '収集用のtar.gzを作成できませんでした。'}
    $output=Join-Path ([IO.Path]::GetFullPath($Context.OutputDirectory)) ($cfg.Name+'-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.tar.gz')
    $runId=[Guid]::NewGuid().ToString('N')
    return @{
        Runtime=$runtime; Payload=$payload; Archive=$archive; Output=$output; RunId=$runId
        RemoteDirectory="/tmp/asset-integrity-check-$runId"; Cleaned=$false; PendingRead=$null
    }
    } catch {Remove-LinuxRuntime $runtime $Context.OutputDirectory;throw}
}

function Remove-LinuxRuntime([string]$Runtime,[string]$OutputDirectory) {
    $runtimePath=[IO.Path]::GetFullPath($Runtime)
    $outputRoot=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if($runtimePath.StartsWith($outputRoot,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($runtimePath) -match '^linux-transfer-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $runtimePath)){
        Remove-Item -LiteralPath $runtimePath -Recurse -Force
    }
}

function Wait-LinuxOperation([scriptblock]$Wait, [datetime]$Deadline, [string]$Activity, [string]$Stage) {
    $started = [datetime]::UtcNow
    while ($true) {
        $remaining = ($Deadline - [datetime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) { throw "Linux収集がタイムアウトしました ($Stage)" }
        if (& $Wait ([int][Math]::Min(30000, [Math]::Ceiling($remaining)))) { return }
        $seconds = [int]([datetime]::UtcNow - $started).TotalSeconds
        Write-TaskProgress $Activity "$Stage（経過 $seconds 秒）"
    }
}

function Receive-LinuxSessionMarker($Session, $Runtime, [string]$Pattern, [datetime]$Deadline, [string]$Activity, [string]$Stage) {
    $read = $Session.StandardOutput.ReadLineAsync()
    $Runtime.PendingRead = $read
    Wait-LinuxOperation { param($milliseconds) $read.Wait($milliseconds) } $Deadline $Activity $Stage
    $Runtime.PendingRead = $null
    $line = $read.GetAwaiter().GetResult()
    if ($line -ceq "MC_CLEANED:$($Runtime.RunId)") { $Runtime.Cleaned = $true }
    if ($null -eq $line -or $line -cnotmatch $Pattern) {
        throw "Linux収集セッションから必要な応答が得られませんでした ($Stage)"
    }
    return $line
}

function Invoke-LinuxSftp($Connection, [string]$Command, [datetime]$Deadline, [string]$Activity, [string]$Stage) {
    Write-TaskProgress $Activity $Stage
    Write-Utf8 (Join-Path $Connection.Directory 'sftp_batch') @($Command, 'bye')
    $process = Start-LinuxSshProcess $Connection $Connection.Sftp @('-S', $Connection.Ssh, '-F', 'ssh_config', '-oBatchMode=no', '-b', 'sftp_batch', 'aic-target')
    try {
        Wait-LinuxOperation { param($milliseconds) $process.WaitForExit($milliseconds) } $Deadline $Activity $Stage
        if ($process.ExitCode -ne 0) { throw "SFTPが失敗しました ($Stage、終了コード $($process.ExitCode))" }
    } finally {
        if (-not $process.HasExited) { $process.Kill() }
        $process.Dispose()
    }
}

function Close-LinuxSshSession($Session, $Runtime) {
    try {
        $Session.StandardInput.Close()
        if (-not $Session.WaitForExit(8000)) {
            $Session.Kill()
            return
        }
        if (-not $Runtime.Cleaned) {
            $marker = "MC_CLEANED:$($Runtime.RunId)"
            if ($Runtime.PendingRead -and $Runtime.PendingRead.Status -eq 'RanToCompletion' -and
                $Runtime.PendingRead.Result -ceq $marker) {
                $Runtime.Cleaned = $true
            } else {
                $Runtime.Cleaned = ($Session.StandardOutput.ReadToEnd() -split '\r?\n') -ccontains $marker
            }
        }
    } catch { Write-Warning $_.Exception.Message }
    finally { $Session.Dispose() }
}

function Invoke-LinuxCollection($Context,$Sql,[string[]]$Scopes,$Info) {
    $cfg = $Context.Config
    $activity = '環境収集: ' + $cfg.Name
    $settings = Get-LinuxSshSettings $cfg
    $ssh = (Get-Command ssh.exe -CommandType Application | Select-Object -First 1).Source
    $sftp = Join-Path (Split-Path -Parent $ssh) 'sftp.exe'
    if (-not (Test-Path -LiteralPath $sftp -PathType Leaf)) { throw 'ssh.exe と sftp.exe がある OpenSSH クライアントを使用してください。' }

    Write-TaskProgress $activity 'Linuxへ送る収集用ファイルを準備しています'
    $runtime = New-LinuxPayload $Context $Sql $Scopes $Info
    $session = $null
    try {
        Read-LinuxSshCredentials $settings $cfg
        $connection = @{
            Directory=$runtime.Runtime; Settings=$settings; Ssh=$ssh; Sftp=$sftp
            # Windows OpenSSH can fail to spawn askpass from a non-ASCII absolute path.
            AskPass='.\askpass.exe'
        }
        Write-LinuxSshConfig $settings (Join-Path $runtime.Runtime 'ssh_config')
        New-LinuxAskPass (Join-Path $connection.Directory $connection.AskPass)

        $supervisorPath = Join-Path $collectionRoot '5_共通処理/linux-session.sh'
        $supervisor = [IO.File]::ReadAllText($supervisorPath).Replace("`r`n", "`n")
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($supervisor))
        $loader = 'script=$(printf %s "$1" | base64 -d) && shift && exec bash --noprofile --norc -c "$script" -- "$@"'
        $hash = (Get-Sha $runtime.Archive).ToLowerInvariant()
        $command = 'bash --noprofile --norc -c ' + (Quote-Sh $loader) + " -- $encoded $($runtime.RunId) $($cfg.Name) $hash"
        $deadline = [datetime]::UtcNow.AddHours(1)
        Write-TaskProgress $activity 'SSH接続とLinux側の準備をしています'
        $session = Start-LinuxSshProcess $connection $ssh @('-T', '-F', 'ssh_config', 'aic-target', $command) -ControlChannel
        $session.StandardInput.NewLine = "`n"
        $runId = $runtime.RunId
        [void](Receive-LinuxSessionMarker $session $runtime "\AMC_READY:$runId\z" $deadline $activity 'SSH接続・初期化待ち')

        $remote = $runtime.RemoteDirectory
        Invoke-LinuxSftp $connection "put payload.tar.gz $remote/payload.tar.gz" $deadline $activity '収集用ファイルをSFTPで送信しています'
        Write-TaskProgress $activity 'Linuxで環境情報を収集しています'
        $session.StandardInput.WriteLine('collect')
        $session.StandardInput.Flush()
        $result = Receive-LinuxSessionMarker $session $runtime "\AMC_RESULT:$($runId):[0-9A-F]{64}\z" $deadline $activity 'Linuxで収集中'
        $expectedHash = $result.Split(':')[2]

        Invoke-LinuxSftp $connection "get $remote/work/result.tar.gz result.tar.gz.partial" $deadline $activity '収集結果をSFTPでダウンロードしています'
        Write-TaskProgress $activity '収集結果のSHA-256を確認しています'
        $download = Join-Path $runtime.Runtime 'result.tar.gz.partial'
        if ((Get-Sha $download) -cne $expectedHash) { throw '収集結果のSHA-256が一致しません。' }

        Write-TaskProgress $activity 'Linux側の一時ファイル削除を確認しています'
        $session.StandardInput.WriteLine('finish')
        $session.StandardInput.Flush()
        [void](Receive-LinuxSessionMarker $session $runtime "\AMC_CLEANED:$runId\z" $deadline $activity 'Linux側の削除完了待ち')
        [void](Receive-LinuxSessionMarker $session $runtime ("\AMC_DONE: " + [regex]::Escape($cfg.Name) + '\z') $deadline $activity 'Linux収集完了待ち')
        Wait-LinuxOperation { param($milliseconds) $session.WaitForExit($milliseconds) } $deadline $activity 'SSH終了待ち'
        if ($session.ExitCode -ne 0) { throw "Linux収集が失敗しました (SSH終了コード $($session.ExitCode))" }

        [IO.File]::Move($download, $runtime.Output)
        Write-TaskProgress $activity '受信・検証とLinuxの一時ファイル削除が完了しました'
        Write-Host "SUCCESS: $($runtime.Output)"
        return $runtime.Output
    } finally {
        if ($session) {
            Close-LinuxSshSession $session $runtime
            if (-not $runtime.Cleaned) { Write-Warning "Linux側の削除を確認できませんでした。$($runtime.RemoteDirectory) を確認してください。" }
        }
        foreach ($hop in @($settings.First, $settings.Second)) {
            if ($hop -and $hop.Password) { $hop.Password.Dispose() }
        }
        Remove-LinuxRuntime $runtime.Runtime $Context.OutputDirectory
    }
}
. (Join-Path $PSScriptRoot 'SshLogin.ps1')
