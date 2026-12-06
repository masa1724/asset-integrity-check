function Invoke-SourceGit([string[]]$Arguments) {
    $previous=$ErrorActionPreference
    try { $ErrorActionPreference='Continue'; $output=@(& git @Arguments 2>&1); $code=$LASTEXITCODE }
    finally { $ErrorActionPreference=$previous }
    if ($code -ne 0) {
        $message=($output | ForEach-Object { [string]$_ }) -join "`n"
        $message=[regex]::Replace($message,'(https?://)[^/@\s]+@','$1***@')
        throw "Git source synchronization failed ($code): $message"
    }
    return @($output | ForEach-Object { [string]$_ })
}

function Assert-ManagedGitFolder([string]$WorkspaceRoot,[string]$Directory) {
    $workspace=[IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd('\','/')
    $root=[IO.Path]::GetFullPath((Join-Path $workspace '2_Git資材の取得/outputs')).TrimEnd('\','/')
    $target=[IO.Path]::GetFullPath($Directory).TrimEnd('\','/')
    if (-not $target.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or (Split-Path $target -Parent) -ne $root) { throw 'Git destination must be a direct child of 2_Git資材の取得/outputs.' }
    foreach ($path in @((Join-Path $workspace '2_Git資材の取得'),$root,$target,(Join-Path $target '.git'))) {
        if (Test-Path -LiteralPath $path) {
            $item=Get-Item -LiteralPath $path -Force
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Git working folders must be regular directories, not links or external worktrees.' }
        }
    }
}

function Assert-ManagedRepository($Plan,[string]$WorkspaceRoot) {
    Assert-ManagedGitFolder $WorkspaceRoot $Plan.Path
    if (-not (Test-Path -LiteralPath (Join-Path $Plan.Path '.git') -PathType Container)) { throw 'The managed folder is not a regular Git clone.' }
    $root=@(Invoke-SourceGit @('-C',$Plan.Path,'rev-parse','--show-toplevel'))
    if ($root.Count -ne 1 -or [IO.Path]::GetFullPath($root[0]).TrimEnd('\','/') -ne $Plan.Path) { throw 'Git repository root does not match its managed destination.' }
    $origin=@(Invoke-SourceGit @('-C',$Plan.Path,'remote','get-url','origin'))
    if ($origin.Count -ne 1 -or $origin[0] -cne $Plan.Url) { throw "Configured URL does not match origin in 2_Git資材の取得/outputs/$($Plan.Folder)." }
}

function Sync-ManagedGitSources($Config,[string]$WorkspaceRoot) {
    if (-not $Config.ContainsKey('GitSources') -or -not @($Config.GitSources).Count) { throw 'Configure Git_Sources in LOCAL.psd1 before SyncSources.' }
    $plans=@(); $folders=@{}
    foreach ($source in $Config.GitSources) {
        foreach ($key in @('Folder','Url','Branch')) { if (-not $source.ContainsKey($key) -or $source[$key] -isnot [string] -or -not $source[$key].Trim()) { throw "Git_Sources requires $key." } }
        if ($source.Folder -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -or $source.Folder -ieq 'git-sync.json' -or $folders.ContainsKey($source.Folder)) { throw 'Git_Sources Folder must be a unique simple folder name; git-sync.json is reserved.' }
        $folders[$source.Folder]=$true
        [void](Invoke-SourceGit @('check-ref-format','--branch',$source.Branch))
        $commit=if ($source.ContainsKey('Commit') -and $source.Commit) { [string]$source.Commit } else { 'HEAD' }
        if ($commit -cne 'HEAD' -and $commit -notmatch '^[0-9a-fA-F]{7,64}$') { throw 'Commit must be HEAD, empty, or a hexadecimal commit hash (7 to 64 characters).' }
        $path=[IO.Path]::GetFullPath((Join-Path (Join-Path $WorkspaceRoot '2_Git資材の取得/outputs') $source.Folder)).TrimEnd('\','/')
        $plan=[pscustomobject]@{Folder=$source.Folder;Url=$source.Url;Branch=$source.Branch;Commit=$commit;Path=$path}
        Assert-ManagedGitFolder $WorkspaceRoot $path
        if (Test-Path -LiteralPath $path) {
            if (Test-Path -LiteralPath (Join-Path $path '.git')) { Assert-ManagedRepository $plan $WorkspaceRoot }
            elseif (@(Get-ChildItem -LiteralPath $path -Force).Count) { throw "Refusing to overwrite a non-Git folder: 2_Git資材の取得/outputs/$($source.Folder)." }
        }
        $plans+=$plan
    }
    $results=@();$repositoryNumber=0
    foreach ($plan in $plans) {
        $repositoryNumber++
        Write-TaskProgress 'Git同期' ("{0}: 同期を開始します" -f $plan.Folder) $repositoryNumber $plans.Count
        Assert-ManagedGitFolder $WorkspaceRoot $plan.Path
        $fresh=-not (Test-Path -LiteralPath (Join-Path $plan.Path '.git'))
        if ($fresh) {
            New-Item -ItemType Directory -Force -Path (Split-Path $plan.Path -Parent) | Out-Null
            Write-TaskProgress 'Git同期' ("{0}: cloneしています" -f $plan.Folder) $repositoryNumber $plans.Count
            [void](Invoke-SourceGit @('clone','--no-checkout','--origin','origin','--',$plan.Url,$plan.Path))
        }
        Assert-ManagedRepository $plan $WorkspaceRoot
        $remote='refs/remotes/origin/'+$plan.Branch
        Write-TaskProgress 'Git同期' ("{0}: fetchしています" -f $plan.Folder) $repositoryNumber $plans.Count
        [void](Invoke-SourceGit @('-C',$plan.Path,'fetch','--prune','origin',('+refs/heads/'+$plan.Branch+':'+$remote)))
        $selected=$null
        if ($plan.Commit -cne 'HEAD') {
            $selected=@(Invoke-SourceGit @('-C',$plan.Path,'rev-parse','--verify',($plan.Commit+'^{commit}')))[-1]
            [void](Invoke-SourceGit @('-C',$plan.Path,'merge-base','--is-ancestor',$selected,$remote))
        }
        # User-authorized destructive operations are restricted to verified managed clones.
        Assert-ManagedRepository $plan $WorkspaceRoot
        if (-not $fresh) { [void](Invoke-SourceGit @('-C',$plan.Path,'reset','--hard','HEAD')) }
        [void](Invoke-SourceGit @('-C',$plan.Path,'clean','-fdx'))
        [void](Invoke-SourceGit @('-C',$plan.Path,'checkout','--force','-B',$plan.Branch,$remote))
        [void](Invoke-SourceGit @('-C',$plan.Path,'branch',('--set-upstream-to=origin/'+$plan.Branch),$plan.Branch))
        Write-TaskProgress 'Git同期' ("{0}: pullしています ({1})" -f $plan.Folder,$plan.Branch) $repositoryNumber $plans.Count
        [void](Invoke-SourceGit @('-C',$plan.Path,'pull','--ff-only','origin',$plan.Branch))
        if ($selected) { [void](Invoke-SourceGit @('-C',$plan.Path,'checkout','--force','--detach',$selected)) }
        [void](Invoke-SourceGit @('-C',$plan.Path,'clean','-fdx'))
        $head=@(Invoke-SourceGit @('-C',$plan.Path,'rev-parse','HEAD'))[-1]
        $results+=[pscustomobject]@{Folder=$plan.Folder;Path=$plan.Path;Branch=$plan.Branch;RequestedCommit=$plan.Commit;ActualCommit=$head;UpdatedUTC=[DateTime]::UtcNow.ToString('o')}
        Write-Host "SUCCESS: $($plan.Folder) $head"
        Write-TaskProgress 'Git同期' ("{0}: 同期が完了しました" -f $plan.Folder) $repositoryNumber $plans.Count
    }
    return $results
}
