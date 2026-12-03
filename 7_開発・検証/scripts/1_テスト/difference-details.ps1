$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/Write-ExcelReport.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/difference-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $output|Out-Null

# Check the edit script against an independent dynamic-programming LCS oracle.
$random=New-Object Random 431
foreach($case in 1..100){
    $left=[string[]]@(1..($random.Next(1,14))|ForEach-Object{[string]$random.Next(0,5)})
    $right=[string[]]@(1..($random.Next(1,14))|ForEach-Object{[string]$random.Next(0,5)})
    $matrix=New-Object 'int[,]' ($left.Length+1),($right.Length+1)
    for($i=$left.Length-1;$i -ge 0;$i--){for($j=$right.Length-1;$j -ge 0;$j--){$matrix[$i,$j]=if($left[$i] -ceq $right[$j]){1+$matrix[($i+1),($j+1)]}else{$down=$matrix[($i+1),$j];$across=$matrix[$i,($j+1)];[Math]::Max($down,$across)}}}
    $result=[AssetIntegrityDiff.Engine]::Compare($left,$right,200)
    $changes=@($result.Edits|Where-Object{$_.Kind -ne ' '})
    if($result.Reason -or $changes.Count -ne ($left.Length+$right.Length-2*$matrix[0,0])){throw 'The difference is not a minimal edit script.'}
    $deleted=@{};$inserted=@{}
    foreach($edit in $changes){if($edit.Kind -eq '-'){$deleted[$edit.LeftLine]=$true}else{$inserted[$edit.RightLine]=$edit.Text}}
    $oldIndex=1;$rebuilt=@(for($j=1;$j -le $right.Length;$j++){if($inserted.ContainsKey($j)){$inserted[$j]}else{while($deleted.ContainsKey($oldIndex)){$oldIndex++};$left[$oldIndex-1];$oldIndex++}})
    if(($rebuilt -join '|') -cne ($right -join '|')){throw 'The edit script does not reconstruct the target.'}
}
if(-not [AssetIntegrityDiff.Engine]::Compare([string[]]@('old'),[string[]]@('new'),1).Reason){throw 'A replacement needs two changed lines.'}
if([AssetIntegrityDiff.Engine]::Compare([string[]]@('old'),[string[]]@('new'),2).Reason){throw 'The exact line-count boundary was excluded.'}
if([AssetIntegrityDiff.Engine]::Compare([string[]]@(),[string[]]@(),1).Edits.Count){throw 'Empty files differ.'}
if([AssetIntegrityDiff.Engine]::Compare([string[]]@(),[string[]]@('added'),1).Edits.Count -ne 1){throw 'Insertion into an empty file was omitted.'}
Write-Host 'PASS: independent edit-script oracle, reconstruction and line-count boundaries'

