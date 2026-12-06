$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/InputInformation.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/Write-HtmlReport.ps1')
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
    $context=if($side -eq 'left'){"start`nbefore1`nbefore2`nbefore3`ntimeout=30`nafter1`nafter2`nafter3`nend"}else{"start`nextra`nbefore1`nbefore2`nbefore3`ntimeout=60`nafter1`nafter2`nafter3`nend"}
    $records+=@(New-FileFixture F 'app/timeout.conf' (Text-Bytes $context))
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
if(@($details.Rows|Where-Object{$_.Name -eq 'app/same.txt'}).Count){throw 'An unchanged file was included.'}
foreach($expected in @('app/changed.conf','app/added.txt','app/removed.txt','app/empty-added.txt','table:[dbo].[Example]','sequence:[dbo].[ExampleSequence]','[dbo].[CodeMaster]','assets/settings.json','assets/empty/（0byteマーカー）')){
    if(-not @($details.Rows|Where-Object{$_.Name -ceq $expected}).Count){throw "A changed asset was omitted: $expected"}
}
foreach($check in @(@{Name='app/many.txt';Text='上限の200行'},@{Name='app/long.txt';Text='200文字'},@{Name='app/legacy.conf';Text='文字コード'},@{Name='app/data.bin';Text='本文未収集'},@{Name='app/newline.txt';Text='バイト列'},@{Name='app/bom.txt';Text='バイト列'},@{Name='app/empty-added.txt';Text='有無'})){
    $row=@($details.Rows|Where-Object{$_.Name -ceq $check.Name})[0]
    if(-not $row.Position.Contains($check.Text)){throw ('Incorrect fallback: '+$check.Name)}
}
if(@($details.Rows|Where-Object{$_.Basis -cne 'IT1' -or $_.Target -cne 'IT2'}).Count){throw 'Detail and hash comparison sources differ.'}
$report=Join-Path $output 'comparison.xlsm'
$profiles=@([pscustomobject]@{Name='IT1'},[pscustomobject]@{Name='IT2'})
$reportRows=@(foreach($row in $rows){
    $left=if($leftAssets.ContainsKey($row.Key)){$leftAssets[$row.Key].Hash}else{'（なし）'}
    $right=if($rightAssets.ContainsKey($row.Key)){$rightAssets[$row.Key].Hash}else{'（なし）'}
    [pscustomobject]@{Key=$row.Key;Name=$row.Name;Category=$row.Category;Status=$(if($left -ceq $right){'一致'}else{'不一致'});Reason='';Participants=@('IT1','IT2');BasisHash=$left;EnvironmentHashes=@{IT1=$left;IT2=$right}}
})
$reportInputs=@{
    GitRows=,@('demo/check & sample','FILE','main','1234567890abcdef','2026-01-01T00:00:00Z')
    EnvironmentRows=,@('IT1','2026-01-01T03:00:00Z','FILE')
    RootHeaders=@('区分','比較ID','IT1の起点')
    RootRows=,@('FILE','app','/opt/app')
    PathMappingRows=,@('FILE','app','IT1','test/config.conf','config.conf')
}
$createdJst=[DateTime]::new(2026,1,1,13,0,0)
$reportTimes=@{('F|'+(Get-HexKey 'app/timeout.conf'))=@($createdJst,'未取得')}
$pageLinks=Write-HtmlReport $details $reportRows $profiles $reportInputs $reportTimes $createdJst
Write-ExcelReport $report $reportRows $profiles $reportInputs $pageLinks $reportTimes $createdJst
$links=@(Get-ReportDifferenceLinks $report | Sort-Object Name,Environment,File -Unique)
$pages=@(Get-ReportDifferencePages $report)
if(Compare-Object @('comparison.xlsm','diff.html') @(Get-ChildItem -LiteralPath $output -Force -Name) -CaseSensitive){
    throw 'The reports must contain only the macro workbook and the single HTML file.'
}
$html=$pages[0].Html.OwnerDocument
if(-not $html.SelectSingleNode('//body[@data-report="generated"]') -or
    -not $html.SelectSingleNode('//section[@id="difference-view" and @data-differences="present"]')){
    throw 'A generated report with differences must include the detail view.'
}
$tabs=$html.SelectNodes('//nav[@class="report-switch"]/a')
if((($tabs | ForEach-Object InnerText) -join '|') -cne '比較結果|差分詳細|比較に使ったデータ' -or
    -not $tabs[0].HasAttribute('aria-current') -or
    $html.SelectSingleNode('//section[@id="comparison-view"]').HasAttribute('hidden') -or
    -not $html.SelectSingleNode('//section[@id="inputs-view" and @hidden]')){
    throw 'The integrated report must open on the comparison tab and provide three labeled tabs.'
}
$summaryRows=$html.SelectNodes('//table[@id="results"]/tbody/tr')
if($summaryRows.Count -ne $reportRows.Count -or
    -not $html.SelectSingleNode('//input[@id="result-search"]') -or
    -not $html.SelectSingleNode('//select[@id="result-category"]/option[.="FILE"]') -or
    -not $html.SelectSingleNode('//select[@id="result-verdict"]/option[.="不一致"]')){
    throw 'The comparison tab must list the same assets with search and filter controls.'
}
$summaryLinks=$html.SelectNodes('//table[@id="results"]//a[@class="open-diff"]')
$summaryIds=@($summaryLinks | ForEach-Object {$_.GetAttribute('href').TrimStart('#')})
if(Compare-Object $summaryIds $pages.Anchor -CaseSensitive){throw 'The HTML comparison and Excel links point to different sections.'}
foreach($link in $summaryLinks){
    $anchor=$link.GetAttribute('href').TrimStart('#')
    $page=@($pages | Where-Object Anchor -CEQ $anchor)[0]
    if($link.ParentNode.GetAttribute('data-environment') -cne $page.Environment -or
        $link.ParentNode.ParentNode.GetAttribute('data-asset') -cne $page.Name){
        throw 'The HTML comparison link must open the correct asset and environment.'
    }
}
$gitInput=$html.SelectSingleNode('//section[@id="inputs-view"]//section[h2="Git資材"]//tr[td="demo/check & sample"]')
if(-not $gitInput -or $gitInput.LastChild.InnerText -cne '2026-01-01 09:00:00' -or
    -not $html.SelectSingleNode('//section[@id="inputs-view"]//section[h2="環境別の配置パス"]//td[.="test/config.conf"]') -or
    -not $html.SelectSingleNode('//section[@id="inputs-view"]//time[.="2026-01-01 13:00:00"]')){
    throw 'The inputs tab must preserve escaped text, path mappings and JST timestamps.'
}
$timeoutRow=$html.SelectSingleNode('//table[@id="results"]//tr[@data-asset="app/timeout.conf"]')
$timeoutCell=$timeoutRow.SelectSingleNode('td[@data-environment="IT1"]')
if($timeoutCell.SelectSingleNode('span[@class="asset-date"]').InnerText -cne '2026-01-01 13:00:00' -or
    $timeoutCell.SelectSingleNode('code[@class="hash-prefix"]').InnerText.Length -ne 12 -or
    $timeoutCell.SelectSingleNode('code[@class="hash-full" and @hidden]').InnerText.Length -ne 64){
    throw 'The HTML comparison must retain the asset timestamp and short/full hashes.'
}
$index=$html.SelectSingleNode("//nav[@id='index'][@aria-labelledby='index-title']")
if(-not $index -or -not $index.SelectSingleNode(".//input[@id='search']") -or -not $index.SelectSingleNode(".//select[@id='environment']") -or
    -not $index.SelectSingleNode(".//select[@id='category']/option[.='FILE']") -or
    -not $index.SelectSingleNode(".//select[@id='difference-type']/option[@value='presence']")){
    throw 'The difference filters must be available in the navigation sidebar.'
}
$indexIds=@($index.SelectNodes(".//ul[@class='index-list']//a") | ForEach-Object {$_.GetAttribute('href').TrimStart('#')})
if(Compare-Object $indexIds $pages.Anchor -CaseSensitive){throw 'The HTML index and Excel links point to different sections.'}
$timeout=@($pages|Where-Object Name -CEQ 'app/timeout.conf')[0]
if(-not $timeout.Html.SelectSingleNode(".//pre/del[.='3']") -or -not $timeout.Html.SelectSingleNode(".//pre/ins[.='6']")){
    throw 'Inline changes must highlight the replaced characters.'
}
if($timeout.Html.SelectSingleNode('.//button[@data-source-toggle]')){
    throw 'A rendered text comparison must use one table for changes and shared lines.'
}
$stickyHead=$timeout.Html.SelectSingleNode('./table/thead')
$views=$stickyHead.SelectNodes('tr/td/header/div[@class="line-view"]/button[@data-line-view and @aria-pressed="false"]')
if(-not $stickyHead.SelectSingleNode('tr[1]/td[@colspan="4"]/header/h2[.="app/timeout.conf"]') -or
   $stickyHead.SelectNodes('tr[2]/th[@scope="colgroup"]').Count -ne 2 -or
   $html.SelectSingleNode('//style').InnerText -cnotmatch '\.diff-table thead\s*\{\s*position:\s*sticky;\s*top:\s*var\(--bar-height\)'){
    throw 'The filename and column headings must share the sticky table header below the report bar.'
}
if((($views | ForEach-Object InnerText) -join '|') -cne '前後2行を表示|全文を表示' -or
   (($views | ForEach-Object {$_.GetAttribute('data-line-view')}) -join '|') -cne 'near|full' -or
   $timeout.Html.SelectSingleNode(".//tr[@class='context-line' and not(@hidden)]")){
    throw 'The initial diff needs two inactive view controls and hidden context lines.'
}
$textRows=$timeout.Html.SelectNodes("./table/tbody/tr[@class='context-line' or starts-with(@class,'change-line')]")
$leftNumbers=(@($textRows | ForEach-Object {$_.ChildNodes[0].InnerText} | Where-Object {$_}) -join "`n")
$rightNumbers=(@($textRows | ForEach-Object {$_.ChildNodes[2].InnerText} | Where-Object {$_}) -join "`n")
if($leftNumbers -cne ((1..9) -join "`n") -or $rightNumbers -cne ((1..10) -join "`n")){
    throw 'Expanding the table must show each source line once, with correct line numbers even around an insertion.'
}
$nearRows=$timeout.Html.SelectNodes("./table/tbody/tr[@class='context-line' and @data-context-near]")
$leftNear=(@($nearRows | ForEach-Object {$_.ChildNodes[0].InnerText}) -join "`n")
$rightNear=(@($nearRows | ForEach-Object {$_.ChildNodes[2].InnerText}) -join "`n")
if($leftNear -cne "1`n2`n3`n4`n6`n7" -or $rightNear -cne "1`n3`n4`n5`n7`n8"){
    throw 'The context view must include at most two shared lines per boundary, without duplication between close changes.'
}
foreach($row in $nearRows){
    if($row.ChildNodes[3].InnerText -cne $row.ChildNodes[1].InnerText){throw 'A shared range must display the same text on both sides.'}
}
$change=$timeout.Html.SelectSingleNode('./table/tbody/tr[td/pre/del]')
if($change.ChildNodes[0].InnerText -cne '5' -or $change.ChildNodes[2].InnerText -cne '6'){
    throw 'Each changed line must display both original line numbers beside its text.'
}
$added=@($pages|Where-Object Name -CEQ 'app/added.txt')[0]
if(-not $added.Html.SelectSingleNode("./table/tbody/tr[starts-with(@class,'change-line')]/td/pre[.='（なし）']") -or
    $added.Html.SelectSingleNode('.//button[@data-source-toggle or @data-line-view]')){
    throw 'A fully displayed addition must show the absent side in the same table.'
}
if(-not $index.SelectSingleNode(".//li[@data-category='FILE' and @data-type='presence']/a[@href='#$($added.Anchor)']") -or
    -not $index.SelectSingleNode(".//li[@data-category='FILE' and @data-type='modified']/a[@href='#$($timeout.Anchor)']")){
    throw 'The sidebar must distinguish changed content and assets present in only one environment.'
}
$referenceIds=@($html.SelectNodes('//table/thead/tr/th[@data-ref]') | ForEach-Object {$_.GetAttribute('data-ref')} | Sort-Object -Unique)
$embeddedIds=@($html.SelectNodes("//script[@type='application/octet-stream']") | ForEach-Object {$_.GetAttribute('id')})
if(Compare-Object $referenceIds $embeddedIds -CaseSensitive){throw 'Some embedded files are unreferenced or missing.'}
$sameLeafFiles=@($links|Where-Object{$_.Name -cin $sameLeafNames -and $_.Environment -ceq 'IT1'}|Select-Object -ExpandProperty File -Unique)
if($sameLeafFiles.Count -ne 2 -or @($sameLeafFiles|Where-Object{$_ -cnotmatch '^F-shared\.txt-[0-9A-F]{64}\.txt$'}).Count){
    throw 'Files sharing a leaf name were not exported with different hashes.'
}
$ddl=@($links|Where-Object{$_.Name -ceq 'table:[dbo].[Example]' -and $_.Environment -ceq 'IT1'})[0]
if($ddl.File -cnotmatch '^D-dbo\.Example-[0-9A-F]{64}\.json$'){throw 'The DDL file does not identify its table.'}
$dml=@($links|Where-Object{$_.Category -eq 'DB(DML)'})[0]
if($dml.File -cnotmatch '^M-dbo\.CodeMaster-[0-9A-F]{64}\.json$'){throw 'The DML file does not identify its table.'}
if(-not [Text.Encoding]::UTF8.GetString($dml.Bytes).Contains('12345678901234567890.123456789')){throw 'DML numeric precision was lost.'}
$special=@($links|Where-Object{$_.Name -ceq $specialName -and $_.Environment -ceq 'IT1'})[0]
if($special.File -cnotmatch '^S-集計_確定_\.json-[0-9A-F]{64}\.txt$'){throw 'The S3 filename was not sanitized while preserving its readable name.'}
$long=@($links|Where-Object{$_.Name -ceq $longName -and $_.Environment -ceq 'IT1'})[0]
if($long.File.Length -gt 160 -or $long.File -cnotmatch '^S-長+-[0-9A-F]{64}\.txt$'){
    throw 'The long filename was not shortened for download.'
}
$legacy=@($links|Where-Object{$_.Name -eq 'app/legacy.conf' -and $_.Environment -eq 'IT1'})[0]
if([Convert]::ToBase64String($legacy.Bytes) -cne [Convert]::ToBase64String([byte[]]@(130,160))){throw 'Undecodable original bytes were changed.'}
$legacyPage=@($pages|Where-Object Name -CEQ 'app/legacy.conf')[0]
if(-not $legacyPage.Html.SelectSingleNode('.//button[@data-source-toggle]')){throw 'Undecodable text must still offer reference information.'}
$legacyIds=@($legacyPage.Html.SelectNodes(".//tr[@class='source-previews']/td[@data-ref]") | ForEach-Object {$_.GetAttribute('data-ref')})
$downloadIds=@($html.SelectNodes('//template/button[@data-download]') | ForEach-Object {$_.GetAttribute('data-download')})
if(Compare-Object $legacyIds $downloadIds -CaseSensitive){throw 'Only undecodable fixture text should offer a save button.'}
$assetsByEnvironment=@{IT1=$leftAssets;IT2=$rightAssets}
foreach($file in @($links|Where-Object{$_.Category -in @('FILE','S3') -and $_.Name -ne 'app/data.bin' -and -not $_.Name.EndsWith('（0byteマーカー）')})){
    $kind=if($file.Category -ceq 'FILE'){'F'}else{'S'}
    $key=$kind+'|'+(Get-HexKey $file.Name)
    $original=$assetsByEnvironment[$file.Environment][$key]
    if((Get-ContentHash $file.Bytes) -cne $original.Hash){throw 'An embedded original text file was truncated or changed.'}
    if(-not $file.File.EndsWith('.txt',[StringComparison]::OrdinalIgnoreCase)){throw 'An original script reference could execute instead of opening as text.'}
}
Write-Host 'PASS: changed-only DDL/DML/FILE/S3, additions/deletions, markers, byte differences and bounded fallbacks'

$sheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
$workbook=Read-XlsxXml $report 'xl/workbook.xml'
$relationships=Read-XlsxXml $report 'xl/_rels/workbook.xml.rels'
$types=Read-XlsxXml $report '[Content_Types].xml'
$package=[IO.Compression.ZipFile]::OpenRead($report)
try{
    $project=$package.GetEntry('xl/vbaProject.bin')
    if(-not $project -or $package.GetEntry('xl/worksheets/_rels/sheet1.xml.rels') -or
        -not $types.SelectSingleNode("//*[local-name()='Override' and @PartName='/xl/workbook.xml' and @ContentType='application/vnd.ms-excel.sheet.macroEnabled.main+xml']") -or
        -not $relationships.SelectSingleNode("//*[local-name()='Relationship' and @Target='vbaProject.bin' and @Type='http://schemas.microsoft.com/office/2006/relationships/vbaProject']") -or
        -not $workbook.SelectSingleNode("//*[local-name()='workbookPr' and @codeName='ThisWorkbook']") -or
        -not $sheet.SelectSingleNode("//*[local-name()='sheetPr' and @codeName='Sheet1']")){
        throw 'The report must use the bundled macro and internal links.'
    }
    $stream=$project.Open()
    $buffer=New-Object IO.MemoryStream
    try{
        $stream.CopyTo($buffer)
        if((Get-ContentHash ($buffer.ToArray())) -cne (Get-Sha (Join-Path $root '5_比較レポート作成/scripts/2_Excelひな形/vbaProject.bin'))){
            throw 'The VBA project did not match the bundled macro.'
        }
    }finally{$buffer.Dispose();$stream.Dispose()}
}finally{$package.Dispose()}
if(@($sheet.SelectNodes("//*[local-name()='f']")).Count){throw 'Literal content was interpreted as an Excel formula.'}
$pageText=$pages.Text -join "`n"
if(-not $pageText.Contains('=1+1') -or -not $pageText.Contains('=2+2')){throw 'Formula-like text was not preserved.'}
$literalPage=@($pages|Where-Object{$_.Name -eq 'app/changed.conf'})[0]
if(-not $literalPage.Text.Contains('<b>old</b>') -or $literalPage.Html.SelectNodes('.//b').Count){throw 'Collected markup was not preserved as literal text.'}
$oldValue=$literalPage.Html.SelectSingleNode('.//pre/del')
$newValue=$literalPage.Html.SelectSingleNode('.//pre/ins')
if(-not $oldValue -or -not $newValue -or $oldValue.InnerText -cne '<b>old</b>' -or $newValue.InnerText -cne 'new' -or
    $oldValue.ParentNode.FirstChild.Value -cne 'MODE=' -or $newValue.ParentNode.FirstChild.Value -cne 'MODE='){
    throw 'A large value replacement must highlight both values and keep the shared setting name unmarked.'
}
$withSuffix=[AssetIntegrityDiff.Engine]::HighlightLinePair('x=ABCDEFGHIJK;','x=q;')
if($withSuffix[0] -cne 'x=<del>ABCDEFGHIJK</del>;' -or $withSuffix[1] -cne 'x=<ins>q</ins>;'){
    throw 'A large replacement must preserve both shared edges.'
}
$children=@($sheet.DocumentElement.ChildNodes|ForEach-Object{$_.LocalName})
if($children.IndexOf('hyperlinks') -gt $children.IndexOf('pageMargins') -and $children.Contains('pageMargins')){throw 'Hyperlinks were inserted in the wrong worksheet order.'}
$readingNote=$sheet.SelectSingleNode("//*[local-name()='c' and @r='A3']").InnerText
$sharingNote=$sheet.SelectSingleNode("//*[local-name()='c' and @r='A4']").InnerText
if($readingNote -cnotlike '*「判定」*「比較状況」*「差分を開く」*' -or
    $sharingNote -cnotlike '*先頭12桁*全64桁*「＋」*diff.html*Excel*同じ場所*マクロ*'){
    throw 'Missing instructions for using the macro workbook and diff.html.'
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
    'JAR・ZIP本体と内部'='*内部ファイルがすべて一致*本体は不一致*';'差分を開く'='*マクロ*diff.html*Microsoft Edge*'
}
foreach($label in $expectedGuide.Keys){
    $note=$inputs.SelectSingleNode("//*[local-name()='row'][*[local-name()='c' and starts-with(@r,'A') and .='$label']]/*[local-name()='c' and starts-with(@r,'B')]")
    if(-not $note -or $note.InnerText -cnotlike $expectedGuide[$label]){throw "Missing or incorrect Excel guide entry: $label"}
}
Write-Host 'PASS: readable names, duplicate leaves, Windows-safe names, relative links, literal text and precision'
Write-Host 'PASS: status guide, labels and same-workbook navigation'
Write-Host 'PASS: integrated HTML tabs, result table, detail links and input metadata'
if([AssetIntegrityDiff.Engine]::Compare([string[]]@('old'),[string[]]@('new'),[int]::MaxValue).Reason){
    throw 'A large configured limit changed a small valid comparison.'
}
$manyLeft=New-Object 'Collections.Generic.List[string]';$manyRight=New-Object 'Collections.Generic.List[string]'
$manyRows=New-Object 'Collections.Generic.List[object]'
$manyInfo=[string[]]@(New-InfoRecords 'environment' @{Type='Environment';Server='test-sql';Database='app';FileRoots=@{app='/opt/app'};S3Roots=@{}})
$manyLeft.AddRange($manyInfo);$manyRight.AddRange($manyInfo)
foreach($number in 1..2001){
    $name='app/limit-'+$number+'.txt';$key='F|'+(Get-HexKey $name)
    $manyLeft.AddRange([string[]]@(New-FileFixture F $name (Text-Bytes "old`ncommon")))
    $manyRight.AddRange([string[]]@(New-FileFixture F $name (Text-Bytes "new`ncommon")))
    $manyRows.Add([pscustomobject]@{Key=$key;Scope='files';Category='FILE';Name=$name})
}
$manyLeftSnapshot=Read-SnapshotRecords $manyLeft.ToArray();$manyRightSnapshot=Read-SnapshotRecords $manyRight.ToArray()
$manySources=@(
    (New-DifferenceSource IT1 IT1 $manyLeftSnapshot (Get-SnapshotAssets $manyLeftSnapshot) @('files'))
    (New-DifferenceSource IT2 IT2 $manyRightSnapshot (Get-SnapshotAssets $manyRightSnapshot) @('files'))
)
$manyDetails=New-DifferenceReport $manyRows.ToArray() $manySources (Join-Path $output 'over-2000') 3000
if($manyDetails.Rows.Count -ne 2001 -or $manyDetails.Rows[-1].BlockIndex -lt 0){
    throw 'The report omitted detailed differences after the first 2,000 rows.'
}
Write-Host 'PASS: more than 2,000 detailed rows and configured limits above 2,000 without oversized trace allocation'
Write-Host "All difference checks passed. Report: $report"
