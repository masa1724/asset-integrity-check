function Get-SnapshotInputMetadata($Snapshot) {
    foreach($record in $Snapshot.Records){
        if($record.Kind -ceq 'I'){
            [Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json
        }
    }
}

function Get-SnapshotAssetPolicies($Snapshot) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($info in (Get-SnapshotInputMetadata $Snapshot)){
        if($info.Type -eq 'LocalSource'){
            $recursive=if($info.PSObject.Properties['Recursive']){$info.Recursive}else{$true}
            if($recursive -isnot [bool]){throw '収集済みデータの Recursive の値が無効です。'}
            $policies[$info.Scope+'|'+$info.Id]=@{Recursive=$recursive;Aliases=@{};ExcludedPaths=@();ExcludedTrees=@();RulesHash=''}
        }elseif($info.Type -eq 'Environment'){
            foreach($scope in @(@{Scope='files';Roots='FileRoots';Flags='FileRecursive';Rules='FileRulesSHA256'},@{Scope='s3';Roots='S3Roots';Flags='S3Recursive';Rules='S3RulesSHA256'})){
                if(-not $info.PSObject.Properties[$scope.Roots]){continue}
                foreach($root in $info.($scope.Roots).PSObject.Properties){
                    $recursive=$true
                    if($info.PSObject.Properties[$scope.Flags] -and $info.($scope.Flags).PSObject.Properties[$root.Name]){$recursive=$info.($scope.Flags).($root.Name)}
                    if($recursive -isnot [bool]){throw '収集起点の Recursive の記録が無効です。'}
                    $rulesHash=''
                    if($info.PSObject.Properties[$scope.Rules] -and $info.($scope.Rules).PSObject.Properties[$root.Name]){
                        $rulesHash=$info.($scope.Rules).($root.Name)
                        if($rulesHash -isnot [string] -or $rulesHash -cnotmatch '^[0-9A-F]{64}$'){throw '収集起点の設定ハッシュが無効です。'}
                    }
                    $policies[$scope.Scope+'|'+$root.Name]=@{Recursive=$recursive;Aliases=@{};ExcludedPaths=@();ExcludedTrees=@();RulesHash=$rulesHash}
                }
            }
        }
    }
    return ,$policies
}
function Get-EnvironmentAssetPolicies($Config) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $scopes=@(Get-TargetScopes $Config)
    foreach($scope in @(@{Scope='files';Key='FileRoots';Kind='FILE'},@{Scope='s3';Key='S3Roots';Kind='S3'})){
        if($scope.Scope -notin $scopes -or -not $Config.ContainsKey($scope.Key)){continue}
        foreach($id in $Config[$scope.Key].Keys){$policies[$scope.Scope+'|'+$id]=Get-RootCollectionSetting $Config[$scope.Key][$id] $scope.Kind}
    }
    return ,$policies
}
function Get-AssetLogicalName($Policies,[string]$Scope,[string]$Name) {
    $slash=$Name.IndexOf('/')
    if($slash -lt 1){return $Name}
    $policy=$Policies[$Scope+'|'+$Name.Substring(0,$slash)]
    if(-not $policy -or -not $policy.Aliases.Count){return $Name}
    return $Name.Substring(0,$slash+1)+(Get-AliasedAssetPath $policy.Aliases $Name.Substring($slash+1))
}

function Get-ReferenceAssetAliases($Config) {
    $policies=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    if($Config){
        foreach($scope in @(@{Scope='files';Key='FileSets'},@{Scope='s3';Key='S3Sets'})){
            foreach($set in $Config[$scope.Key]){
                if($null -eq $set){continue}
                $aliases=Get-AssetPathAliases $set $set.Id
                if($aliases.Count){$policies[$scope.Scope+'|'+$set.Id]=@{Aliases=$aliases}}
            }
        }
    }
    return ,$policies
}

function Test-RelativeCollectionPath($Policy,[string]$Path) {
    if([Array]::IndexOf($Policy.ExcludedPaths,$Path) -ge 0){return $false}
    foreach($tree in $Policy.ExcludedTrees){
        if($Path.StartsWith($tree,[StringComparison]::Ordinal)){return $false}
    }
    $includedPaths=[string[]]$Policy['IncludedPaths']
    $includedTrees=[string[]]$Policy['IncludedTrees']
    if(($null -ne $includedPaths -and $includedPaths.Length) -or $includedTrees){
        $included=$Path -cin $includedPaths
        foreach($tree in $includedTrees){
            if($Path.StartsWith($tree,[StringComparison]::Ordinal)){$included=$true;break}
        }
        if(-not $included){return $false}
    }
    if($Policy.Recursive){return $true}
    if($Path.EndsWith('/')){$Path=$Path.Substring(0,$Path.Length-1)}
    return -not $Path.Contains('/')
}

