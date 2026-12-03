[CmdletBinding()]
param([string[]]$Environment,[string]$ConfigDirectory,[string[]]$Results,[string]$ReportDirectory)
. (Join-Path $PSScriptRoot 'Collect-LocalInputs.ps1')
try{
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
    $reference=Join-Path $ReportDirectory '1_ローカル資材の収集結果'
    $meta=Collect-LocalInputs $ConfigDirectory $reference
    $useReference=if($meta){$reference}else{''}
    & (Join-Path $PSScriptRoot 'Compare-Results.ps1') -ConfigDirectory $ConfigDirectory -Environment $Environment -Results $Results -ReferenceDirectory $useReference -ReportDirectory $ReportDirectory
    exit $LASTEXITCODE
}catch{Write-Error $_ -ErrorAction Continue;exit 2}