function New-FileFixture([string]$Kind,[string]$Name,[byte[]]$Bytes,[switch]$HashOnly){
    $key=Get-HexKey $Name;$hash=Get-BytesSha $Bytes
    $records=@($Kind+'|'+$key+'|'+$hash)
    if(-not $HashOnly){$records+=@(Get-BodyRecords $Kind $key $hash $Bytes)}
    return $records
}
function Text-Bytes([string]$Text){return ,[Text.Encoding]::UTF8.GetBytes($Text)}
$leftRecords=@();$rightRecords=@()
foreach($side in @('left','right')){
    $records=@(New-FileFixture F 'app/same.txt' (Text-Bytes 'UNCHANGED_FILE'))
    $records+=@(New-FileFixture F 'app/changed.conf' (Text-Bytes ("before`nMODE="+$(if($side -eq 'left'){'old'}else{'new'})+"`nafter`n")))
    $records+=@(New-FileFixture S 'assets/settings.json' (Text-Bytes ('{"enabled":'+$(if($side -eq 'left'){'true'}else{'false'})+'}')))
    $records+=@(New-FileFixture F 'app/formula.txt' (Text-Bytes $(if($side -eq 'left'){'=1+1'}else{'=2+2'})))
    foreach($extension in @('py','sh')){$records+=@(New-FileFixture F ('app/view.'+$extension) (Text-Bytes ('VIEW_ONLY_'+$side)))}
    $records+=@(New-FileFixture F 'app/newline.txt' (Text-Bytes $(if($side -eq 'left'){"same`n"}else{"same`r`n"})))
    $bomBytes=Text-Bytes 'same';if($side -eq 'right'){$bomBytes=[byte[]]@(239,187,191)+$bomBytes}
    $records+=@(New-FileFixture F 'app/bom.txt' $bomBytes)
    $records+=@(New-FileFixture F 'app/data.bin' ([byte[]]@(1,$(if($side -eq 'left'){2}else{3}))) -HashOnly)
    $records+=@(New-FileFixture F 'app/legacy.conf' ([byte[]]@(130,$(if($side -eq 'left'){160}else{162}))))
    $records+=@(New-FileFixture F 'app/long.txt' (Text-Bytes ($(if($side -eq 'left'){'a'}else{'b'})*201)))
    $many=@(1..110|ForEach-Object{($(if($side -eq 'left'){'old'}else{'new'}))+$_}) -join "`n"
    $records+=@(New-FileFixture F 'app/many.txt' (Text-Bytes $many))
    $records+=@(New-DbRecord D 'table:[dbo].[Example]' ('{"columns":[{"name":"Code","type_name":"'+$(if($side -eq 'left'){'int'}else{'bigint'})+'"}]}'))
    $records+=@(New-DbRecord D 'sequence:[dbo].[ExampleSequence]' ('{"increment_value":"'+$(if($side -eq 'left'){'1'}else{'2'})+'"}'))
    $records+=@(New-DataFixture -Value $(if($side -eq 'left'){'OLD_ROW'}else{'NEW_ROW'}))
    if($side -eq 'left'){$records+=@(New-FileFixture F 'app/removed.txt' (Text-Bytes 'removed'));$records+=@('Z|'+(Get-HexKey 'assets/empty/')+'|'+(Get-BytesSha ([byte[]]@())));$leftRecords=$records}
    else{$records+=@(New-FileFixture F 'app/added.txt' (Text-Bytes 'added'));$records+=@(New-FileFixture F 'app/empty-added.txt' ([byte[]]@()));$rightRecords=$records}
}
$leftSnapshot=Read-SnapshotRecords $leftRecords;$rightSnapshot=Read-SnapshotRecords $rightRecords
$leftAssets=Get-SnapshotAssets $leftSnapshot;$rightAssets=Get-SnapshotAssets $rightSnapshot
$sources=@((New-DifferenceSource IT1 'IT1環境' $leftSnapshot $leftAssets @('ddl','data','files','s3')),(New-DifferenceSource IT2 'IT2環境' $rightSnapshot $rightAssets @('ddl','data','files','s3')))
$keys=@(@($leftAssets.Keys)+@($rightAssets.Keys)|Sort-Object -Unique)
$rows=@(foreach($key in $keys){
    $asset=if($leftAssets.ContainsKey($key)){$leftAssets[$key]}else{$rightAssets[$key]}
    [pscustomobject]@{Key=$key;Scope=$asset.Scope;Category=$asset.Category;Name=$asset.Name;Reference='未収集';EnvironmentHashes=@{IT1=$(if($leftAssets.ContainsKey($key)){$leftAssets[$key].Hash}else{'（なし）'});IT2=$(if($rightAssets.ContainsKey($key)){$rightAssets[$key].Hash}else{'（なし）'})}}
})
$details=New-DifferenceReport $rows $sources $output 200
if(@($details.Rows|Where-Object{$_.Name -eq 'app/same.txt'}).Count){throw 'An unchanged file was included.'}
if(@($details.Index|Where-Object{$_.Name -eq 'app/same.txt'}).Count){throw 'Unchanged content was unnecessarily exported.'}
foreach($expected in @('app/changed.conf','app/added.txt','app/removed.txt','app/empty-added.txt','table:[dbo].[Example]','sequence:[dbo].[ExampleSequence]','[dbo].[CodeMaster]','assets/settings.json','assets/empty/（0byteマーカー）')){
    if(-not @($details.Rows|Where-Object{$_.Name -ceq $expected}).Count){throw "A changed asset was omitted: $expected"}
}
foreach($check in @(@{Name='app/many.txt';Text='上限の200行'},@{Name='app/long.txt';Text='200文字'},@{Name='app/legacy.conf';Text='文字コード'},@{Name='app/data.bin';Text='本文未収集'},@{Name='app/newline.txt';Text='バイト列'},@{Name='app/bom.txt';Text='バイト列'},@{Name='app/empty-added.txt';Text='有無'})){
    $row=@($details.Rows|Where-Object{$_.Name -ceq $check.Name})[0]
    if(-not $row.Position.Contains($check.Text)){throw ('Incorrect fallback: '+$check.Name)}
}
if(@($details.Rows|Where-Object{$_.Basis -cne 'IT1環境' -or $_.Target -cne 'IT2環境'}).Count){throw 'Detail and hash comparison sources differ.'}
$dml=@($details.Index|Where-Object{$_.Category -eq 'DB(DML)'})[0]
if(-not ([IO.File]::ReadAllText((Join-Path $output $dml.File))).Contains('12345678901234567890.123456789')){throw 'DML numeric precision was lost.'}
$legacy=@($details.Index|Where-Object{$_.Name -eq 'app/legacy.conf' -and $_.Environment -eq 'IT1'})[0]
if([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $output $legacy.File))) -cne [Convert]::ToBase64String([byte[]]@(130,160))){throw 'Undecodable original bytes were changed.'}
foreach($file in @($details.Index|Where-Object{$_.Category -in @('FILE','S3') -and $_.Name -ne 'app/data.bin' -and -not $_.Name.EndsWith('（0byteマーカー）')})){
    if((Get-Sha (Join-Path $output $file.File)) -cne $file.SHA256){throw 'An exported original text file was truncated or changed.'}
    if(-not $file.File.EndsWith('.txt',[StringComparison]::OrdinalIgnoreCase)){throw 'An original script reference could execute instead of opening as text.'}
}
Write-Host 'PASS: changed-only DDL/DML/FILE/S3, additions/deletions, markers, byte differences and bounded fallbacks'