function Test-AssetInCollectionScope($Policies,[string]$Scope,[string]$Name,[switch]$Logical) {
    if($Scope -notin @('files','s3')){return $true}
    $slash=$Name.IndexOf('/')
    if($slash -lt 1){return $false}
    $key=$Scope+'|'+$Name.Substring(0,$slash)
    if(-not $Policies.ContainsKey($key)){return $false}
    $policy=$Policies[$key]
    $within=$Name.Substring($slash+1)
    if($Logical){
        $matched=$false
        foreach($rule in $policy.Aliases.GetEnumerator()){
            if(-not [string]::Equals($rule.Value,$within,[StringComparison]::Ordinal)){continue}
            $matched=$true
            if(Test-RelativeCollectionPath $policy $rule.Key){return $true}
        }
        foreach($path in $policy['IncludedPaths']){
            if((Get-AliasedAssetPath $policy.Aliases $path) -ceq $within -and (Test-RelativeCollectionPath $policy $path)){return $true}
        }
        if($matched -and $within -cnotin $policy['IncludedPaths']){return $false}
    }
    return Test-RelativeCollectionPath $policy $within
}
function Assert-SnapshotAssetPolicies($Actual,$Configured,[string]$Environment) {
    $keys=@(@($Actual.Keys)+@($Configured.Keys)|Sort-Object -Unique)
    foreach($key in $keys){
        if(-not $Actual.ContainsKey($key) -or -not $Configured.ContainsKey($key)){throw "収集起点のIDが変更されています: $key。$Environment を現在の設定で再収集してください。"}
        if($Actual[$key].Recursive -ne $Configured[$key].Recursive){throw "Recursive の設定が変更されています: $key。$Environment を現在の設定で再収集してください。"}
        if($Actual[$key].RulesHash -cne $Configured[$key].RulesHash){throw "PathAliases または除外設定が変更されています（Includeによる選択も含む）: $key。$Environment を現在の設定で再収集してください。"}
    }
}

function Convert-SnapshotAssetAliases($Snapshot,$Policies,[string]$Environment) {
    $destinations=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($key in $Policies.Keys){
        foreach($path in $Policies[$key].Aliases.Values){
            [void]$destinations.Add($key+'/'+$path)
        }
    }
    if(-not $destinations.Count){return}

    $seen=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $identities=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $times=New-Object 'Collections.Generic.Dictionary[string,long]' ([StringComparer]::Ordinal)
    foreach($record in $Snapshot.Records){
        if($record.Kind -cin @('F','S','Z')){
            $scope=if($record.Kind -ceq 'F'){'files'}else{'s3'}
            $original=$record.Name
            $name=if($record.Kind -ceq 'Z'){$original}else{Get-AssetLogicalName $Policies $scope $original}
            $identity=$scope+'|'+$name
            if($seen.ContainsKey($identity)){
                throw "$Environment の PathAliases で照合名 '$name' が重複しています: '$($seen[$identity])', '$original'"
            }
            $seen.Add($identity,$original)
            $oldKey=$record.Kind+'|'+$record.Key
            if($name -cne $original){
                $record | Add-Member -NotePropertyName PhysicalName -NotePropertyValue $original
                $record.Name=$name;$record.Key=Get-HexKey $name
                $record.Identity=$record.Kind+'|'+$record.Key+'|'+$record.Hash
            }
            if($Snapshot.ModifiedTimes.ContainsKey($oldKey)){$times.Add(($record.Kind+'|'+$record.Key),$Snapshot.ModifiedTimes[$oldKey])}
        }
        if(-not $identities.ContainsKey($record.Identity)){$identities.Add($record.Identity,$record)}
    }
    foreach($identity in $destinations){
        if($seen.ContainsKey($identity) -and $identity.Substring($identity.IndexOf('|')+1) -ceq $seen[$identity]){
            Write-Warning -WarningAction Continue "$Environment の収集結果には PathAliases の読み替え前のファイルがありません。読み替え後の名前 '$($seen[$identity])' が存在します。この名前で比較を続けます。"
        }
    }
    $Snapshot.ByIdentity=$identities
    $Snapshot.ModifiedTimes=$times
}

function Get-AssetPhysicalName($Asset) {
    if($Asset.PSObject.Properties['PhysicalName']){return $Asset.PhysicalName}
    if($Asset.PSObject.Properties['SourceName']){return $Asset.SourceName}
    return $Asset.Name
}

function Write-CollectionDestinationWarnings($Snapshot,$Config) {
    $settingNames=Get-ConfigKeyMap
    foreach($info in (Get-SnapshotInputMetadata $Snapshot)){
        if($info.Type -cne 'Environment' -or $info.Name -cne $Config.Name){continue}
        foreach($key in @('Server','Database')){
            $captured=$info.PSObject.Properties[$key]
            $configured=$Config[$key]
            if($captured -and $captured.Value -and $configured -and $captured.Value -cne $configured){
                Write-Warning -WarningAction Continue "$($Config.Name) の収集先が $($settingNames[$key]) の設定と異なります。収集時: '$($captured.Value)'。現在: '$configured'。$($Config.Name) を再収集してください。"
            }
        }
        foreach($key in @('FileRoots','S3Roots')){
            $capturedRoots=$info.PSObject.Properties[$key]
            $configuredRoots=$Config[$key]
            if(-not $capturedRoots -or -not $configuredRoots){continue}
            foreach($root in $capturedRoots.Value.PSObject.Properties){
                if(-not $configuredRoots.Contains($root.Name)){continue}
                $captured=[string]$root.Value
                $kind=if($key -ceq 'FileRoots'){'FILE'}else{'S3'}
                $configured=(Get-RootCollectionSetting $configuredRoots[$root.Name] $kind).Path
                $same=if($key -ceq 'FileRoots'){$captured.TrimEnd('/') -ceq $configured.TrimEnd('/')}else{$captured -ceq $configured}
                if(-not $same){
                    Write-Warning -WarningAction Continue "$($Config.Name) の収集先が $($settingNames[$key]).$($root.Name) の設定と異なります。収集時: '$captured'。現在: '$configured'。$($Config.Name) を再収集してください。"
                }
            }
        }
    }
}
