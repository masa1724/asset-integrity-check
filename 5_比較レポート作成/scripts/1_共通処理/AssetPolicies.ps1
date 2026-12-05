function Get-SnapshotInputMetadata($Snapshot) {
    foreach($record in $Snapshot.Records){
        if($record.Kind -ceq 'I'){
            [Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json
        }
    }
}

function Get-SnapshotAssetPolicies($Snapshot) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,bool]' ([StringComparer]::Ordinal)
    foreach($info in (Get-SnapshotInputMetadata $Snapshot)){
        if($info.Type -eq 'LocalSource'){
            $recursive=if($info.PSObject.Properties['Recursive']){$info.Recursive}else{$true}
            if($recursive -isnot [bool]){throw 'Invalid captured Recursive value.'}
            $policies[$info.Scope+'|'+$info.Id]=$recursive
        }elseif($info.Type -eq 'Environment'){
            foreach($scope in @(@{Scope='files';Roots='FileRoots';Flags='FileRecursive'},@{Scope='s3';Roots='S3Roots';Flags='S3Recursive'})){
                if(-not $info.PSObject.Properties[$scope.Roots]){continue}
                foreach($root in $info.($scope.Roots).PSObject.Properties){
                    $recursive=$true
                    if($info.PSObject.Properties[$scope.Flags] -and $info.($scope.Flags).PSObject.Properties[$root.Name]){$recursive=$info.($scope.Flags).($root.Name)}
                    if($recursive -isnot [bool]){throw 'Invalid captured root Recursive value.'}
                    $policies[$scope.Scope+'|'+$root.Name]=$recursive
                }
            }
        }
    }
    return ,$policies
}
function Get-EnvironmentAssetPolicies($Config) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,bool]' ([StringComparer]::Ordinal)
    $scopes=@(Get-TargetScopes $Config)
    foreach($scope in @(@{Scope='files';Key='FileRoots'},@{Scope='s3';Key='S3Roots'})){
        if($scope.Scope -notin $scopes -or -not $Config.ContainsKey($scope.Key)){continue}
        foreach($id in $Config[$scope.Key].Keys){$policies[$scope.Scope+'|'+$id]=(Get-RootCollectionSetting $Config[$scope.Key][$id]).Recursive}
    }
    return ,$policies
}
function Test-AssetInCollectionScope($Policies,[string]$Scope,[string]$Name) {
    if($Scope -notin @('files','s3')){return $true}
    $slash=$Name.IndexOf('/')
    if($slash -lt 1){return $false}
    $key=$Scope+'|'+$Name.Substring(0,$slash)
    if(-not $Policies.ContainsKey($key)){return $false}
    if($Policies[$key]){return $true}
    $within=$Name.Substring($slash+1)
    # Trailing slashes on directory and S3 marker records do not add a hierarchy level.
    if($within.EndsWith('/')){$within=$within.Substring(0,$within.Length-1)}
    return -not $within.Contains('/')
}
function Assert-SnapshotAssetPolicies($Actual,$Configured) {
    $keys=@(@($Actual.Keys)+@($Configured.Keys)|Sort-Object -Unique)
    foreach($key in $keys){
        if(-not $Actual.ContainsKey($key) -or -not $Configured.ContainsKey($key)){throw "Collection root ID changed for $key. Recollect this environment with its current config."}
        if($Actual[$key] -ne $Configured[$key]){throw "Recursive changed for $key. Recollect this environment with its current config."}
    }
}

function Write-CollectionDestinationWarnings($Snapshot,$Config) {
    $settingNames=Get-ConfigKeyMap
    foreach($info in (Get-SnapshotInputMetadata $Snapshot)){
        if($info.Type -cne 'Environment' -or $info.Name -cne $Config.Name){continue}
        foreach($key in @('Server','Database')){
            $captured=$info.PSObject.Properties[$key]
            $configured=$Config[$key]
            if($captured -and $captured.Value -and $configured -and $captured.Value -cne $configured){
                Write-Warning -WarningAction Continue "$($Config.Name) collection destination differs for $($settingNames[$key]). Collected: '$($captured.Value)'. Configured: '$configured'. Recollect $($Config.Name) to check the configured destination."
            }
        }
        foreach($key in @('FileRoots','S3Roots')){
            $capturedRoots=$info.PSObject.Properties[$key]
            $configuredRoots=$Config[$key]
            if(-not $capturedRoots -or -not $configuredRoots){continue}
            foreach($root in $capturedRoots.Value.PSObject.Properties){
                if(-not $configuredRoots.Contains($root.Name)){continue}
                $captured=[string]$root.Value
                $configured=(Get-RootCollectionSetting $configuredRoots[$root.Name]).Path
                $same=if($key -ceq 'FileRoots'){$captured.TrimEnd('/') -ceq $configured.TrimEnd('/')}else{$captured -ceq $configured}
                if(-not $same){
                    Write-Warning -WarningAction Continue "$($Config.Name) collection destination differs for $($settingNames[$key]).$($root.Name). Collected: '$captured'. Configured: '$configured'. Recollect $($Config.Name) to check the configured destination."
                }
            }
        }
    }
}
