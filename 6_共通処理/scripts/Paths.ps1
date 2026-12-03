function Get-ToolRoot { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..')) }
function Get-ToolLocations([string]$Root=(Get-ToolRoot)) {
    $report=Join-Path $Root '5_比較レポート作成/outputs'
    return @{Root=$Root;Config=(Join-Path $Root '1_設定');Git=(Join-Path $Root '2_Git資材の取得/outputs');LocalDb=(Join-Path $Root '3_ローカルDB最新化/outputs');Collection=(Join-Path $Root '4_環境情報の収集');Returned=(Join-Path $Root '4_環境情報の収集/outputs');Report=$report;Reference=(Join-Path $report '1_ローカル資材の収集結果')}
}
function Get-LocalMetadataPath([string]$ConfigDirectory,[ValidateSet('DbUpdate','GitSync')][string]$Name='DbUpdate') {
    $relative=if($Name -eq 'GitSync'){'../2_Git資材の取得/outputs/git-sync.json'}else{'../3_ローカルDB最新化/outputs/db-update.json'}
    Resolve-ConfigPath $ConfigDirectory $relative
}
function Read-LocalMetadata([string]$Path) {
    $data=@{}
    if(Test-Path -LiteralPath $Path){$parsed=[IO.File]::ReadAllText($Path)|ConvertFrom-Json;foreach($property in $parsed.PSObject.Properties){$data[$property.Name]=$property.Value}}
    return $data
}
function Write-LocalMetadata([string]$Path,$Data) {
    New-Item -ItemType Directory -Force -Path (Split-Path ([IO.Path]::GetFullPath($Path)) -Parent)|Out-Null
    Write-Utf8 ($Path+'.partial') (ConvertTo-Json -InputObject $Data -Depth 12)
    Move-Item -LiteralPath ($Path+'.partial') -Destination $Path -Force
}
function Set-LocalMetadata([string]$ConfigDirectory,[string]$Name,$Value) {
    $path=Get-LocalMetadataPath $ConfigDirectory $Name
    Write-LocalMetadata $path @{$Name=$Value}
}
function Read-LocalExecutionMetadata([string]$ConfigDirectory) {
    $data=@{}
    foreach($name in @('DbUpdate','GitSync')){
        $record=Read-LocalMetadata (Get-LocalMetadataPath $ConfigDirectory $name)
        if($record.ContainsKey($name)){$data[$name]=$record[$name]}
    }
    return $data
}
function Get-TargetConfigs([string]$Directory) {
    $items=@(foreach($file in Get-ChildItem -LiteralPath $Directory -Filter '*.psd1' -File) {
        if($file.Name.EndsWith('.example.psd1',[StringComparison]::OrdinalIgnoreCase)){continue}
        $item=Import-EnvironmentConfigData $file.FullName
        if($item.Role -ne 'Target'){continue}
        if($item.Name -cne $file.BaseName -or $item.Name -cnotmatch '^[A-Za-z][A-Za-z0-9_-]*$' -or $item.Name -ieq 'LOCAL'){throw 'Config Common_Name must match its filename and be a unique environment ID.'}
        [void](Get-TargetScopes $item)
        $display=if($item.ContainsKey('DisplayName')){[string]$item.DisplayName}else{$item.Name}
        $order=if($item.ContainsKey('ReportOrder')){$item.ReportOrder}else{0}
        if(-not $display.Trim() -or $order -isnot [int]){throw 'Invalid DisplayName or ReportOrder.'}
        [pscustomobject]@{Name=$item.Name;DisplayName=$display;ReportOrder=$order;Scopes=@(Get-TargetScopes $item);Config=$item}
    })
    if($items.Count -gt 60){throw 'At most 60 environments are supported.'}
    return @($items | Sort-Object ReportOrder,Name)
}
function Convert-CanonicalValue($Value) {
    if($null -eq $Value){return 'null;'}
    if($Value -is [Collections.IDictionary]){$keys=[string[]]@($Value.Keys);[Array]::Sort($keys,[StringComparer]::Ordinal);return 'map{'+(@(foreach($k in $keys){(Convert-CanonicalValue $k)+(Convert-CanonicalValue $Value[$k])}) -join '')+'}'}
    if($Value -is [Array]){return 'array['+(@(foreach($v in $Value){Convert-CanonicalValue $v}) -join '')+']'}
    $s=[Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture);return $Value.GetType().FullName+':'+$s.Length+':'+$s
}
function Get-CollectionPlanId($Plan) { Get-BytesSha ([Text.Encoding]::UTF8.GetBytes((Convert-CanonicalValue $Plan))) }
function New-InfoRecords([string]$Key,$Value) {
    $body=[Text.Encoding]::Unicode.GetBytes((ConvertTo-Json -InputObject $Value -Depth 12 -Compress))
    $hex=Get-HexKey $Key;$hash=Get-BytesSha $body
    return @("I|$hex|$hash")+@(Get-BodyRecords 'I' $hex $hash $body)
}

function Convert-ConfigLiteral($Value,[int]$Depth=0) {
    if($null -eq $Value){return '$null'}
    if($Value -is [bool]){return $(if($Value){'$true'}else{'$false'})}
    if($Value -is [Collections.IDictionary]){return '@{'+"`n"+(@(foreach($key in @($Value.Keys|Sort-Object)){(' '*($Depth+4))+"'"+([string]$key).Replace("'","''")+"' = "+(Convert-ConfigLiteral $Value[$key] ($Depth+4))}) -join "`n")+"`n"+(' '*$Depth)+'}'}
    if($Value -is [Array]){return '@('+(@(foreach($v in $Value){Convert-ConfigLiteral $v $Depth}) -join ', ')+')'}
    if($Value -is [int] -or $Value -is [long]){return [string]$Value}
    return "'"+([string]$Value).Replace("'","''")+"'"
}
function ConvertTo-EnvironmentConfigText([Collections.IDictionary]$Config) {
    $data=ConvertFrom-EnvironmentConfig $Config;$map=Get-ConfigKeyMap
    $sections=@(
        @{Prefix='Common_';Title='共通設定';Help=@('全機能で使用。環境IDはファイル名と一致。DB認証はここに一度だけ設定します。','SQL認証はCommon_User / Common_Passwordを両方指定。統合認証は両方空文字。')},
        @{Prefix='Git_';Title='2_Git資材の取得';Help=@('Git_SourcesにURL・取得フォルダ・ブランチを指定。Commit未指定・空・HEADなら最新。')},
        @{Prefix='LocalDb_';Title='3_ローカルDB最新化';Help=@('SQL資材のGitルートと適用順。専用DBを削除・再作成しDDL→DMLの順に適用します。')},
        @{Prefix='Collect_';Title='4_環境情報の収集';Help=@('Collect_FileEnabled / Collect_S3Enabledで収集対象を指定。両方falseならDDL・DMLのみ収集します。','Collect_FileRootsはIdごとのRHEL絶対パス。Collect_S3Rootsはs3://bucket/prefix/（末尾/必須）。','Collect_SshHostはSSH接続先、Collect_ExpectedHostはhostname -fの期待値。Collect_TeraTermPathはttermpro.exe。','Collect_Planは配布時に組み込んだ共通計画。比較範囲変更時は配布元を編集し再配布します。')},
        @{Prefix='Compare_';Title='5_比較レポート作成';Help=@('Compare_DisplayName / Compare_ReportOrderはExcelの表示名・列順。','Compare_FileSets / Compare_S3SetsのIdで環境側の起点と対応付けます。')}
    )
    $lines=@('@{')
    foreach($section in $sections){
        $keys=@($map.Keys|Where-Object{$data.ContainsKey($_) -and $map[$_].StartsWith($section.Prefix)})
        if(-not $keys.Count){continue}
        $lines+='';$lines+='    # ===== '+$section.Title+'（'+$section.Prefix+'） ====='
        foreach($help in $section.Help){$lines+='    # '+$help}
        foreach($key in $keys){$lines+='    '+$map[$key]+' = '+(Convert-ConfigLiteral $data[$key] 4)}
    }
    $lines+='}';return ($lines -join "`n")+"`n"
}
