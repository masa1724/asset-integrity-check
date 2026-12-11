function Get-InputInformation($Snapshot,[string]$Environment) {
    function Format-DatabaseDate($Value){if($Value -is [DateTime]){return $Value.ToString('yyyy-MM-ddTHH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)};return [string]$Value}
    $rows=@()
    foreach($value in (Get-SnapshotInputMetadata $Snapshot)){
        $row=[ordered]@{Category='';Environment=$Environment;Name='';Source='';Branch='';Commit='';Created=''}
        switch($value.Type){
            'GitSync' {}
            'DbUpdate' {}
            'DbSource' {
                $row.Category='DB適用資材';$row.Source=$value.SourcePath;$row.Branch=$value.Branch;$row.Commit=$value.Commit
                foreach($property in @('Repository','RepositoryName','RepositoryId')){$row[$property]=if($value.PSObject.Properties[$property]){$value.$property}}
                $rows+=[pscustomobject]$row
            }
            'DbTable' {$row.Category='DBテーブル';$row.Name=$value.Table;$row.Created=Format-DatabaseDate $value.CreatedDate;$rows+=[pscustomobject]$row}
            'LocalSource' {
                $row.Category=if($value.Scope -eq 'files'){'FILE（ローカル）'}else{'S3（ローカル）'}
                $row.Name=$value.Id;$row.Source=$value.SourcePath;$row.Branch=$value.Branch;$row.Commit=$value.Commit
                foreach($property in @('Repository','RepositoryName','RepositoryId','RelativePath')){$row[$property]=if($value.PSObject.Properties[$property]){$value.$property}}
                $row.Recursive=if($value.PSObject.Properties['Recursive']){$value.Recursive}else{$true}
                $rows+=[pscustomobject]$row
            }
            'Environment' {
                if($value.Name -cne $Environment){throw '収集元の環境情報が結果ファイルのヘッダーと一致しません。'}
                foreach($kind in @(@{Key='FileRoots';Category='FILE'},@{Key='S3Roots';Category='S3'})){
                    foreach($property in $value.($kind.Key).PSObject.Properties){
                        $modeKey=if($kind.Category -eq 'FILE'){'FileRecursive'}else{'S3Recursive'};$recursive=$true
                        if($value.PSObject.Properties[$modeKey] -and $value.$modeKey.PSObject.Properties[$property.Name]){$recursive=[bool]$value.$modeKey.($property.Name)}
                        $rows+=[pscustomobject]@{Category=$kind.Category;Environment=$Environment;Name=$property.Name;Source=[string]$property.Value;Recursive=$recursive}
                    }
                }
            }
            default {throw '不明な収集元情報の種類です。'}
        }
    }
    return $rows
}

function ConvertTo-ReportJst($Value) {
    if(-not $Value -or ($Value -is [string] -and $Value -ceq '未収集')){return '未収集'}
    $time=if($Value -is [DateTime]){$Value.ToUniversalTime()}elseif($Value -is [DateTimeOffset]){$Value.UtcDateTime}else{[DateTimeOffset]::Parse($Value,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime}
    return $time.AddHours(9)
}

function Get-ComparisonInputs([object[]]$Inputs,[object[]]$Profiles,$Snapshots,$ProfilePolicies,$LocalMetadata,$LocalConfig) {
    $repositories=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $roots=@{};$rootKeys=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($item in $Inputs){
        if($item.Category -in @('DB適用資材','FILE（ローカル）','S3（ローカル）')){
            $repository=[string]$item.Repository
            $isDb=$item.Category -eq 'DB適用資材'
            if(-not $repository -and $item.Commit){$repository=$item.Source} # Earlier snapshots omit the DB repository field.
            $display=[string]$item.RepositoryName
            if(-not $display -and $repository){$display=[IO.Path]::GetFileName($repository.TrimEnd('/','\'))}
            if($isDb){
                $uses=@('DDL','DML')
                if($LocalConfig -and $LocalConfig.ContainsKey('UpdateScripts')){$uses=@($uses|Where-Object{ @($LocalConfig.UpdateScripts[$_] | Where-Object { $_ }).Count })}
                $purpose=($uses -join '・')+'（ローカルDBに適用）'
            }else{
                $purpose=$item.Category -replace '（ローカル）',''
                $key=$purpose+'|'+$item.Name
                $relative=[string]$item.RelativePath
                if(-not $relative -and $repository){
                    $prefix=$repository.TrimEnd('/','\')
                    if($item.Source -eq $prefix){$relative='.'}
                    elseif($item.Source.StartsWith($prefix+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or $item.Source.StartsWith($prefix+'/',[StringComparison]::OrdinalIgnoreCase)){$relative=$item.Source.Substring($prefix.Length+1).Replace('\','/')}
                }
                if(-not $relative){$relative=$item.Source}
                $roots['LOCAL|'+$key]=@{Repository=$display;Path=$relative;Source=$item.Source;Recursive=$item.Recursive}
                [void]$rootKeys.Add($key)
            }
            if($repository){
                $identity=if($item.RepositoryId){$item.RepositoryId}else{$repository}
                $group=$identity+"`n"+$item.Branch+"`n"+$item.Commit
                if(-not $repositories.ContainsKey($group)){
                    $repositories.Add($group,[pscustomobject]@{Name=$display;Branch=$item.Branch;Commit=$item.Commit;Uses=(New-Object 'Collections.Generic.List[string]');UpdatedUTC=$null})
                }
                $repo=$repositories[$group]
                if($purpose -notin $repo.Uses){$repo.Uses.Add($purpose)}
                if($isDb){$repo.UpdatedUTC=$LocalMetadata.LocalUpdatedUTC}
            }
        }elseif($item.Category -in @('FILE','S3')){
            $key=$item.Category+'|'+$item.Name
            $roots[$item.Environment+'|'+$key]=@{Path=$item.Source;Recursive=$item.Recursive}
            [void]$rootKeys.Add($key)
        }
    }
    $scopeNames=@{ddl='DB(DDL)';data='DB(DML)';files='FILE';s3='S3';glue='Glue'}
    $environmentRows=@(foreach($profile in $Profiles){
        $capture=$Snapshots[$profile.Name]
        if($capture){$labels=@($capture.Scopes|ForEach-Object{$scopeNames[$_]}) -join '・'}else{
            $labels='未収集'
            foreach($key in $ProfilePolicies[$profile.Name].Keys){[void]$rootKeys.Add(($key -creplace '^files\|','FILE|' -creplace '^s3\|','S3|'))}
        }
        ,@($profile.Name,$(if($capture){$capture.Timestamp}else{'未収集'}),$labels)
    })
    $gitRows=@(foreach($repo in ($repositories.Values|Sort-Object Name,Branch,Commit)){
        ,@($repo.Name,($repo.Uses -join '・'),$repo.Branch,$repo.Commit,$repo.UpdatedUTC)
    })
    $rootProfiles=@($Profiles|Where-Object{$ProfilePolicies[$_.Name].Count})
    $indexRoots=@{}
    $rootRows=@(foreach($key in ($rootKeys|Sort-Object)){
        $kind,$id=$key.Split('|',2)
        $gitRoot=$roots['LOCAL|'+$key]
        $indexRoots[$key]=@(foreach($profile in (@('LOCAL')+@($Profiles | ForEach-Object Name))){
            $recorded=$roots[$profile+'|'+$key]
            if(-not $recorded){continue}
            $path=if($profile -ceq 'LOCAL'){$recorded.Source}else{$recorded.Path}
            if($path){[pscustomobject]@{Environment=$profile;Path=$path}}
        })
        $gitPath=if($gitRoot){$gitRoot.Path+$(if(-not $gitRoot.Recursive){"`n直下のみ"})}elseif($LocalMetadata){'設定なし'}else{'未収集'}
        $paths=@(foreach($profile in $rootProfiles){
            $root=$roots[$profile.Name+'|'+$key]
            $policyKey=$(if($kind -eq 'FILE'){'files'}else{'s3'})+'|'+$id
            if($root){$root.Path+$(if(-not $root.Recursive){"`n直下のみ"})}
            elseif($ProfilePolicies[$profile.Name].ContainsKey($policyKey)){'未収集'}
            else{'設定なし'}
        })
        ,(@($kind,$id,$(if($gitRoot){$gitRoot.Repository}),$gitPath)+$paths)
    })
    return @{GitRows=$gitRows;EnvironmentRows=$environmentRows;RootHeaders=(@('区分','比較ID','リポジトリ名','Git内の起点')+@($rootProfiles|ForEach-Object{$_.Name+'の起点'}));RootRows=$rootRows;IndexRoots=$indexRoots}
}

function Get-AssetTimestamps([object[]]$Rows,$Snapshots,[object[]]$Inputs,[object[]]$Environments,$Assets) {
    $timestamps=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $tableDates=New-Object 'Collections.Generic.Dictionary[string,datetime]' ([StringComparer]::Ordinal)
    $culture=[Globalization.CultureInfo]::InvariantCulture
    foreach($inputRow in $Inputs){
        if($inputRow.Category -cne 'DBテーブル'){continue}
        $created=[DateTime]::MinValue
        if([DateTime]::TryParse($inputRow.Created,$culture,[Globalization.DateTimeStyles]::None,[ref]$created)){
            $tableDates.Add(($inputRow.Environment+'|'+$inputRow.Name),$created)
        }
    }
    $minEpoch=[DateTimeOffset]::MinValue.ToUnixTimeSeconds()
    $maxEpoch=[DateTimeOffset]::MaxValue.AddHours(-9).ToUnixTimeSeconds()
    foreach($row in $Rows){
        $targetKey=if($row.PSObject.Properties['TargetKey']){$row.TargetKey}else{$row.Key}
        $kind=$targetKey[0]
        $name=$row.Name
        if($kind -ceq 'D' -and $name.StartsWith('table:',[StringComparison]::Ordinal)){
            $name=$name.Substring(6)
        }elseif($kind -cnotin @('F','S','Z','G')){continue}

        $values=@(foreach($environment in $Environments){
            if($environment.Name -ceq 'LOCAL' -and $row.PSObject.Properties['ExpectedMarker']){'—';continue}
            $status=if($environment.Name -eq 'LOCAL'){$row.Reference}else{$row.EnvironmentHashes[$environment.Name]}
            if($status -ceq '取得失敗'){'—';continue}
            if($status -cin @('未収集','（なし）','（点検対象外）','（比較元なし）')){$status;continue}
            if($kind -ceq 'G'){
                $job=$Assets[$environment.Name][$targetKey].GlueDefinition
                $created=if($job.Created){$job.Created}else{'未取得'}
                $modified=if($job.Modified){$job.Modified}else{'未取得'}
                "作成 $created ／ 更新 $modified"
                continue
            }
            if($kind -ceq 'D'){
                $tableKey=$environment.Name+'|'+$name
                if($tableDates.ContainsKey($tableKey)){$tableDates[$tableKey]}else{'未取得'}
                continue
            }
            $capture=$Snapshots[$environment.Name]
            $modifiedTimes=if($capture){$capture.ModifiedTimes}
            $seconds=0L
            if($modifiedTimes -and $modifiedTimes.TryGetValue($targetKey,[ref]$seconds) -and $seconds -ge $minEpoch -and $seconds -le $maxEpoch){
                [DateTimeOffset]::FromUnixTimeSeconds($seconds).UtcDateTime.AddHours(9)
            }else{'未取得'}
        })
        $timestamps.Add($row.Key,$values)
    }
    return ,$timestamps
}

function Get-ComparisonAliasRows([object[]]$Sources) {
    foreach($source in $Sources){
        foreach($record in ($source.Snapshot.Records | Where-Object {$_.Kind -cin @('F','S') -and $_.PSObject.Properties['PhysicalName']} | Sort-Object Name)){
            $slash=$record.Name.IndexOf('/')
            $kind=if($record.Kind -ceq 'F'){'FILE'}else{'S3'}
            ,@($kind,$record.Name.Substring(0,$slash),$source.Name,$record.PhysicalName.Substring($slash+1),$record.Name.Substring($slash+1))
        }
    }
}

function Get-GlueJobAliasRows([object[]]$Sources) {
    foreach($source in $Sources){
        foreach($record in ($source.Snapshot.Records | Where-Object {$_.Kind -ceq 'G' -and $_.PSObject.Properties['PhysicalName']} | Sort-Object Name)){
            ,@($record.Name,$source.Name,$record.PhysicalName)
        }
    }
}
