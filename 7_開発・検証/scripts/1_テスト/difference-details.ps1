$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/InputInformation.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/Write-HtmlReport.ps1')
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
    $result=[AssetIntegrityDiff.Engine]::Compare($left,$right)
    $changes=@($result.Edits|Where-Object{$_.Kind -ne ' '})
    if(-not $result.Exact -or $changes.Count -ne ($left.Length+$right.Length-2*$matrix[0,0])){throw 'The difference is not a minimal edit script.'}
    $deleted=@{};$inserted=@{}
    foreach($edit in $changes){if($edit.Kind -eq '-'){$deleted[$edit.LeftLine]=$true}else{$inserted[$edit.RightLine]=$edit.Text}}
    $oldIndex=1;$rebuilt=@(for($j=1;$j -le $right.Length;$j++){if($inserted.ContainsKey($j)){$inserted[$j]}else{while($deleted.ContainsKey($oldIndex)){$oldIndex++};$left[$oldIndex-1];$oldIndex++}})
    if(($rebuilt -join '|') -cne ($right -join '|')){throw 'The edit script does not reconstruct the target.'}
}
if([AssetIntegrityDiff.Engine]::Compare([string[]]@(),[string[]]@()).Edits.Count){throw 'Empty files differ.'}
if([AssetIntegrityDiff.Engine]::Compare([string[]]@(),[string[]]@('added')).Edits.Count -ne 1){throw 'Insertion into an empty file was omitted.'}
$largeLeft=[string[]](@('old')+(@('same')*20000))
$largeRight=[string[]](@('new')+(@('same')*20000))
$largeText=[AssetIntegrityDiff.Engine]::Compare($largeLeft,$largeRight)
if(-not $largeText.Exact -or $largeText.Edits.Count -ne 2 -or $largeText.CommonSuffix -ne 20000){throw 'A file over 20,000 lines lost its difference.'}
Write-Host 'PASS: independent edit-script oracle, reconstruction and source files longer than 20,000 lines'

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
    $prefix=if($side -eq 'left'){'old'}else{'new'}
    $many=(@(1..600|ForEach-Object{$prefix+$_})+@('common anchor')+@(601..1200|ForEach-Object{$prefix+$_})) -join "`n"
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
$details=New-DifferenceReport $rows $sources $output -TextExtensions @('sh','json','py','txt','conf','env')
if(@($details.Rows|Where-Object{$_.Name -eq 'app/same.txt'}).Count){throw 'An unchanged file was included.'}
foreach($expected in @('app/changed.conf','app/added.txt','app/removed.txt','app/empty-added.txt','table:[dbo].[Example]','sequence:[dbo].[ExampleSequence]','[dbo].[CodeMaster]','assets/settings.json','assets/empty/（0byteマーカー）')){
    if(-not @($details.Rows|Where-Object{$_.Name -ceq $expected}).Count){throw "A changed asset was omitted: $expected"}
}
foreach($check in @(@{Name='app/legacy.conf';Text='文字コード'},@{Name='app/data.bin';Text='本文未収集'},@{Name='app/newline.txt';Text='バイト列'},@{Name='app/bom.txt';Text='バイト列'},@{Name='app/empty-added.txt';Text='有無'})){
    $row=@($details.Rows|Where-Object{$_.Name -ceq $check.Name})[0]
    if(-not $row.Position.Contains($check.Text)){throw ('Incorrect fallback: '+$check.Name)}
}
if(@($details.Rows|Where-Object{$_.Basis -cne 'IT1' -or $_.Target -cne 'IT2'}).Count){throw 'Detail and hash comparison sources differ.'}
$report=Join-Path $output 'diff.html'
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
    IndexRoots=@{'FILE|app'=@(@{Environment='LOCAL';Path='C:/Git & build/app'},@{Environment='IT1';Path='/opt/app'},@{Environment='IT2';Path='/srv/app'})}
    PathMappingRows=,@('FILE','app','IT1','test/config.conf','config.conf')
}
$createdJst=[DateTime]::new(2026,1,1,13,0,0)
$reportTimes=@{('F|'+(Get-HexKey 'app/timeout.conf'))=@($createdJst,'未取得')}
[void](Write-HtmlReport $details $reportRows $profiles $reportInputs $reportTimes $createdJst)
$links=@(Get-ReportDifferenceLinks $report | Sort-Object Name,Environment,File -Unique)
$pages=@(Get-ReportDifferencePages $report)
if(Compare-Object @('diff.html') @(Get-ChildItem -LiteralPath $output -Force -Name) -CaseSensitive){
    throw 'The reports must contain only a single HTML file.'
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
    -not $html.SelectSingleNode('//input[@id="result-summary"]') -or
    -not $html.SelectSingleNode('//select[@id="result-environment"]/option[.="IT2"]') -or
    -not $html.SelectSingleNode('//select[@id="result-type"]/option[@value="presence"]') -or
    -not $html.SelectSingleNode('//table[@id="results"]/thead/tr/th[.="差分概要"]') -or
    -not $html.SelectSingleNode('//select[@id="result-category"]/option[.="FILE"]') -or
    -not $html.SelectSingleNode('//select[@id="result-verdict"]/option[.="不一致"]')){
    throw 'The comparison tab must list the same assets with search and filter controls.'
}
$summaryLinks=$html.SelectNodes('//table[@id="results"]//a[@class="open-diff"]')
$summaryIds=@($summaryLinks | ForEach-Object {$_.GetAttribute('href').TrimStart('#')})
if(Compare-Object $summaryIds $pages.Anchor -CaseSensitive){throw 'The HTML comparison links and details point to different sections.'}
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
$indexIds=@($index.SelectNodes(".//li[@class='index-item']/a") | ForEach-Object {$_.GetAttribute('href').TrimStart('#')})
if(Compare-Object $indexIds $pages.Anchor -CaseSensitive){throw 'The HTML index links and details point to different sections.'}
$indexRoot=$index.SelectSingleNode('.//li[@class="index-root"][div/strong="app"]')
$nestedFile=$indexRoot.SelectSingleNode('.//details[summary/@title="app/one/"]//a[@class="index-file-link" and @title="app/one/shared.txt"]')
if(-not $nestedFile -or $nestedFile.InnerText -cne 'shared.txt' -or
    $nestedFile.GetAttribute('href') -cne $nestedFile.ParentNode.SelectSingleNode('./ul/li/a').GetAttribute('href') -or
    -not $indexRoot.SelectSingleNode('./dl/dd[.="C:/Git & build/app"]') -or
    -not $indexRoot.SelectSingleNode('./dl/dd[.="/srv/app"]') -or
    $nestedFile.ParentNode.SelectSingleNode('./details')){
    throw 'The sidebar must show the roots, create folder groups and link files to the first environment.'
}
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
$differenceReason='改行コード・BOM等のバイト列が異なります。'
foreach($name in @('app/bom.txt','app/newline.txt')){
    $page=@($pages | Where-Object Name -CEQ $name)[0]
    $summary=$html.SelectSingleNode("//table[@id='results']//tr[@data-asset='$name']/td[@class='comparison-summary']/ul/li")
    if(-not $summary -or $summary.InnerText -cne "IT1 → IT2・内容変更。$differenceReason" -or
        [regex]::Matches($page.Text,[regex]::Escape($differenceReason)).Count -ne 1 -or
        -not $page.Html.SelectSingleNode('.//tr[@class="diff-info"]')){
        throw 'A byte-only difference needs one reason in each tab and per-side encoding details.'
    }
}
$largePage=@($pages|Where-Object Name -CEQ 'app/many.txt')[0]
if($largePage.Html.SelectNodes('.//tr[contains(@class,"change-line")]').Count -ne 1200 -or
    -not $largePage.Text.Contains('区間内をまとめて置換') -or -not $largePage.Text.Contains('common anchor') -or
    -not $largePage.Text.Contains('old1200') -or -not $largePage.Text.Contains('new1200')){
    throw 'A difference over the exact search budget must retain common anchors and display all changed lines.'
}
$longLinePage=@($pages|Where-Object Name -CEQ 'app/long.txt')[0]
if($longLinePage.Html.SelectSingleNode('.//td[@class="diff-removed"]/pre').InnerText -cne ('a'*201) -or
    $longLinePage.Html.SelectSingleNode('.//td[@class="diff-added"]/pre').InnerText -cne ('b'*201)){
    throw 'A line longer than 200 characters must be rendered in full.'
}
Write-Host 'PASS: readable names, duplicate leaves, Windows-safe names, relative links, literal text and precision'
Write-Host 'PASS: integrated HTML tabs, result table, detail links and input metadata'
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
$manyDetails=New-DifferenceReport $manyRows.ToArray() $manySources (Join-Path $output 'over-2000') -TextExtensions @('txt')
if($manyDetails.Rows.Count -ne 2001 -or $manyDetails.Rows[-1].BlockIndex -lt 0){
    throw 'The report omitted detailed differences after the first 2,000 rows.'
}
Write-Host 'PASS: more than 2,000 assets and detailed comparison without a row-count cap'
Write-Host "All difference checks passed. Report: $report"
