function Get-AssetReleasePlan($Config,[object[]]$ArchiveSpecs,[string[]]$TextExtensions) {
    $excluded=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $included=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $selectionRoots=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $sources=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $targets=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $fileDirectories=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $mappings=New-Object 'Collections.Generic.List[object]'
    $bodySources=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $referenceArchives=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $archives=@{};$signatureInputs=@{};$hasAliases=$false
    foreach($spec in $ArchiveSpecs){
        $key=$spec.Kind+'|'+(Get-HexKey $spec.Name)
        $archives[$key]=$spec
        if($spec.UseReference){$referenceArchives.Add($key,$spec)}
    }
    if($Config){
        foreach($group in @(@{Key='FileSets';Kind='F';Scope='files';Category='FILE'},@{Key='S3Sets';Kind='S';Scope='s3';Category='S3'})){
            $kind=$group.Kind
            foreach($set in @($Config[$group.Key] | Where-Object {$_})){
                $prefix=$set.Id+'/'
                $aliases=Get-AssetPathAliases $set $set.Id
                foreach($pattern in $aliases.Keys){
                    $signatureInputs['alias|'+$kind+'|'+(Get-HexKey ($prefix+$pattern))]=$aliases[$pattern]
                    $hasAliases=$true
                }
                $hasInclude=@($set['Include'] | Where-Object {$_}).Count -gt 0
                if($hasInclude){[void]$selectionRoots.Add($group.Scope+'|'+$set.Id)}
                foreach($option in @('Include','Exclude')){
                    $selection=if($option -ceq 'Include'){,$included}else{,$excluded}
                    foreach($path in $set[$option]){
                        $pathKind=if($kind -ceq 'F' -and $path.EndsWith('/')){'R'}else{$kind}
                        $logical=Get-AliasedAssetPath $aliases $path
                        $key=$pathKind+'|'+(Get-HexKey ($prefix+$logical))
                        [void]$selection.Add($key);$signatureInputs[$option.ToLowerInvariant()+'|'+$key]=$true
                    }
                }
                if(-not $set.Contains('PathMapping')){continue}
                foreach($environment in $set.PathMapping.Keys){
                    $names=$set.PathMapping[$environment]
                    foreach($from in $names.Keys){
                        $to=$names[$from]
                        $sourceName=$prefix+(Get-AliasedAssetPath $aliases $from);$targetName=$prefix+$to
                        $sourceKey=$kind+'|'+(Get-HexKey $sourceName);$targetKey=$kind+'|'+(Get-HexKey $targetName)
                        if($hasInclude -and (-not $signatureInputs.ContainsKey('include|'+$sourceKey) -or $excluded.Contains($sourceKey) -or $excluded.Contains($targetKey))){continue}
                        if($hasInclude){[void]$included.Add($targetKey)}
                        $physicalSource=$prefix+$from
                        [void]$sources.Add($sourceKey);$signatureInputs['pathMapping|'+$environment+'|'+$kind+'|'+(Get-HexKey $physicalSource)]=$targetKey
                        $archive=$archives[$targetKey]
                        if($archive -and -not $archive.UseReference){throw "$targetName に PathMapping と Compare_ArchiveFiles の UseReference=false を同時に指定できません。"}
                        $readBody=(Test-TextAsset $to $TextExtensions) -or [bool]$archive
                        if($readBody){
                            [void]$bodySources.Add($kind+'|'+$physicalSource)
                            [void]$bodySources.Add($kind+'|'+$sourceName)
                        }
                        if($archive){
                            $mappedSpec=$null
                            [void]$referenceArchives.TryGetValue($sourceKey,[ref]$mappedSpec)
                            if(-not $mappedSpec -or -not $mappedSpec.PSObject.Properties['EntrySelections']){
                                $mappedSpec=[pscustomobject]@{
                                    Kind=$kind;Type=$group.Category;Name=$sourceName;UseReference=$true
                                    EntrySelections=(New-Object 'Collections.Generic.List[object]')
                                }
                                $referenceArchives[$sourceKey]=$mappedSpec
                            }
                            $mappedSpec.EntrySelections.Add($archive)
                        }
                        $mapping=[pscustomobject]@{
                            Environment=$environment;Kind=$kind;Scope=$group.Scope;Id=$set.Id
                            From=$from;To=$to;SourceKey=$sourceKey;TargetKey=$targetKey;TargetName=$targetName;ReadBody=$readBody
                        }
                        $mappings.Add($mapping)
                        if(-not $targets.ContainsKey($targetKey)){
                            $targets.Add($targetKey,[pscustomobject]@{
                                Category=$group.Category;Name=$targetName;SourceName=$targetName;Scope=$group.Scope
                                Mappings=(New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
                            })
                        }
                        $targets[$targetKey].Mappings.Add($environment,$mapping)
                        if($kind -ceq 'F'){
                            foreach($directory in (Get-AssetParentDirectories $targetName)){
                                $directoryKey='R|'+(Get-HexKey $directory)
                                if(-not $fileDirectories.ContainsKey($directoryKey)){
                                    $fileDirectories.Add($directoryKey,[pscustomobject]@{
                                        Name=$directory;SourceName=$directory;Category='FILE';Scope='files'
                                        Environments=(New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal))
                                    })
                                }
                                [void]$fileDirectories[$directoryKey].Environments.Add($environment)
                            }
                        }
                    }
                }
            }
        }
    }
    $excluded.UnionWith($sources)
    return @{
        Excluded=$excluded;Included=$included;SelectionRoots=$selectionRoots;Sources=$sources;Targets=$targets;FileDirectories=$fileDirectories;Mappings=$mappings.ToArray()
        BodySources=$bodySources;ReferenceArchives=@($referenceArchives.Values);HasAliases=$hasAliases
        Signature=$(if($signatureInputs.Count){Get-CollectionPlanId $signatureInputs}else{''})
    }
}

