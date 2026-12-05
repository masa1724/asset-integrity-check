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
$sameLeafNames=@('app/one/shared.txt','app/two/shared.txt')
$specialName='assets/集計:確定?.json'
$longName='assets/'+('長'*200)+'.json'
$leftRecords=@();$rightRecords=@()
foreach($side in @('left','right')){
    $records=@(New-FileFixture F 'app/same.txt' (Text-Bytes 'UNCHANGED_FILE'))
    $records+=@(New-InfoRecords 'environment' @{Type='Environment';Server='test-sql';Database='app';FileRoots=@{app='/opt/app'};S3Roots=@{assets='s3://example/assets/'}})
    $records+=@(New-FileFixture F 'app/changed.conf' (Text-Bytes ("before`nMODE="+$(if($side -eq 'left'){'<b>old</b>'}else{'new'})+"`nafter`n")))
    $records+=@(New-FileFixture S 'assets/settings.json' (Text-Bytes ('{"enabled":'+$(if($side -eq 'left'){'true'}else{'false'})+'}')))
    foreach($name in $sameLeafNames){$records+=@(New-FileFixture F $name (Text-Bytes ($name+' '+$side)))}
    foreach($name in @($specialName,$longName)){$records+=@(New-FileFixture S $name (Text-Bytes ('{"side":"'+$side+'"}')))}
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
$sources=@((New-DifferenceSource IT1 IT1 $leftSnapshot $leftAssets @('ddl','data','files','s3')),(New-DifferenceSource IT2 IT2 $rightSnapshot $rightAssets @('ddl','data','files','s3')))
$keys=@(@($leftAssets.Keys)+@($rightAssets.Keys)|Sort-Object -Unique)
$rows=@(foreach($key in $keys){
    $asset=if($leftAssets.ContainsKey($key)){$leftAssets[$key]}else{$rightAssets[$key]}
    [pscustomobject]@{Key=$key;Scope=$asset.Scope;Category=$asset.Category;Name=$asset.Name;Reference='未収集';EnvironmentHashes=@{IT1=$(if($leftAssets.ContainsKey($key)){$leftAssets[$key].Hash}else{'（なし）'});IT2=$(if($rightAssets.ContainsKey($key)){$rightAssets[$key].Hash}else{'（なし）'})}}
})
$details=New-DifferenceReport $rows $sources $output 200
$diffPath=Join-Path $output 'diff'
if(Compare-Object @('IT1','IT2') @(Get-ChildItem -LiteralPath $diffPath -Force -Name) -CaseSensitive){
    throw 'The diff folder must contain only the environment folders.'
}
if(@($details.Rows|Where-Object{$_.Name -eq 'app/same.txt'}).Count){throw 'An unchanged file was included.'}
foreach($expected in @('app/changed.conf','app/added.txt','app/removed.txt','app/empty-added.txt','table:[dbo].[Example]','sequence:[dbo].[ExampleSequence]','[dbo].[CodeMaster]','assets/settings.json','assets/empty/（0byteマーカー）')){
    if(-not @($details.Rows|Where-Object{$_.Name -ceq $expected}).Count){throw "A changed asset was omitted: $expected"}
}
foreach($check in @(@{Name='app/many.txt';Text='上限の200行'},@{Name='app/long.txt';Text='200文字'},@{Name='app/legacy.conf';Text='文字コード'},@{Name='app/data.bin';Text='本文未収集'},@{Name='app/newline.txt';Text='バイト列'},@{Name='app/bom.txt';Text='バイト列'},@{Name='app/empty-added.txt';Text='有無'})){
    $row=@($details.Rows|Where-Object{$_.Name -ceq $check.Name})[0]
    if(-not $row.Position.Contains($check.Text)){throw ('Incorrect fallback: '+$check.Name)}
}
if(@($details.Rows|Where-Object{$_.Basis -cne 'IT1' -or $_.Target -cne 'IT2'}).Count){throw 'Detail and hash comparison sources differ.'}
$report=Join-Path $output 'comparison.xlsx'
$profiles=@([pscustomobject]@{Name='IT1'},[pscustomobject]@{Name='IT2'})
$pageLinks=Write-DifferencePages $details
$reportRows=@(foreach($row in $rows){
    $left=if($leftAssets.ContainsKey($row.Key)){$leftAssets[$row.Key].Hash}else{'（なし）'}
    $right=if($rightAssets.ContainsKey($row.Key)){$rightAssets[$row.Key].Hash}else{'（なし）'}
    [pscustomobject]@{Key=$row.Key;Name=$row.Name;Category=$row.Category;Status=$(if($left -ceq $right){'一致'}else{'不一致'});Reason='';Participants=@('IT1','IT2');BasisHash=$left;EnvironmentHashes=@{IT1=$left;IT2=$right}}
})
Write-ExcelReport $report $reportRows $profiles @{GitRows=@();EnvironmentRows=@();RootHeaders=@('区分','比較ID');RootRows=@()} $pageLinks @{}
$links=@(Get-ReportDifferenceLinks $report | Sort-Object Name,Environment,File -Unique)
$pages=@(Get-ReportDifferencePages $report)
$linkedPaths=@(($links.File+$pages.File) | Sort-Object -Unique)
$exportedPaths=@(Get-ChildItem -LiteralPath $diffPath -Recurse -File -Force | ForEach-Object {$_.FullName.Substring($output.Length+1).Replace('\','/')})
if(Compare-Object $linkedPaths $exportedPaths -CaseSensitive){throw 'The exported files and the Excel link targets differ.'}
$sameLeafFiles=@($links|Where-Object{$_.Name -cin $sameLeafNames -and $_.Environment -ceq 'IT1'}|Select-Object -ExpandProperty File -Unique)
if($sameLeafFiles.Count -ne 2 -or @($sameLeafFiles|Where-Object{$_ -cnotmatch '^diff/IT1/F-shared\.txt-[0-9A-F]{64}\.txt$'}).Count){
    throw 'Files sharing a leaf name were not exported with different hashes.'
}
$ddl=@($links|Where-Object{$_.Name -ceq 'table:[dbo].[Example]' -and $_.Environment -ceq 'IT1'})[0]
if($ddl.File -cnotmatch '^diff/IT1/D-dbo\.Example-[0-9A-F]{64}\.json$'){throw 'The DDL file does not identify its table.'}
$dml=@($links|Where-Object{$_.Category -eq 'DB(DML)'})[0]
if($dml.File -cnotmatch '^diff/IT[12]/M-dbo\.CodeMaster-[0-9A-F]{64}\.json$'){throw 'The DML file does not identify its table.'}
if(-not ([IO.File]::ReadAllText((Join-Path $output $dml.File))).Contains('12345678901234567890.123456789')){throw 'DML numeric precision was lost.'}
$special=@($links|Where-Object{$_.Name -ceq $specialName -and $_.Environment -ceq 'IT1'})[0]
if($special.File -cnotmatch '^diff/IT1/S-集計_確定_\.json-[0-9A-F]{64}\.txt$'){throw 'The S3 filename was not sanitized while preserving its readable name.'}
$long=@($links|Where-Object{$_.Name -ceq $longName -and $_.Environment -ceq 'IT1'})[0]
if((Join-Path $output $long.File).Length -gt 259 -or $long.File -cnotmatch '^diff/IT1/S-長+-[0-9A-F]{64}\.txt$'){
    throw 'The long filename was not shortened to fit its path.'
}
$legacy=@($links|Where-Object{$_.Name -eq 'app/legacy.conf' -and $_.Environment -eq 'IT1'})[0]
if([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $output $legacy.File))) -cne [Convert]::ToBase64String([byte[]]@(130,160))){throw 'Undecodable original bytes were changed.'}
$assetsByEnvironment=@{IT1=$leftAssets;IT2=$rightAssets}
foreach($file in @($links|Where-Object{$_.Category -in @('FILE','S3') -and $_.Name -ne 'app/data.bin' -and -not $_.Name.EndsWith('（0byteマーカー）')})){
    $kind=if($file.Category -ceq 'FILE'){'F'}else{'S'}
    $key=$kind+'|'+(Get-HexKey $file.Name)
    $original=$assetsByEnvironment[$file.Environment][$key]
    if((Get-Sha (Join-Path $output $file.File)) -cne $original.Hash){throw 'An exported original text file was truncated or changed.'}
    if(-not $file.File.EndsWith('.txt',[StringComparison]::OrdinalIgnoreCase)){throw 'An original script reference could execute instead of opening as text.'}
}
Write-Host 'PASS: changed-only DDL/DML/FILE/S3, additions/deletions, markers, byte differences and bounded fallbacks'

$sheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
if(@($sheet.SelectNodes("//*[local-name()='f']")).Count){throw 'Literal content was interpreted as an Excel formula.'}
$pageText=$pages.Text -join "`n"
if(-not $pageText.Contains('=1+1') -or -not $pageText.Contains('=2+2')){throw 'Formula-like text was not preserved.'}
$literalPage=@($pages|Where-Object{$_.Name -eq 'app/changed.conf'})[0]
if(-not $literalPage.Text.Contains('<b>old</b>') -or $literalPage.Html.SelectNodes('//b').Count){throw 'Collected markup was not preserved as literal text.'}
$children=@($sheet.DocumentElement.ChildNodes|ForEach-Object{$_.LocalName})
if($children.IndexOf('hyperlinks') -gt $children.IndexOf('pageMargins') -and $children.Contains('pageMargins')){throw 'Hyperlinks were inserted in the wrong worksheet order.'}
$readingNote=$sheet.SelectSingleNode("//*[local-name()='c' and @r='A3']").InnerText
$sharingNote=$sheet.SelectSingleNode("//*[local-name()='c' and @r='A4']").InnerText
if($readingNote -cnotlike '*「判定」*「比較状況」*「差分を開く」*' -or
    $sharingNote -cnotlike '*先頭12桁*全64桁*「＋」*Excel*diff*同じ場所*'){
    throw 'Missing instructions for reading the report and sharing it with its diff folder.'
}
$matchCount=@($reportRows|Where-Object Status -ceq '一致').Count
$differenceCount=@($reportRows|Where-Object Status -ceq '不一致').Count
$summary=$sheet.SelectSingleNode("//*[local-name()='c' and @r='A5']").InnerText
if($summary -cne "全$($reportRows.Count)件（一致${matchCount}件／不一致${differenceCount}件／比較不可0件）"){
    throw 'The comparison counts do not match the reported assets.'
}
$legendLink=$sheet.SelectSingleNode("//*[local-name()='hyperlink' and @ref='E5']")
$legendLabel=$sheet.SelectSingleNode("//*[local-name()='c' and @r='E5']")
$inputs=Read-XlsxXml $report 'xl/worksheets/sheet2.xml'
if($inputs.SelectSingleNode("//*[local-name()='c' and @r='A2']").InnerText -cne '比較に使ったデータ'){
    throw 'The data sheet title does not match its tab.'
}
$legend=$inputs.SelectSingleNode("//*[local-name()='c' and .='判定・状態の見方']")
if(-not $legendLink -or -not $legend -or $legendLabel.InnerText -cne '判定・状態の見方を開く' -or
    $legendLink.GetAttribute('location') -cne ("'比較に使ったデータ'!"+$legend.GetAttribute('r'))){
    throw 'The status guide link does not lead to the status guide in this workbook.'
}
$returnCell=$legend.GetAttribute('r') -replace '^A','D'
$returnLink=$inputs.SelectSingleNode("//*[local-name()='hyperlink' and @ref='$returnCell']")
if(-not $returnLink -or $returnLink.GetAttribute('location') -cne "'比較結果'!A1" -or
    $inputs.SelectSingleNode("//*[local-name()='c' and @r='$returnCell']").InnerText -cne '比較結果へ戻る'){
    throw 'The status guide has no link back to the comparison sheet.'
}
if(-not $inputs.SelectSingleNode("//*[local-name()='c' and starts-with(@r,'B') and .='比較に使うか']")){throw 'Missing Excel comparison eligibility heading.'}
$expectedUse=@{
    '対象外'='使わない';'未収集'='使わない';'比較元なし'='LOCAL欄は使わない';'なし'='使う';'あり'='使う';'ハッシュ値'='使う'
}
foreach($label in $expectedUse.Keys){
    $row=$inputs.SelectSingleNode("//*[local-name()='row'][*[local-name()='c' and starts-with(@r,'A') and .='$label']]")
    if(-not $row){throw "Missing Excel status row: $label"}
    $use=$row.SelectSingleNode("./*[local-name()='c' and starts-with(@r,'B')]")
    $description=$row.SelectSingleNode("./*[local-name()='c' and starts-with(@r,'C')]")
    if(-not $use -or $use.InnerText -cne $expectedUse[$label] -or -not $description -or $description.InnerText.Length -lt 20){
        throw "Incorrect comparison eligibility or missing Excel explanation: $label"
    }
    if($label -ceq '未収集' -and (-not $description.InnerText.Contains('登録データ') -or -not $description.InnerText.Contains('フォルダの有無'))){
        throw 'Missing concrete examples of uncollected assets.'
    }
    if($label -ceq 'ハッシュ値' -and $description.InnerText -cnotlike '*先頭12桁*判定は全64桁*「＋」*'){
        throw 'Missing Excel instructions for the shortened hash display and the full hashes.'
    }
}
$expectedGuide=@{
    '一致（緑）'='*内容や有無が一致*';'不一致（赤）'='*差分を開く*';'比較不可（黄）'='*2つ未満*比較状況*'
    '基準'='*LOCALが基準*最も左*';'資材日時'='*JST*作成日時*SQL Server*';'収集日時'='*取得した日時*JST*'
    '未取得'='*資材日時の記録がありません*';'—'='*日時を表示しない*';'!/'='*release.zip!/added.txt*'
    '（IT1）など'='*環境別の行*';'table:・sequence:'='*テーブル定義*シーケンス定義*'
    'JAR・ZIP本体と内部'='*内部ファイルがすべて一致*本体は不一致*';'差分を開く'='*HTML*diff*'
}
foreach($label in $expectedGuide.Keys){
    $note=$inputs.SelectSingleNode("//*[local-name()='row'][*[local-name()='c' and starts-with(@r,'A') and .='$label']]/*[local-name()='c' and starts-with(@r,'B')]")
    if(-not $note -or $note.InnerText -cnotlike $expectedGuide[$label]){throw "Missing or incorrect Excel guide entry: $label"}
}
Write-Host 'PASS: readable names, duplicate leaves, Windows-safe names, relative links, literal text and precision'
Write-Host 'PASS: status guide, labels and same-workbook navigation'
Write-Host "All difference checks passed. Report: $report"
