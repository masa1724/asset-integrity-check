function Get-CollectionWinRmSettings($Config) {
    if($Config.Platform -ne 'Windows'){throw 'Collect_WinRm は Windows の収集環境に指定してください。'}
    $setting=$Config.WinRm
    if($setting -isnot [Collections.IDictionary] -or -not $setting.Contains('Jump')){
        throw 'Collect_WinRm には踏み台の Jump を指定してください。'
    }
    foreach($key in $setting.Keys){
        if($key -notin @('Jump','Target')){throw "Collect_WinRm に不明な接続区分があります: $key"}
    }
    $connections=@{}
    foreach($hop in @('Jump','Target')){
        if(-not $setting.Contains($hop)){continue}
        $endpoint=$setting[$hop]
        $label='Collect_WinRm.'+$hop
        if($endpoint -isnot [Collections.IDictionary]){throw "$label はハッシュテーブルで指定してください。"}
        foreach($key in $endpoint.Keys){
            if($key -notin @('HostName','UserName','Password','UseSSL','Port')){throw "$label に不明な設定項目があります: $key"}
        }
        foreach($key in @('HostName','UserName','Password')){
            if($endpoint[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($endpoint[$key])){
                throw "$label.$key を指定してください。"
            }
        }
        $useSsl=$false
        if($endpoint.Contains('UseSSL')){
            if($endpoint.UseSSL -isnot [bool]){throw "$label.UseSSL は真偽値で指定してください。"}
            $useSsl=$endpoint.UseSSL
        }
        $port=if($useSsl){5986}else{5985}
        if($endpoint.Contains('Port')){
            if($endpoint.Port -isnot [int] -or $endpoint.Port -lt 1 -or $endpoint.Port -gt 65535){
                throw "$label.Port には1～65535の整数を指定してください。"
            }
            $port=$endpoint.Port
        }
        $connections[$hop]=@{
            ComputerName=$endpoint.HostName.Trim();Port=$port;UseSSL=$useSsl
            Credential=[pscredential]::new($endpoint.UserName,(ConvertTo-SecureString $endpoint.Password -AsPlainText -Force))
        }
    }
    return $connections
}

function Invoke-WinRmWindowsCollection($Connections,$Request,[string]$Destination) {
    # Share the actual local collector without copying configuration files to either server.
    $functions=@{}
    foreach($name in @('Write-WindowsCollectionSnapshot','Write-TaskProgress','Invoke-CheckSql','Invoke-SqlCommand',
            'New-InfoRecords','Get-HexKey','Get-BytesSha','Get-BodyRecords','New-SnapshotHeader','Write-SnapshotZip')){
        $functions[$name]=(Get-Command -Name $name -CommandType Function).Definition
    }
    $worker={
        param($WorkerRequest,$Definitions,[string]$OutputFile)
        $ErrorActionPreference='Stop'
        foreach($name in $Definitions.Keys){
            Set-Item -LiteralPath ('Function:\'+$name) -Value ([scriptblock]::Create($Definitions[$name]))
        }
        Write-WindowsCollectionSnapshot $OutputFile $WorkerRequest
        (Get-FileHash -LiteralPath $OutputFile -Algorithm SHA256).Hash
    }
    $jumpArguments=$Connections.Jump
    $targetArguments=$Connections['Target']
    $fileName='asset-integrity-check-winrm-'+[Guid]::NewGuid().ToString('N')+'.zip'
    $jump=$jumpFile=$null
    $activity='環境収集: '+$Request.Metadata.Environment
    try{
        Write-TaskProgress $activity 'WinRMで踏み台Windowsに接続しています'
        try{$jump=New-PSSession @jumpArguments -ErrorAction Stop}
        catch{throw "WinRMで踏み台Windowsに接続できませんでした: $($_.Exception.Message)"}
        $jumpFile=Invoke-Command -Session $jump -ArgumentList $fileName -ScriptBlock {
            param($Name)
            Join-Path ([IO.Path]::GetTempPath()) $Name
        }
        if($targetArguments){
            Write-TaskProgress $activity '踏み台から収集先Windowsに接続しています'
            $hash=Invoke-Command -Session $jump -ArgumentList $targetArguments,$Request,$functions,($worker.ToString()),$fileName,$jumpFile -ScriptBlock {
                param($TargetArguments,$WorkerRequest,$Definitions,[string]$WorkerSource,[string]$Name,[string]$JumpFile)
                $ErrorActionPreference='Stop'
                $target=$targetFile=$null
                try{
                    try{$target=New-PSSession @TargetArguments -ErrorAction Stop}
                    catch{throw "WinRMで収集先Windowsに接続できませんでした: $($_.Exception.Message)"}
                    $targetFile=Invoke-Command -Session $target -ArgumentList $Name -ScriptBlock {
                        param($Name)
                        Join-Path ([IO.Path]::GetTempPath()) $Name
                    }
                    $hash=Invoke-Command -Session $target -ArgumentList $WorkerRequest,$Definitions,$targetFile -ScriptBlock ([scriptblock]::Create($WorkerSource))
                    Copy-Item -LiteralPath $targetFile -Destination $JumpFile -FromSession $target
                    $hash
                }finally{
                    if($target){
                        if($targetFile){
                            try{
                                Invoke-Command -Session $target -ArgumentList $targetFile -ScriptBlock {
                                    param($File)
                                    if(Test-Path -LiteralPath $File){Remove-Item -LiteralPath $File -Force -ErrorAction Stop}
                                }
                            }catch{Write-Warning "収集先Windowsの一時ファイルを削除できませんでした: $targetFile"}
                        }
                        Remove-PSSession -Session $target -ErrorAction SilentlyContinue
                    }
                }
            }
        }else{
            $hash=Invoke-Command -Session $jump -ArgumentList $Request,$functions,$jumpFile -ScriptBlock $worker
        }
        Write-TaskProgress $activity 'WinRMで収集結果を取得しています'
        Copy-Item -LiteralPath $jumpFile -Destination $Destination -FromSession $jump
        if($hash -isnot [string] -or $hash -cne (Get-Sha $Destination)){
            throw 'WinRMで取得した収集結果のSHA-256が一致しません。'
        }
    }finally{
        if($jump){
            if($jumpFile){
                try{
                    Invoke-Command -Session $jump -ArgumentList $jumpFile -ScriptBlock {
                        param($File)
                        if(Test-Path -LiteralPath $File){Remove-Item -LiteralPath $File -Force -ErrorAction Stop}
                    }
                }catch{Write-Warning "踏み台Windowsの一時ファイルを削除できませんでした: $jumpFile"}
            }
            Remove-PSSession -Session $jump -ErrorAction SilentlyContinue
        }
    }
}