function Test-ReleasePlanInclusion($Plan,[string]$Key,$Asset) {
    if($Asset.Scope -cnotin @('files','s3')){return $true}
    $name=$Asset.SourceName
    $id=$name.Substring(0,$name.IndexOf('/'))
    if(-not $Plan.SelectionRoots.Contains($Asset.Scope+'|'+$id)){return $true}
    $owner=Get-ReleaseAssetOwner $Key $Asset
    return $Plan.Included.Contains($owner) -and (-not $Plan.Excluded.Contains($owner) -or $Plan.Targets.ContainsKey($owner))
}

function Get-AssetParentDirectories([string]$Name) {
    $parts=$Name.Split('/')
    $directory=$parts[0]+'/'
    for($i=1;$i -lt $parts.Length-1;$i++){
        $directory+=$parts[$i]+'/'
        $directory
    }
}

function Test-FileDirectoryReference($ReferencePolicies,[string]$Name) {
    $scopeKey='files|'+$Name.Substring(0,$Name.IndexOf('/'))
    return $ReferencePolicies.ContainsKey($scopeKey) -and $ReferencePolicies[$scopeKey].Recursive
}

function Get-PlannedFileDirectories($Reference,$ReleasePlan) {
    $directories=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($key in $ReleasePlan.FileDirectories.Keys){$directories.Add($key,$ReleasePlan.FileDirectories[$key])}
    foreach($key in $Reference.Keys){
        $names=if($key.StartsWith('F|',[StringComparison]::Ordinal)){Get-AssetParentDirectories $Reference[$key].Name}
            elseif($key.StartsWith('R|',[StringComparison]::Ordinal)){$Reference[$key].Name}
        foreach($directory in $names){
            $directoryKey='R|'+(Get-HexKey $directory)
            $directories[$directoryKey]=[pscustomobject]@{
                Name=$directory;SourceName=$directory;Category='FILE';Scope='files';Environments=$null
            }
        }
    }
    return ,$directories
}

function Get-DirectoryComparisonItems($Keys,$Assets,$DirectoryPlan,$ReleasePlan,$ReferencePolicies) {
    foreach($key in $Keys){
        if($ReleasePlan.Excluded.Contains($key)){continue}
        $planned=$null;[void]$DirectoryPlan.TryGetValue($key,[ref]$planned)
        $asset=$planned
        if(-not $asset){
            foreach($map in $Assets.Values){if($map.ContainsKey($key)){$asset=$map[$key];break}}
        }
        if(-not (Test-ReleasePlanInclusion $ReleasePlan $key $asset)){continue}
        $useReference=Test-FileDirectoryReference $ReferencePolicies $asset.Name
        $reference=if(-not $useReference){'（点検対象外）'}elseif($planned){'（あり）'}else{'（なし）'}
        $environments=$null
        if($planned){$environments=$planned.Environments}
        [pscustomobject]@{
            Key=$key;TargetKey=$key;ReferenceKey='';Environment='';Asset=$asset;Mapping=$null
            DirectoryReference=$reference;DirectoryEnvironments=$environments
        }
        if(-not $useReference -or -not $environments){continue}
        foreach($name in $Assets.Keys){
            if($environments.Contains($name) -or -not $Assets[$name].ContainsKey($key)){continue}
            [pscustomobject]@{
                Key=('V|'+$name+'|'+$key);TargetKey=$key;ReferenceKey='';Environment=$name;Asset=$asset;Mapping=$null
                DirectoryReference='（なし）';DirectoryEnvironments=$null
            }
        }
    }
}

