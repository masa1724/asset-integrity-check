. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Git.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/FolderAssets.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/AssetReleaseRules.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/EnvironmentSelection.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/DB/DbSnapshot.ps1')
function Read-SourceGitValue([string]$Folder,[string[]]$Arguments) {
    $old=$ErrorActionPreference
    try{$ErrorActionPreference='Continue';$value=@(& git -C $Folder @Arguments 2>$null);$code=$LASTEXITCODE}finally{$ErrorActionPreference=$old}
    if($code -ne 0 -or $value.Count -ne 1){return ''};return [string]$value[0]
}
function Get-SourceGitInfo([string]$Folder,$Config) {
    $parent=Get-Item -LiteralPath $Folder
    while($parent -and -not (Test-Path -LiteralPath (Join-Path $parent.FullName '.git'))){$parent=$parent.Parent}
    if(-not $parent){return [ordered]@{Repository='';RepositoryName='';RepositoryId='';RelativePath='';Branch='';Commit=''}}
    $head=Read-SourceGitValue $parent.FullName @('rev-parse','HEAD')
    $branch=Read-SourceGitValue $parent.FullName @('symbolic-ref','--quiet','--short','HEAD')
    if(-not $branch -and $Config.ContainsKey('GitSources')){
        foreach($source in $Config.GitSources){if([IO.Path]::GetFullPath((Join-Path (Get-ToolLocations).Git $source.Folder)) -eq $parent.FullName){$branch=$source.Branch}}
    }
    $origin=Read-SourceGitValue $parent.FullName @('remote','get-url','origin')
    $repositoryName=$parent.Name;$repositoryId=$parent.FullName
    $originHost='';$originPath='';$uri=$null
    if($origin -match '^[a-z][a-z0-9+.-]*://' -and [Uri]::TryCreate($origin,[UriKind]::Absolute,[ref]$uri) -and -not $uri.IsFile){
        $originHost=$uri.Authority;$originPath=$uri.AbsolutePath
    }elseif($origin -match '^(?:[^@/\\]+@)?(?<host>[^:/\\]+):(?<path>[^/\\].*)$' -and $Matches.host.Length -gt 1){
        $originHost=$Matches.host;$originPath=$Matches.path
    }
    if($originHost -and $originPath){
        $decoded=[Uri]::UnescapeDataString(($originPath.Trim('/') -replace '\.git$',''))
        if($decoded){$repositoryName=$decoded;$repositoryId=$originHost.ToLowerInvariant()+'/'+$decoded}
    }
    $relativePath=[IO.Path]::GetFullPath($Folder).Substring($parent.FullName.TrimEnd('\','/').Length).Trim('\','/').Replace('\','/')
    if(-not $relativePath){$relativePath='.'}
    return [ordered]@{Repository=$parent.FullName;RepositoryName=$repositoryName;RepositoryId=$repositoryId;RelativePath=$relativePath;Branch=$branch;Commit=$head}
}
function Collect-LocalInputs([string]$ConfigDirectory,[string]$ReferenceDirectory,[Nullable[bool]]$IncludeLocal) {
    $path=Join-Path $ConfigDirectory 'LOCAL.psd1'
    if(-not (Test-Path -LiteralPath $path)){Write-TaskProgress 'ローカル資材収集' 'LOCAL設定がないため省略します';return $null}
    $cfg=Read-EnvironmentConfig $ConfigDirectory 'LOCAL'
    $enabled=if($null -eq $IncludeLocal){Test-ComparisonLocalDefault $cfg}else{$IncludeLocal}
    if(-not $enabled){Write-TaskProgress 'ローカル資材収集' '今回の比較では省略します';return $null}
    Write-TaskProgress 'ローカル資材収集' 'GitコミットとDB最新化記録を確認しています'
    $localMetadata=Read-LocalExecutionMetadata $ConfigDirectory
    $dbGit=$null
    if($localMetadata.ContainsKey('DbUpdate')){
        $state=$localMetadata.DbUpdate
        $dbGit=Get-GitContext (Resolve-ConfigPath $ConfigDirectory $cfg.GitRoot) -AllowWorkingTreeChanges
        if($state.Status -ne 'Success' -or $state.GitCommit -cne $dbGit.Commit -or $state.PlanSHA256 -cne (Get-LocalPlanId $cfg)){throw 'LOCALのDB最新化が完了していないか、記録が現在の状態と一致しません。DB最新化を再実行してください。'}
    }
    $expectedDdlCommit=if($dbGit){$dbGit.Commit}
    $plan=Get-InspectionPlan $cfg $ConfigDirectory -ExpectedDdlCommit $expectedDdlCommit
    $archiveSpecs=@(Get-ArchiveFileSpecs $cfg)
    $textExtensions=[string[]]@($plan['TextExtensions'] | Where-Object {$_})
    $releasePlan=Get-AssetReleasePlan $cfg $archiveSpecs $textExtensions
    $records=New-Object 'Collections.Generic.List[string]';$scopes=@();$updated=''
    if($dbGit){
        $updated=if($state.UpdatedUTC -is [DateTime]){$state.UpdatedUTC.ToUniversalTime().ToString('o')}else{[string]$state.UpdatedUTC}
        $sql=Get-CollectionSql $plan
        Write-TaskProgress 'ローカル資材収集' 'DB定義を読み取っています'
        $records.AddRange([string[]]@(Invoke-CheckSql $sql.ddl $cfg.Server $cfg.Database $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate))
        Write-TaskProgress 'ローカル資材収集' 'DB登録済みデータを読み取っています'
        $records.AddRange([string[]]@(Invoke-CheckSql $sql.data $cfg.Server $cfg.Database $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate))
        $scopes+=@('ddl','data')
        $dbInfo=[ordered]@{Type='Environment';Name='LOCAL';Server=$cfg.Server;Database=$cfg.Database;Schemas=@($cfg.Schemas);FileRoots=@{};S3Roots=@{};Scopes=@('ddl','data')}
        if($plan.ContainsKey('DdlTables')){$dbInfo.DdlTables=@($plan.DdlTables)}
        $records.AddRange([string[]]@(New-InfoRecords 'input:LOCAL' $dbInfo))
        $dbSource=Get-SourceGitInfo $dbGit.Root $cfg
        $records.AddRange([string[]]@(New-InfoRecords 'db-source' ([ordered]@{Type='DbSource';SourcePath=$dbGit.Root;Repository=$dbSource.Repository;RepositoryName=$dbSource.RepositoryName;RepositoryId=$dbSource.RepositoryId;Branch=$dbSource.Branch;Commit=$dbGit.Commit})))
        $records.AddRange([string[]]@(New-InfoRecords 'db-update' ([ordered]@{Type='DbUpdate';Status=$state.Status;Commit=$state.GitCommit;PlanSHA256=$state.PlanSHA256;Database=$cfg.Database;Server=$cfg.Server})))
    }
    if($localMetadata.ContainsKey('GitSync')){foreach($item in $localMetadata.GitSync){$records.AddRange([string[]]@(New-InfoRecords ('git-sync:'+$item.Folder) ([ordered]@{Type='GitSync';Folder=$item.Folder;SourcePath=$item.Path;Branch=$item.Branch;RequestedCommit=$item.RequestedCommit;Commit=$item.ActualCommit})))}}
    foreach($scope in @(@{Key='FileSets';Kind='F';Scope='files'},@{Key='S3Sets';Kind='S';Scope='s3'})){
        $sets=@($cfg[$scope.Key] | Where-Object{$_ -and ($_.Contains('SourcePath') -or $_.Contains('GitPath'))})
        if(-not $sets.Count){continue}
        $scopes+=$scope.Scope;$ids=@{}
        $setNumber=0
        foreach($set in $sets){
            $setNumber++
            Write-TaskProgress 'ローカル資材収集' ("{0}: {1} を収集しています" -f $scope.Scope,$set.Id) $setNumber $sets.Count
            if($set.Id -cnotmatch '^[a-z][a-z0-9_]*$' -or $ids.ContainsKey($set.Id)){throw 'ローカル資材の比較IDが無効か重複しています。'};$ids[$set.Id]=$true
            $folder=Resolve-AssetFolder $set $ConfigDirectory (Resolve-ConfigPath $ConfigDirectory $cfg.GitRoot)
            $git=Get-SourceGitInfo $folder $cfg
            $mappings=@($releasePlan.Mappings|Where-Object{$_.Kind -ceq $scope.Kind -and $_.Id -ceq $set.Id})
            $explicitPaths=@($mappings|ForEach-Object{$_.From})
            $excluded=@($set['Exclude']|Where-Object{$_ -and -not $_.EndsWith('/') -and $_ -cnotin $explicitPaths})
            $archivePaths=@($archiveSpecs|Where-Object{$_.Kind -ceq $scope.Kind -and $_.Id -ceq $set.Id -and $_.UseReference}|ForEach-Object{$_.Path})
            $bodyPaths=$archivePaths+@($mappings|Where-Object{$_.ReadBody}|ForEach-Object{$_.From})
            $recursive=Get-AssetSetRecursive $set
            $aliases=Get-AssetPathAliases $set $set.Id
            $include=[string[]]@($set['Include'] | Where-Object {$_})
            $directories=$null
            if($scope.Kind -ceq 'F' -and $recursive -and @($include | Where-Object {$_.EndsWith('/')}).Count){
                $directories=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            }
            foreach($file in @(Get-FolderAssets $folder $bodyPaths $recursive -ExplicitPaths $explicitPaths -Exclude $excluded -PathAliases $aliases -Include $include -Directories $directories -TextExtensions $textExtensions)){
                $key=Get-HexKey ($set.Id+'/'+$file.Within)
                $records.Add($scope.Kind+'|'+$key+'|'+$file.SHA256)
                if($null -ne $file.Body){$records.AddRange([string[]]@(Get-BodyRecords $scope.Kind $key $file.SHA256 $file.Body))}
            }
            foreach($directory in $directories){
                $relative=$directory.Substring($folder.TrimEnd('\','/').Length+1).Replace('\','/')+'/'
                if($relative -cnotin $include -or $relative -cin $set['Exclude']){continue}
                $records.Add('R|'+(Get-HexKey ($set.Id+'/'+$relative))+'|'+(Get-BytesSha ([byte[]]@())))
            }
            $afterGit=Get-SourceGitInfo $folder $cfg
            if($afterGit.Commit -cne $git.Commit){throw 'ローカル資材の収集中に収集元のGit HEADが変更されました。'}
            $source=[ordered]@{Type='LocalSource';Scope=$scope.Scope;Id=$set.Id;SourcePath=$folder;Repository=$git.Repository;RepositoryName=$git.RepositoryName;RepositoryId=$git.RepositoryId;RelativePath=$git.RelativePath;Branch=$git.Branch;Commit=$git.Commit;Recursive=$recursive}
            $records.AddRange([string[]]@(New-InfoRecords ($scope.Scope+':'+$set.Id) $source))
            if($scope.Kind -eq 'S' -and $set.ContainsKey('Markers')){
                foreach($marker in @(Get-ScopedS3Markers $set)){$records.Add('Z|'+(Get-HexKey ($set.Id+'/'+$marker))+'|'+(Get-BytesSha ([byte[]]@())))}
            }
        }
    }
    if($dbGit -and (Get-GitContext $dbGit.Root -AllowWorkingTreeChanges).Commit -cne $dbGit.Commit){throw 'ローカル収集中にDB資材のGit HEADが変更されました。'}
    if(-not $scopes.Count){Write-TaskProgress 'ローカル資材収集' '収集対象がないため省略します';return $null}
    $metadata = [ordered]@{
        Environment = $cfg.Name
        PlanId = Get-CollectionPlanId $plan
        Scopes = $scopes
        TextExtensions = $textExtensions
        CollectedUTC = [DateTime]::UtcNow.ToString('o')
        LocalUpdatedUTC = $updated
    }
    foreach($key in @('DbUpdate','GitSync')){if($localMetadata.ContainsKey($key)){$metadata[$key]=$localMetadata[$key]}}
    if($releasePlan.Signature){$metadata.ReleaseRulesSHA256=$releasePlan.Signature}
    New-Item -ItemType Directory -Force -Path $ReferenceDirectory|Out-Null
    $snapshotPath=Join-Path $ReferenceDirectory 'LOCAL_snapshot.txt'
    Write-TaskProgress 'ローカル資材収集' '収集結果を保存しています'
    Write-Utf8 ($snapshotPath+'.partial') ((New-SnapshotHeader $metadata) + $records.ToArray())
    Move-Item -LiteralPath ($snapshotPath+'.partial') -Destination $snapshotPath -Force
    foreach($obsoleteName in @('baseline.json','baseline.sha256','sources.json')){
        $obsoletePath=Join-Path $ReferenceDirectory $obsoleteName
        if(Test-Path -LiteralPath $obsoletePath -PathType Leaf){
            Remove-Item -LiteralPath $obsoletePath -Force -ErrorAction Stop
        }
    }
    Write-TaskProgress 'ローカル資材収集' '完了しました'
    return $metadata
}
