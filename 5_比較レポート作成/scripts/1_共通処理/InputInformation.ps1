function Get-InputInformation($Snapshot,[string]$Environment,[string]$Archive,[bool]$FileDirectoriesCollected=$false) {
    function Format-DatabaseDate($Value){if($Value -is [DateTime]){return $Value.ToString('yyyy-MM-ddTHH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)};return [string]$Value}
    $rows=@()
    foreach($record in $Snapshot.Records){
        if($record.Kind -ne 'I'){continue}
        $value=[Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json
        $row=[ordered]@{Category='';Environment=$Environment;Name='';Source='';Branch='';Commit='';Created='';Modified='';Note=''}
        switch($value.Type){
            'GitSync' {$row.Category='Git取得（直近成功）';$row.Name=$value.Folder;$row.Source=$value.SourcePath;$row.Branch=$value.Branch;$row.Commit=$value.Commit;$row.Note='取得時の指定コミット: '+$value.RequestedCommit;$rows+=[pscustomobject]$row}
            'DbUpdate' {$row.Category='DB最新化';$row.Name=$value.Database;$row.Source=$value.Server;$row.Commit=$value.Commit;$row.Note='成功 / 適用条件の識別ハッシュ: '+$value.PlanSHA256;$rows+=[pscustomobject]$row}
            'DbSource' {$row.Category='DB適用資材';$row.Name='DDL・DML';$row.Source=$value.SourcePath;$row.Branch=$value.Branch;$row.Commit=$value.Commit;$row.Note='LOCAL DB最新化に使用したGit確定コミット';$rows+=[pscustomobject]$row}
            'DbTable' {$row.Category='DBテーブル';$row.Name=$value.Table;$row.Created=Format-DatabaseDate $value.CreatedDate;$row.Modified=Format-DatabaseDate $value.ModifiedDate;$row.Note='SQL Serverローカル時刻（ハッシュ対象外）';$rows+=[pscustomobject]$row}
            'LocalSource' {$row.Category=if($value.Scope -eq 'files'){'FILE（ローカル）'}else{'S3（ローカル）'};$row.Name=$value.Id;$row.Source=$value.SourcePath;$row.Branch=$value.Branch;$row.Commit=$value.Commit;$row.Note=if($value.Commit){'HEADは元となるコミット。実ファイルの内容はハッシュで比較'}else{'Git情報は未取得'};if($value.PSObject.Properties['Recursive']){$row.Note+=' / 再帰検索: '+$(if($value.Recursive){'有効'}else{'無効（直下のみ）'})};$rows+=[pscustomobject]$row}
            'Environment' {
                if($value.Name -cne $Environment){throw 'Input environment metadata does not match the result header.'}
                $row.Category='DB';$row.Name=$value.Database;$row.Source=$value.Server;$row.Note='スキーマ: '+($value.Schemas -join ',');$rows+=[pscustomobject]$row
                if($value.PSObject.Properties['DdlTables']){
                    foreach($table in $value.DdlTables){$rows+=[pscustomobject]@{Category='DDL比較対象';Environment=$Environment;Name=((Quote-Sql $table.Schema)+'.'+(Quote-Sql $table.Table));Source='';Branch='';Commit='';Created='';Modified='';Note='指定DDLのCREATE TABLEから抽出（DML対象とは独立）'}}
                }
                foreach($kind in @(@{Key='FileRoots';Category='FILE'},@{Key='S3Roots';Category='S3'})){
                    foreach($property in $value.($kind.Key).PSObject.Properties){
                        $modeKey=if($kind.Category -eq 'FILE'){'FileRecursive'}else{'S3Recursive'};$recursive=$true
                        if($value.PSObject.Properties[$modeKey] -and $value.$modeKey.PSObject.Properties[$property.Name]){$recursive=[bool]$value.$modeKey.($property.Name)}
                        $note='収集時点の比較起点 / 再帰検索: '+$(if($recursive){'有効'}else{'無効（直下のみ）'})
                        if($kind.Category -ceq 'FILE'){$note+=' / フォルダの有無: '+$(if($FileDirectoriesCollected){'収集済み'}else{'未収集'})}
                        $rows+=[pscustomobject]@{Category=$kind.Category;Environment=$Environment;Name=$property.Name;Source=[string]$property.Value;Branch='';Commit='';Created='';Modified='';Note=$note}
                    }
                }
            }
            default {throw 'Unknown input metadata type.'}
        }
    }
    if($Archive){$rows+=[pscustomobject]@{Category='収集ファイル';Environment=$Environment;Name=[IO.Path]::GetFileName($Archive);Source=[IO.Path]::GetFullPath($Archive);Branch='';Commit='';Created='';Modified='';Note='比較に使用した収集結果'}}
    return $rows
}

function Get-AssetTimestamps([object[]]$Rows,$Snapshots,[object[]]$Inputs,[object[]]$Environments) {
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
        $kind=$row.Key[0]
        $name=$row.Name
        if($kind -ceq 'D' -and $name.StartsWith('table:',[StringComparison]::Ordinal)){
            $name=$name.Substring(6);$dateKind='作成日時（SQL Server時刻）'
        }elseif($kind -ceq 'F'){
            $dateKind='最終更新日時（JST）'
        }elseif($kind -cin @('S','Z')){
            $dateKind='LastModified（JST）'
        }else{continue}

        $values=@(foreach($environment in $Environments){
            $status=$row.EnvironmentHashes[$environment.Name]
            if($status -cin @('未収集','（なし）','（点検対象外）')){$status;continue}
            if($kind -ceq 'D'){
                $tableKey=$environment.Name+'|'+$name
                if($tableDates.ContainsKey($tableKey)){$tableDates[$tableKey]}else{'未取得'}
                continue
            }
            $modifiedTimes=$Snapshots[$environment.Name].ModifiedTimes
            $seconds=0L
            if($modifiedTimes.TryGetValue($row.Key,[ref]$seconds) -and $seconds -ge $minEpoch -and $seconds -le $maxEpoch){
                [DateTimeOffset]::FromUnixTimeSeconds($seconds).UtcDateTime.AddHours(9)
            }else{'未取得'}
        })
        $timestamps.Add($row.Key,[pscustomobject]@{DateKind=$dateKind;Values=$values})
    }
    return ,$timestamps
}
