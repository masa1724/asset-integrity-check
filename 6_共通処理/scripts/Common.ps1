Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

function Write-TaskProgress([string]$Activity,[string]$Status,[int]$Current=0,[int]$Total=0,[hashtable]$Throttle) {
    $now=Get-Date
    if($null -ne $Throttle){
        if($Current -gt 1 -and $Current -lt $Total -and $Throttle.ContainsKey('Next') -and $now -lt $Throttle.Next){return}
        $Throttle.Next=$now.AddSeconds(10)
    }
    $count=if($Total -gt 0){' ({0}/{1})' -f $Current,$Total}else{''}
    # Keep progress off the success stream used for snapshots and function results.
    Write-Host ('[{0:HH:mm:ss}] [{1}] {2}{3}' -f $now,$Activity,$Status,$count)
}

function Write-Utf8([string]$Path, [string[]]$Lines) {
    [IO.File]::WriteAllText($Path, (($Lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding $false))
}
function Get-HexKey([string]$Value) {
    ([BitConverter]::ToString([Text.Encoding]::Unicode.GetBytes($Value))).Replace('-', '')
}
function Get-Sha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Quote-Sql([string]$Value) { '[' + $Value.Replace(']', ']]') + ']' }
function Literal-Sql([string]$Value) { "N'" + $Value.Replace("'", "''") + "'" }
function Quote-Sh([string]$Value) {
    if ($Value -match "[\r\n\x00]") { throw 'Control character in shell configuration.' }
    "'" + $Value.Replace("'", "'`"'`"'") + "'"
}
function Invoke-CheckSql([string]$Query, [string]$Server, [string]$Database, [string]$UserName = '', [string]$Password = '', [bool]$TrustServerCertificate = $false) {
    $tmp = [IO.Path]::GetTempFileName()
    $out = [IO.Path]::GetTempFileName()
    try {
        # A BOM makes Unicode SQL input independent of the OS code page.
        [IO.File]::WriteAllText($tmp, $Query, [Text.Encoding]::Unicode)
        # -h cannot be combined with -y 0. The hex key and body chunk from Emit-Snapshot.sql fit within 8000 characters.
        $sqlArgs = @('-S', $Server, '-d', $Database, '-b', '-r', '1', '-h', '-1', '-y', '8000', '-w', '65535', '-x', '-f', '65001', '-l', '30', '-t', '600', '-i', $tmp, '-o', $out)
        if ($UserName) { $sqlArgs += @('-U', $UserName) } else { $sqlArgs += '-E' }
        Invoke-SqlCommand $sqlArgs $UserName $Password -TrustServerCertificate $TrustServerCertificate
        if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed ($LASTEXITCODE)." }
        $lines = @([IO.File]::ReadAllLines($out, [Text.Encoding]::UTF8) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($line in $lines) {
            if ($line -cnotmatch '^[DMTLI]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}$' -and $line -cnotmatch '^B\|[DMTLI]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}\|[1-9][0-9]*\|(?:[0-9A-F]{2})*$') { throw "Invalid SQL result: $line" }
        }
        return $lines
    } finally { Remove-Item -LiteralPath $tmp, $out -Force -ErrorAction SilentlyContinue }
}
function Test-TextAsset([string]$Name) { $Name -match '(?i)\.(sh|json|py|txt|conf|env)\z' }
function Get-BodyRecords([string]$Kind, [string]$Key, [string]$Hash, [byte[]]$Bytes) {
    $hex = [BitConverter]::ToString($Bytes).Replace('-','')
    $sequence=1
    if (-not $hex.Length) { return "B|$Kind|$Key|$Hash|1|" }
    for ($offset=0; $offset -lt $hex.Length; $offset+=2000) {
        'B|' + $Kind + '|' + $Key + '|' + $Hash + '|' + $sequence + '|' + $hex.Substring($offset,[Math]::Min(2000,$hex.Length-$offset))
        $sequence++
    }
}
function New-SnapshotHeader($Metadata) {
    $json = ConvertTo-Json -InputObject $Metadata -Depth 12
    return @('---') + @($json -split '\r?\n') + @('---','V|2')
}
function Write-SnapshotZip([string]$Path, [string[]]$Lines) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::Open([IO.Path]::GetFullPath($Path),[IO.Compression.ZipArchiveMode]::Create)
    try {
        $entry=$zip.CreateEntry('snapshot.txt',[IO.Compression.CompressionLevel]::Optimal)
        $stream=$entry.Open()
        try {
            $bytes=[Text.Encoding]::UTF8.GetBytes(($Lines -join "`n")+"`n")
            $stream.Write($bytes,0,$bytes.Length)
        } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
}
function Invoke-SqlCommand([string[]]$SqlArgs, [string]$UserName, [string]$Password, [bool]$TrustServerCertificate = $false) {
    if ($UserName -and -not $Password) { throw 'SQL authentication requires Password in the selected environment config.' }
    if ($TrustServerCertificate) { $SqlArgs += '-C' }
    $oldPassword = $env:SQLCMDPASSWORD
    $oldStartup = $env:SQLCMDINI
    try {
        $env:SQLCMDPASSWORD = if ($UserName) { $Password } else { $null }
        $env:SQLCMDINI = $null
        & sqlcmd @SqlArgs
        if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed ($LASTEXITCODE)." }
    } finally { $env:SQLCMDPASSWORD = $oldPassword; $env:SQLCMDINI = $oldStartup }
}
function Get-ConfigKeyMap {
    return [ordered]@{
        Name='Common_EnvironmentId';Role='Common_Role';Platform='Common_Platform'
        Server='Common_DBServer';Database='Common_DBName';User='Common_DBUser';Password='Common_DBPassword'
        TrustServerCertificate='Common_DBTrustServerCertificate'
        GitSources='Git_Sources'
        GitRoot='LocalDb_SqlGitRoot';DatabaseCollation='LocalDb_Collation';UpdateScripts='LocalDb_SqlFiles'
        Schemas='Collect_Schemas';DmlTables='Collect_DmlTables'
        SqlcmdPath='Collect_SqlcmdPath'
        CollectFILE='Collect_FileEnabled';CollectS3='Collect_S3Enabled';FileRoots='Collect_FileRoots';S3Roots='Collect_S3Roots'
        SshHost='Collect_SshHost';SshPort='Collect_SshPort';SshUser='Collect_SshUser'
        SecondSshHost='Collect_SecondSshHost';SecondSshPort='Collect_SecondSshPort';SecondSshUser='Collect_SecondSshUser'
        # Old collection keys remain readable when users update an existing config.
        TeraTermPath='Collect_TeraTermPath';SshPassword='Collect_SshPassword';SshPrompt='Collect_SshPrompt'
        SecondSshPassword='Collect_SecondSshPassword';SecondSshPrompt='Collect_SecondSshPrompt'
        CollectLocal='Compare_CollectLocal';FileSets='Compare_FileSets';S3Sets='Compare_S3Sets';DiffMaxLines='Compare_DiffMaxLines'
        ArchiveFiles='Compare_ArchiveFiles';EclipseFolder='Compare_EclipseFolder'
        ReportOrder='Compare_ReportOrder'
    }
}
function ConvertFrom-EnvironmentConfig([Collections.IDictionary]$Data) {
    $map=Get-ConfigKeyMap;$public=@{};$normalized=@{}
    # Keep existing config files readable after renaming public keys.
    $legacyAliases=@{
        CollectFS='CollectFILE'
        Common_Name='Name'
        Common_Server='Server'
        Common_Database='Database'
        Common_User='User'
        Common_Password='Password'
        LocalDb_GitRoot='GitRoot'
        LocalDb_UpdateScripts='UpdateScripts'
        LocalDb_DatabaseCollation='DatabaseCollation'
    }
    foreach($key in $map.Keys){$public[$map[$key]]=$key}
    foreach($key in $Data.Keys){
        $internal=if($public.ContainsKey($key)){$public[$key]}elseif($map.Contains($key)){$key}elseif($legacyAliases.ContainsKey($key)){$legacyAliases[$key]}else{throw "Unknown config key: $key"}
        if($normalized.ContainsKey($internal)){throw "Conflicting config keys for $($map[$internal]). Keep only $($map[$internal])."}
        $normalized[$internal]=$Data[$key]
    }
    return $normalized
}
function Import-EnvironmentConfigData([string]$Path) {
    Normalize-EnvironmentConfig (ConvertFrom-EnvironmentConfig (Import-PowerShellDataFile $Path))
}
function Read-EnvironmentConfig([string]$Directory, [string]$Environment) {
    if ($Environment -notmatch '^[A-Za-z][A-Za-z0-9_-]*$') { throw 'Invalid environment name.' }
    $path = Join-Path $Directory ($Environment + '.psd1')
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Config not found: $path. Copy and edit the corresponding .example.psd1." }
    $cfg = Import-EnvironmentConfigData $path
    if ($cfg.Name -cne $Environment) { throw 'Environment does not match config Common_EnvironmentId.' }
    foreach ($key in @('Server','Database','User','Password')) {
        if (-not $cfg.ContainsKey($key)) { throw "Required config entry is missing: $((Get-ConfigKeyMap)[$key])" }
    }
    if (-not $cfg.Server -or -not $cfg.Database) { throw 'Common_DBServer and Common_DBName are required.' }
    if ($cfg.User -and -not $cfg.Password) { throw 'Common_DBPassword is required when Common_DBUser is set.' }
    return $cfg
}
function Resolve-ConfigPath([string]$Directory, [string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) { return [IO.Path]::GetFullPath($Path) }
    return [IO.Path]::GetFullPath((Join-Path $Directory $Path))
}
function Get-TargetScopes($Config) {
    $scopes=@('ddl','data')
    foreach($item in @(@{Flag='CollectFILE';Root='FileRoots';Scope='files'},@{Flag='CollectS3';Root='S3Roots';Scope='s3'})){
        $roots=if($Config.ContainsKey($item.Root)){$Config[$item.Root]}else{@{}}
        if($roots -isnot [Collections.IDictionary]){throw "$((Get-ConfigKeyMap)[$item.Root]) must be a dictionary."}
        if($Config.ContainsKey($item.Flag)){
            # Legacy flags take precedence so existing disabled roots stay disabled.
            if($Config[$item.Flag] -isnot [bool]){throw "$((Get-ConfigKeyMap)[$item.Flag]) must be true or false."}
            $enabled=$Config[$item.Flag]
        }else{$enabled=$roots.Count -gt 0}
        if($enabled){$scopes+=$item.Scope}
    }
    if($Config.Platform -eq 'Windows' -and $scopes.Count -gt 2){throw 'The Windows collector supports DB collection only. Use empty Collect_FileRoots/Collect_S3Roots, or a Linux collector.'}
    return $scopes
}
function Get-BytesSha([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') } finally { $sha.Dispose() }
}
function Get-LocalPlanId($Config) {
    $plan = [ordered]@{}
    $plan['RefreshMode']='RebuildDatabase-v1'
    foreach ($key in @('Name','Server','Database','DatabaseCollation','User','GitRoot','UpdateScripts')) { $plan[$key] = $Config[$key] }
    # Length-prefixed strings and sorted dictionary keys are stable across PS versions/processes.
    function Convert-PlanValue($Value) {
        if ($null -eq $Value) { return 'null;' }
        if ($Value -is [Collections.IDictionary]) {
            $keys = [string[]]@($Value.Keys)
            [Array]::Sort($keys, [StringComparer]::Ordinal)
            $parts = @(foreach ($key in $keys) { (Convert-PlanValue $key) + (Convert-PlanValue $Value[$key]) })
            return 'map{' + ($parts -join '') + '}'
        }
        if ($Value -is [Array]) {
            return 'array[' + (@(foreach ($item in $Value) { Convert-PlanValue $item }) -join '') + ']'
        }
        $text = [Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture)
        return $Value.GetType().FullName + ':' + $text.Length + ':' + $text
    }
    Get-BytesSha ([Text.Encoding]::UTF8.GetBytes((Convert-PlanValue $plan)))
}
function Assert-Package([string]$Directory) {
    foreach ($line in [IO.File]::ReadAllLines((Join-Path $Directory 'checksums.txt'))) {
        if ($line -notmatch '^([0-9A-F]{64})  ((?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+)$') { throw 'Invalid package checksum list.' }
        $expectedHash=$Matches[1]; $relative=$Matches[2]
        if (@($relative.Split('/') | Where-Object { $_ -in @('.','..') }).Count) { throw 'Invalid package checksum path.' }
        if ((Get-Sha (Join-Path $Directory $relative)) -ne $expectedHash) { throw "Package file changed: $relative" }
    }
    $id = [IO.File]::ReadAllText((Join-Path $Directory 'package.id')).Trim()
    if ((Get-Sha (Join-Path $Directory 'checksums.txt')) -ne $id) { throw 'Package identity mismatch.' }
    return $id
}
function Write-PackageChecksums([string]$Directory) {
    $base = [IO.Path]::GetFullPath($Directory).TrimEnd('\','/')
    $lines = @(Get-ChildItem -LiteralPath $base -File -Recurse | Where-Object {
        $_.FullName -ne (Join-Path $base 'checksums.txt') -and $_.FullName -ne (Join-Path $base 'package.id')
    } | Sort-Object FullName | ForEach-Object { (Get-Sha $_.FullName) + '  ' + $_.FullName.Substring($base.Length+1).Replace('\','/') })
    Write-Utf8 (Join-Path $base 'checksums.txt') $lines
    $id = Get-Sha (Join-Path $base 'checksums.txt')
    Write-Utf8 (Join-Path $base 'package.id') $id
    return $id
}
. (Join-Path $PSScriptRoot 'ArchiveSettings.ps1')
. (Join-Path $PSScriptRoot 'AssetSettings.ps1')
. (Join-Path $PSScriptRoot 'ConfigSettings.ps1')
. (Join-Path $PSScriptRoot 'DdlTableSelection.ps1')
