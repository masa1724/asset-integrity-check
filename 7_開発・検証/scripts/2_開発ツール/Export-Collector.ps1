[CmdletBinding()]
param([Parameter(Mandatory)][string]$Environment,[Parameter(Mandatory)][string]$DestinationDirectory,[string]$ConfigDirectory)
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$collector=Join-Path $root '4_環境情報の収集'
. (Join-Path $collector 'scripts/5_共通処理/CollectionCommon.ps1')

try{
    if(-not $ConfigDirectory){$ConfigDirectory=Join-Path $root '1_設定'}
    $dest=[IO.Path]::GetFullPath($DestinationDirectory)
    if(Test-Path -LiteralPath $dest){throw 'Choose a new destination directory.'}
    $output=Join-Path $dest ('4_環境情報の収集/outputs/'+$Environment)
    $context=Get-CollectionContext $Environment $ConfigDirectory $output
    [void](Get-InputMetadata $context.Config $context.Plan @(Get-TargetScopes $context.Config))
    New-Item -ItemType Directory -Path $dest,(Join-Path $dest '1_設定')|Out-Null
    foreach($name in @('4_環境情報の収集','6_共通処理')){
        $target=Join-Path $dest $name
        New-Item -ItemType Directory -Path $target|Out-Null
        Get-ChildItem -LiteralPath (Join-Path $root $name) -Force|Where-Object{$_.Name -ne 'outputs'}|Copy-Item -Destination $target -Recurse
    }
    New-Item -ItemType Directory -Path $output -Force|Out-Null
    $cfg=$context.Config.Clone();$cfg.CollectionPlan=$context.Plan
    [IO.File]::WriteAllText((Join-Path $dest ('1_設定/'+$Environment+'.psd1')),(ConvertTo-EnvironmentConfigText $cfg),(New-Object Text.UTF8Encoding $true))
    [IO.File]::WriteAllText((Join-Path $dest '.gitignore'),"**/outputs/`n",(New-Object Text.UTF8Encoding $false))
    New-Item -ItemType Directory -Force -Path (Join-Path (Get-ToolLocations $root).Returned $Environment)|Out-Null
    Write-Host "SUCCESS: Carry these folders unchanged: $dest"
    exit 0
}catch{Write-Error $_ -ErrorAction Continue;exit 2}
