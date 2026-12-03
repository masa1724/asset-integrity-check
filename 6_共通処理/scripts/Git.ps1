function Get-GitContext([string]$Root, [switch]$AllowWorkingTreeChanges) {
    $repo = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\','/')
    $commitOutput = @(& git -C $repo rev-parse HEAD)
    if ($LASTEXITCODE -ne 0 -or $commitOutput.Count -ne 1) { throw 'Cannot read Git commit.' }
    $commit = $commitOutput[0].Trim()
    if (-not $AllowWorkingTreeChanges) {
        $dirty = @(& git -C $repo status --porcelain --untracked-files=all)
        if ($LASTEXITCODE -ne 0 -or $dirty.Count) { throw 'The source Git checkout must be clean.' }
    }
    $rootOutput = @(& git -C $repo rev-parse --show-toplevel)
    if ($LASTEXITCODE -ne 0 -or [IO.Path]::GetFullPath($rootOutput[0]) -ne $repo) { throw 'GitRoot must be the repository root.' }
    return @{ Root=$repo; Commit=$commit }
}
function Assert-GitPath([string]$Relative) {
    if (-not $Relative -or [IO.Path]::IsPathRooted($Relative) -or $Relative -match '([\\":\r\n\t]|(^|/)\.\.(/|$))') { throw "Invalid Git relative path: $Relative" }
}
function Get-GitBlobBytes([string]$Root, [string]$Commit, [string]$Relative, [switch]$HashOnly) {
    Assert-GitPath $Relative
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = 'git'
    $start.Arguments = '-C "' + $Root.TrimEnd('\') + '" cat-file blob "' + $Commit + ':' + $Relative + '"'
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    $errorTask = $process.StandardError.ReadToEndAsync()
    $stream = New-Object IO.MemoryStream
    try {
        if ($HashOnly) {
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $hash = $sha.ComputeHash($process.StandardOutput.BaseStream) } finally { $sha.Dispose() }
        } else { $process.StandardOutput.BaseStream.CopyTo($stream) }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw ('Cannot read Git blob: ' + $Relative) }
        if ($HashOnly) { return [BitConverter]::ToString($hash).Replace('-','') }
        return ,$stream.ToArray()
    } finally { $stream.Dispose(); $process.Dispose() }
}
