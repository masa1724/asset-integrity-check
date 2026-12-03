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