$report=Join-Path $output 'comparison.xlsx'
$profiles=@([pscustomobject]@{Name='IT1';DisplayName='IT1環境'},[pscustomobject]@{Name='IT2';DisplayName='IT2環境'})
Write-ExcelReport $report $rows @() -Environments $profiles -Inputs @() -Details $details.Rows.ToArray()
$sheet=Read-XlsxXml $report 'xl/worksheets/sheet4.xml'
if(@($sheet.SelectNodes("//*[local-name()='f']")).Count){throw 'Literal content was interpreted as an Excel formula.'}
if(-not $sheet.DocumentElement.InnerText.Contains('=1+1') -or -not $sheet.DocumentElement.InnerText.Contains('=2+2')){throw 'Formula-like text was not preserved.'}
$rels=Read-XlsxXml $report 'xl/worksheets/_rels/sheet4.xml.rels'
foreach($link in $rels.DocumentElement.ChildNodes){
    if($link.GetAttribute('TargetMode') -cne 'External' -or -not (Test-Path -LiteralPath (Join-Path $output ([Uri]::UnescapeDataString($link.GetAttribute('Target')))))){throw 'A detail hyperlink does not resolve to its exported file.'}
}
$children=@($sheet.DocumentElement.ChildNodes|ForEach-Object{$_.LocalName})
if($children.IndexOf('hyperlinks') -gt $children.IndexOf('pageMargins') -and $children.Contains('pageMargins')){throw 'Hyperlinks were inserted in the wrong worksheet order.'}
Complete-DifferenceReport $details
$oldRun=$details.Run;$staged=New-DifferenceReport $rows $sources $output 200
if(-not (Test-Path -LiteralPath $oldRun)){throw 'Old detail files were removed before publication.'}
Remove-DifferenceRun $staged.Root $staged.Run
if(-not (Test-Path -LiteralPath $oldRun)){throw 'Failure cleanup removed old report inputs.'}
$replacement=New-DifferenceReport $rows $sources $output 200
Complete-DifferenceReport $replacement
if(Test-Path -LiteralPath $oldRun){throw 'Previous generated detail files remained after successful replacement.'}
Write-ExcelReport $report $rows @() -Environments $profiles -Inputs @() -Details $replacement.Rows.ToArray()
Write-Host 'PASS: native links, literal text, precision, publication-aware cleanup and current output only'
Write-Host "All difference checks passed. Report: $report"
