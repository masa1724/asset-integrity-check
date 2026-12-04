function Get-SnapshotAssetPolicies($Snapshot) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,bool]' ([StringComparer]::Ordinal)
    foreach($record in $Snapshot.Records){
        if($record.Kind -ne 'I'){continue}
        $info=[Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json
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
function Test-AssetDepthApplicable($Policies,[string]$Scope,[string]$Name) {
    if($Scope -notin @('files','s3')){return $true}
    $slash=$Name.IndexOf('/')
    if($slash -lt 0){return $true}
    $key=$Scope+'|'+$Name.Substring(0,$slash)
    if(-not $Policies.ContainsKey($key) -or $Policies[$key]){return $true}
    $within=$Name.Substring($slash+1)
    # The prefix itself and immediate folder-marker objects remain in S3 scope.
    if($Scope -eq 's3' -and $within.EndsWith('/')){$within=$within.Substring(0,$within.Length-1)}
    return -not $within.Contains('/')
}
function Assert-SnapshotAssetPolicies($Actual,$Configured,[string[]]$Scopes,[string[]]$RootKeys) {
    $keys=if($RootKeys.Count){$RootKeys}else{@($Actual.Keys)}
    foreach($key in $keys){
        if($key.Split('|')[0] -notin $Scopes){continue}
        $captured=if($Actual.ContainsKey($key)){$Actual[$key]}else{$true}
        $current=if($Configured.ContainsKey($key)){$Configured[$key]}else{$true}
        if($captured -ne $current){throw "Recursive changed for $key. Recollect this environment with its current config."}
    }
}
