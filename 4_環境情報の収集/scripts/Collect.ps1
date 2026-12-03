[CmdletBinding()]
param([string]$Environment,[string]$ConfigDirectory,[string]$OutputDirectory)
. (Join-Path $PSScriptRoot '5_共通処理/CollectionCommon.ps1')
. (Join-Path $PSScriptRoot '5_共通処理/LinuxBridge.ps1')
try{[void](Invoke-EnvironmentCollection $Environment $ConfigDirectory $OutputDirectory);exit 0}catch{Write-Host "FAILED: $($_.Exception.Message)";exit 2}
