[CmdletBinding()]
param([string[]]$Environment,[string]$ConfigDirectory,[string[]]$Results,[string]$ReportDirectory,[switch]$Interactive)
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/EnvironmentSelection.ps1')
try{
    Write-TaskProgress '比較レポート作成' '設定と収集結果ファイルを確認しています'
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    $known=@(Get-TargetConfigs $ConfigDirectory | ForEach-Object {$_.Name})
    $selected=@(Select-ComparisonEnvironments $known $Environment)
    $choose=$Interactive -and -not $PSBoundParameters.ContainsKey('Environment')
    $available=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if(-not $Results){
        $byEnvironment=@{}
        foreach($name in $selected){
            $folder=Join-Path $locations.Returned $name
            if(-not (Test-Path -LiteralPath $folder -PathType Container)){continue}
            $files=@(Get-ChildItem -LiteralPath $folder -File | Where-Object {$_.Name -match '\.(?:zip|tar\.gz)$'} | Select-Object -ExpandProperty FullName)
            if($files.Count){$byEnvironment[$name]=$files;[void]$available.Add($name)}
        }
        if($choose){$selected=@(Read-ComparisonEnvironments $known $available)}
        $Results=@(foreach($name in $selected){if($byEnvironment.ContainsKey($name)){$byEnvironment[$name]}})
    }elseif($choose){
        . (Join-Path $PSScriptRoot '1_共通処理/SnapshotReader.ps1')
        foreach($path in $Results){[void]$available.Add((Read-ArchiveSnapshot $path -MetadataOnly).Environment)}
        $selected=@(Read-ComparisonEnvironments $known $available)
    }
    if(-not $Results.Count){throw '選択した環境の収集結果を 4_環境情報の収集/outputs 配下の環境フォルダに置いてください。'}
    $comparison=@{ConfigDirectory=$ConfigDirectory;Environment=$selected;Results=$Results;ReportDirectory=$ReportDirectory;CollectReference=$true}
    if($choose){
        $localPath=Join-Path $ConfigDirectory 'LOCAL.psd1'
        if(Test-Path -LiteralPath $localPath -PathType Leaf){
            $localConfig=Import-EnvironmentConfigData $localPath
            $comparison.IncludeLocal=Read-ComparisonLocal (Test-ComparisonLocalDefault $localConfig)
        }else{
            Write-Host 'LOCAL.psd1 が見つからないため、LOCALの比較元は省略します。'
            $comparison.IncludeLocal=$false
        }
    }
    if($Interactive){
        Write-Host "`n比較対象  $($selected -join '、')"
        if($choose){Write-Host ('LOCALの比較元  '+$(if($comparison.IncludeLocal){'含める'}else{'含めない'}))}
        Write-Host '比較を開始します。'
    }
    Write-TaskProgress '比較レポート作成' ("収集結果の候補 {0} ファイルを確認します" -f @($Results).Count)
    & (Join-Path $PSScriptRoot 'Compare-Results.ps1') @comparison
    exit $LASTEXITCODE
}catch{Write-Error $_ -ErrorAction Continue;exit 2}
