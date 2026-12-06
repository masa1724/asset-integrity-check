[CmdletBinding()]
param([string[]]$Environment,[string]$ConfigDirectory,[string[]]$Results,[string]$ReportDirectory)
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
try{
    Write-TaskProgress '比較レポート作成' '設定と収集結果ファイルを確認しています'
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    if(-not $Results){
        $files=@()
        foreach($profile in @(Get-TargetConfigs $ConfigDirectory)){
            if($Environment -and $profile.Name -cnotin $Environment){continue}
            $folder=Join-Path $locations.Returned $profile.Name;New-Item -ItemType Directory -Force -Path $folder|Out-Null
            $found=@(Get-ChildItem -LiteralPath $folder -File|Where-Object{$_.Name.EndsWith('.zip',[StringComparison]::OrdinalIgnoreCase) -or $_.Name.EndsWith('.tar.gz',[StringComparison]::OrdinalIgnoreCase)})
            if($found.Count -gt 1){throw "Leave exactly one result archive for $($profile.Name)."};$files+=@($found|Select-Object -ExpandProperty FullName)
        };$Results=$files
    }
    if(-not $Results.Count){throw 'Place returned archives in the environment folders under 4_環境情報の収集/outputs.'}
    Write-TaskProgress '比較レポート作成' ("収集結果 {0} ファイルを使って比較を開始します" -f @($Results).Count)
    & (Join-Path $PSScriptRoot 'Compare-Results.ps1') -ConfigDirectory $ConfigDirectory -Environment $Environment -Results $Results -ReportDirectory $ReportDirectory -CollectReference
    exit $LASTEXITCODE
}catch{Write-Error $_ -ErrorAction Continue;exit 2}