function Get-ReleaseAssetOwner([string]$Key,$Asset) {
    if($Asset.PSObject.Properties['ArchiveOwner']){return $Asset.ArchiveOwner}
    return $Key
}

function Get-ReleaseArchiveEntryKey([string]$Key,[string]$OwnerKey) {
    return 'A|'+$OwnerKey+'|'+$Key.Substring($Key.LastIndexOf('|')+1)
}

function Get-PathMappedComparisonAssets($Plan,$RawReference,$ArchiveOwners) {
    $expected=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($key in $Plan.Targets.Keys){$expected.Add($key,$Plan.Targets[$key])}
    if(-not $Plan.Targets.Count -or -not $RawReference.Count){return ,$expected}

    $entriesByOwner=@{}
    foreach($key in $RawReference.Keys){
        if(-not $key.StartsWith('A|',[StringComparison]::Ordinal)){continue}
        $owner=$RawReference[$key].ArchiveOwner
        if(-not $entriesByOwner.ContainsKey($owner)){$entriesByOwner[$owner]=New-Object 'Collections.Generic.List[string]'}
        $entriesByOwner[$owner].Add($key)
    }
    foreach($mapping in $Plan.Mappings){
        if(-not $ArchiveOwners.ContainsKey($mapping.TargetKey)){continue}
        foreach($key in $entriesByOwner[$mapping.SourceKey]){
            $mappedKey=Get-ReleaseArchiveEntryKey $key $mapping.TargetKey
            if($expected.ContainsKey($mappedKey)){continue}
            $asset=$RawReference[$key]
            $entryPath=$asset.Name.Substring($asset.SourceName.Length+2)
            if(-not (Test-ArchiveEntrySelection $ArchiveOwners[$mapping.TargetKey] $entryPath)){continue}
            $expected.Add($mappedKey,[pscustomobject]@{
                Category=$asset.Category;Name=$mapping.TargetName+$asset.Name.Substring($asset.SourceName.Length);SourceName=$mapping.TargetName
                Scope=$asset.Scope;ArchiveOwner=$mapping.TargetKey;UseReference=$true
            })
        }
    }
    return ,$expected
}

function Get-AssetComparisonItems($Keys,$Reference,$RawReference,$Assets,[object[]]$Profiles,$ReleasePlan,$MappedAssets,$ConfiguredAssets) {
    foreach($key in $Keys){
        $asset=if($Reference.ContainsKey($key)){$Reference[$key]}elseif($MappedAssets.ContainsKey($key)){$MappedAssets[$key]}else{
            $found=$null
            foreach($map in $Assets.Values){if($map.ContainsKey($key)){$found=$map[$key];break}}
            if($found){$found}else{$ConfiguredAssets[$key]}
        }
        if(-not (Test-ReleasePlanInclusion $ReleasePlan $key $asset)){continue}
        $owner=Get-ReleaseAssetOwner $key $asset
        $referenceKey=if($Reference.ContainsKey($key)){$key}else{''}
        if(-not $ReleasePlan.Targets.ContainsKey($owner)){
            [pscustomobject]@{Key=$key;TargetKey=$key;ReferenceKey=$referenceKey;Environment='';Asset=$asset;Mapping=$null}
            continue
        }
        $entry=$key.StartsWith('A|',[StringComparison]::Ordinal)
        $target=$ReleasePlan.Targets[$owner]
        foreach($profile in $Profiles){
            $name=$profile.Name
            $targetAssets=$Assets[$name]
            $hasTarget=$targetAssets -and $targetAssets.ContainsKey($key)
            $mapping=$null;[void]$target.Mappings.TryGetValue($name,[ref]$mapping)
            $original=$referenceKey
            if($mapping){
                $original=if($entry){Get-ReleaseArchiveEntryKey $key $mapping.SourceKey}else{$mapping.SourceKey}
                if(-not $RawReference.ContainsKey($original)){$original=''}
            }
            if(-not $original -and -not $hasTarget -and (-not $mapping -or $entry)){continue}
            [pscustomobject]@{Key=('V|'+$name+'|'+$key);TargetKey=$key;ReferenceKey=$original;Environment=$name;Asset=$asset;Mapping=$mapping}
        }
    }
}
