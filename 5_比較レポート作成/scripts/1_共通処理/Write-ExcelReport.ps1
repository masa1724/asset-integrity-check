function Write-ExcelReport([string]$Path,[object[]]$Rows,[object[]]$Environments,$Inputs,$Links,$AssetTimestamps) {
    if(-not $Environments.Count -or $Environments.Count -gt 61){throw 'Excel reports support up to 60 target environments and LOCAL.'}
    $ns='http://schemas.openxmlformats.org/spreadsheetml/2006/main'
    $relationshipNs='http://schemas.openxmlformats.org/officeDocument/2006/relationships'

    function Get-ColumnLetter([int]$Index) {
        $label=''
        while($Index -gt 0){
            $Index--
            $label=([char](65+($Index % 26))).ToString()+$label
            $Index=[Math]::Floor($Index/26)
        }
        return $label
    }
    function Get-WorksheetText([string]$Text) {
        if($Text.Length -gt 32767){$Text=$Text.Substring(0,32766);if([char]::IsHighSurrogate($Text[$Text.Length-1])){$Text=$Text.Substring(0,$Text.Length-1)};$Text+='…'}
        $safe=[regex]::Replace($Text,'[\x00-\x08\x0B\x0C\x0E-\x1F]',{param($m) '\u'+([int][char]$m.Value).ToString('X4')})
        return [Security.SecurityElement]::Escape($safe)
    }
    function New-Cell([string]$Address,[string]$Style,$Value) {
        if($Value -is [DateTime] -and $Value.Year -ge 1900){
            $serial=$Value.ToOADate()
            if($serial -lt 61){$serial--}
            return '<c r="'+$Address+'" s="'+$Style+'"><v>'+$serial.ToString('R',[Globalization.CultureInfo]::InvariantCulture)+'</v></c>'
        }
        if($Value -is [DateTime]){$Value=$Value.ToString('yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)}
        return '<c r="'+$Address+'" s="'+$Style+'" t="inlineStr"><is><t xml:space="preserve">'+(Get-WorksheetText ([string]$Value))+'</t></is></c>'
    }
    function New-Row([int]$Index,[int]$Height,[string[]]$Cells) {
        return '<row r="'+$Index+'" ht="'+$Height+'" customHeight="1">'+($Cells -join '')+'</row>'
    }
    function Get-TextLines([string]$Value,[int]$Width) {
        $count=0
        foreach($line in ($Value -split "\r?\n")){
            $units=$line.Length+[regex]::Matches($line,'[^\x00-\xFF]').Count
            $count+=[Math]::Max(1,[Math]::Ceiling($units/[Math]::Max(1,$Width-2)))
        }
        return $count
    }
    function ConvertTo-Jst($Value) {
        if(-not $Value -or ($Value -is [string] -and $Value -ceq '未収集')){return '未収集'}
        $time=if($Value -is [DateTime]){$Value.ToUniversalTime()}elseif($Value -is [DateTimeOffset]){$Value.UtcDateTime}else{[DateTimeOffset]::Parse($Value,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime}
        return $time.AddHours(9)
    }
    function Read-TemplateStyles {
        $reader=New-Object IO.StreamReader ($zip.GetEntry('xl/worksheets/sheet1.xml').Open())
        try{[xml]$sheet=$reader.ReadToEnd()}finally{$reader.Dispose()}
        $styleNames=@('Title','Muted','Group','Header','Text','Match','Mismatch','Unavailable','Date','Link','Excluded','Section')
        $styles=@{}
        for($i=0;$i -lt $styleNames.Count;$i++){
            $address=(Get-ColumnLetter ($i+1))+'1'
            $cell=$sheet.SelectSingleNode("//*[local-name()='c' and @r='$address']")
            if(-not $cell -or -not $cell.HasAttribute('s')){throw "Missing Excel template style for $($styleNames[$i])."}
            $styles[$styleNames[$i]]=$cell.GetAttribute('s')
        }
        return $styles
    }
    function Save-WorkbookPart([string]$Entry,[string]$Xml) {
        $old=$zip.GetEntry($Entry)
        if($old){$old.Delete()}
        $stream=$zip.CreateEntry($Entry,[IO.Compression.CompressionLevel]::Optimal).Open()
        try{
            $bytes=[Text.Encoding]::UTF8.GetBytes($Xml)
            $stream.Write($bytes,0,$bytes.Length)
        }finally{$stream.Dispose()}
    }
    function Save-Worksheet([int]$Number,$Rows,[int[]]$Widths,[string]$Pane,[string]$Extras) {
        $columns=@(for($i=0;$i -lt $Widths.Count;$i++){
            $n=$i+1
            '<col min="'+$n+'" max="'+$n+'" width="'+$Widths[$i]+'" customWidth="1"/>'
        }) -join ''
        $last=(Get-ColumnLetter $Widths.Count)+$Rows.Count
        $markup='<worksheet xmlns="'+$ns+'" xmlns:r="'+$relationshipNs+'"><dimension ref="A1:'+$last+'"/><sheetViews><sheetView showGridLines="0" workbookViewId="0">'+$Pane+'</sheetView></sheetViews><sheetFormatPr defaultRowHeight="15"/><cols>'+$columns+'</cols><sheetData>'+($Rows -join '')+'</sheetData>'+$Extras+'<pageMargins left="0.25" right="0.25" top="0.25" bottom="0.25" header="0" footer="0"/><pageSetup orientation="landscape"/></worksheet>'
        Save-WorkbookPart ('xl/worksheets/sheet'+$Number+'.xml') $markup
    }
    function Add-InputTable($SheetRows,[string]$Title,[string[]]$Headers,[object[]]$TableRows,[int[]]$DateColumns) {
        $index=$SheetRows.Count+1
        $section=@(for($i=0;$i -lt $Headers.Count;$i++){
            New-Cell ((Get-ColumnLetter ($i+1))+$index) $styles.Section $(if($i -eq 0){$Title})
        })
        $SheetRows.Add((New-Row $index 19 $section))
        $index++
        $header=@(for($i=0;$i -lt $Headers.Count;$i++){New-Cell ((Get-ColumnLetter ($i+1))+$index) $styles.Header $Headers[$i]})
        $SheetRows.Add((New-Row $index 22 $header))
        if(-not $TableRows.Count){$index++;$SheetRows.Add((New-Row $index 18 (New-Cell "A$index" $styles.Muted '該当なし')))}
        foreach($values in $TableRows){
            $index++;$height=18
            $cells=@(for($i=0;$i -lt $Headers.Count;$i++){
                $value=$values[$i]
                $style=$styles.Text
                if($i -in $DateColumns){$value=if($value){ConvertTo-Jst $value}else{'—'};if($value -is [DateTime]){$style=$styles.Date}}
                if(-not $value){$value='—'}
                if($value -in @('—','設定なし','未収集')){$style=$styles.Muted}
                if($value -isnot [DateTime]){$height=[Math]::Max($height,14*(Get-TextLines $value $inputWidths[$i])+4)}
                New-Cell ((Get-ColumnLetter ($i+1))+$index) $style $value
            })
            $SheetRows.Add((New-Row $index ([Math]::Min($height,409)) $cells))
        }
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $template=Join-Path $PSScriptRoot '../2_Excelひな形/ReportTemplate.xlsx'
    $output=[IO.Path]::GetFullPath($Path)
    $partial=$output+'.partial'
    Copy-Item -LiteralPath $template -Destination $partial -Force
    try{
        $zip=[IO.Compression.ZipFile]::Open($partial,[IO.Compression.ZipArchiveMode]::Update)
        try{
            $styles=Read-TemplateStyles
            $reportRows=New-Object 'Collections.Generic.List[string]'
            $reportRows.Add((New-Row 1 14 @()))
            $reportRows.Add((New-Row 2 24 (New-Cell 'A2' $styles.Title '資材の比較結果')))
            $reportRows.Add((New-Row 3 14 (New-Cell 'A3' $styles.Muted '比較結果')))
            $reportRows.Add((New-Row 4 8 @()))
            $diffCount=@($Rows|Where-Object{$_.Status -eq '不一致'}).Count
            $unavailableCount=@($Rows|Where-Object{$_.Status -eq '比較不可'}).Count
            $reportRows.Add((New-Row 5 18 @((New-Cell 'A5' $styles.Muted "差分あり $($diffCount)件"),(New-Cell 'B5' $styles.Muted "比較不可 $($unavailableCount)件"))))

            $reportWidths=@(26,21)
            $merges=New-Object 'Collections.Generic.List[string]'
            $groups=New-Object 'Collections.Generic.List[string]'
            $headers=New-Object 'Collections.Generic.List[string]'
            $headers.Add((New-Cell 'A7' $styles.Header '資材名'))
            $headers.Add((New-Cell 'B7' $styles.Header '判定'))
            for($i=0;$i -lt $Environments.Count;$i++){
                $hashColumn=Get-ColumnLetter (3+2*$i);$dateColumn=Get-ColumnLetter (4+2*$i)
                $groups.Add((New-Cell ($hashColumn+'6') $styles.Group $Environments[$i].Name))
                $groups.Add((New-Cell ($dateColumn+'6') $styles.Group ''))
                $merges.Add('<mergeCell ref="'+$hashColumn+'6:'+$dateColumn+'6"/>')
                $headers.Add((New-Cell ($hashColumn+'7') $styles.Header 'ハッシュ・状態'))
                $headers.Add((New-Cell ($dateColumn+'7') $styles.Header '資材日時'))
                $reportWidths+=@(17,17)
            }
            $reportRows.Add((New-Row 6 20 $groups.ToArray()))
            $reportRows.Add((New-Row 7 22 $headers.ToArray()))
            $linkNodes=New-Object 'Collections.Generic.List[string]'
            $relationships=New-Object 'Collections.Generic.List[string]'
            $display=@{'（点検対象外）'='対象外';'（なし）'='なし';'（あり）'='あり';'（比較元なし）'='比較元なし'}
            $decisionStyles=@{'一致'=$styles.Match;'不一致'=$styles.Mismatch;'比較不可'=$styles.Unavailable}
            foreach($row in $Rows){
                $index=$reportRows.Count+1
                $cells=New-Object 'Collections.Generic.List[string]'
                $name=$row.Name+"`n"+$row.Category
                $decision=$row.Status+$(if($row.Reason){"`n"+$row.Reason})
                $cells.Add((New-Cell "A$index" $styles.Text $name))
                $cells.Add((New-Cell "B$index" $decisionStyles[$row.Status] $decision))
                $height=[Math]::Max((Get-TextLines $name $reportWidths[0]),(Get-TextLines $decision $reportWidths[1]))
                $assetTime=$AssetTimestamps[$row.Key]
                for($i=0;$i -lt $Environments.Count;$i++){
                    $environment=$Environments[$i].Name
                    $hash=[string]$(if($environment -eq 'LOCAL'){$row.Reference}else{$row.EnvironmentHashes[$environment]})
                    $value=if($display.ContainsKey($hash)){$display[$hash]}else{$hash}
                    $style=$styles.Text
                    if($hash -in @('（点検対象外）','（比較元なし）','未収集')){$style=$styles.Excluded}
                    elseif($row.Status -eq '不一致' -and $hash -cne $row.BasisHash){$style=$styles.Mismatch}
                    $cell=(Get-ColumnLetter (3+2*$i))+$index
                    $linkPath=$null
                    if($Links.TryGetValue(($row.Key+'|'+$environment),[ref]$linkPath)){
                        $id='rDiff'+($linkNodes.Count+1)
                        $target=(@($linkPath.Split('/')|ForEach-Object{[Uri]::EscapeDataString($_)}) -join '/')
                        $linkNodes.Add('<hyperlink ref="'+$cell+'" r:id="'+$id+'"/>')
                        $relationships.Add('<Relationship Id="'+$id+'" Type="'+$relationshipNs+'/hyperlink" Target="'+$target+'" TargetMode="External"/>')
                        $value+="`n差分を開く";$style=$styles.Link
                    }
                    $height=[Math]::Max($height,(Get-TextLines $value ($reportWidths[2]+2)))
                    $cells.Add((New-Cell $cell $style $value))
                    $date=if($assetTime){$assetTime[$i]}else{$null}
                    $dateStyle=if($date -is [DateTime]){$styles.Date}else{$styles.Muted}
                    if($date -in @('（点検対象外）','（なし）','（比較元なし）') -or -not $date){$date='—'}
                    $cells.Add((New-Cell ((Get-ColumnLetter (4+2*$i))+$index) $dateStyle $date))
                }
                $reportRows.Add((New-Row $index ([Math]::Min(409,14*$height+6)) $cells.ToArray()))
            }
            $filter='A7:'+(Get-ColumnLetter $reportWidths.Count)+$reportRows.Count
            $extras='<autoFilter ref="'+$filter+'"/><mergeCells count="'+$merges.Count+'">'+($merges -join '')+'</mergeCells>'
            if($linkNodes.Count){
                $extras+='<hyperlinks>'+($linkNodes -join '')+'</hyperlinks>'
                Save-WorkbookPart 'xl/worksheets/_rels/sheet1.xml.rels' ('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'+($relationships -join '')+'</Relationships>')
            }
            Save-Worksheet 1 $reportRows $reportWidths '<pane xSplit="2" ySplit="7" topLeftCell="C8" activePane="bottomRight" state="frozen"/><selection pane="bottomRight" activeCell="C8" sqref="C8"/>' $extras

            $inputWidths=@(20,25,20,39,26)
            for($i=$inputWidths.Count;$i -lt $Inputs.RootHeaders.Count;$i++){$inputWidths+=26}
            $inputRows=New-Object 'Collections.Generic.List[string]'
            $inputRows.Add((New-Row 1 14 @()))
            $inputRows.Add((New-Row 2 24 (New-Cell 'A2' $styles.Title '資材の取得元と収集条件')))
            $inputRows.Add((New-Row 3 14 (New-Cell 'A3' $styles.Muted '比較に使ったデータ')))
            $inputRows.Add((New-Row 4 8 @()))
            $inputRows.Add((New-Row 5 18 @((New-Cell 'A5' $styles.Text 'Excelの作成日時（JST）'),(New-Cell 'B5' $styles.Date ([DateTime]::UtcNow.AddHours(9))))))
            $inputRows.Add((New-Row 6 8 @()))
            Add-InputTable $inputRows 'Git資材' @('リポジトリ名','用途','ブランチ名','コミット','DB最新化日時（JST）') $Inputs.GitRows @(4)
            $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
            Add-InputTable $inputRows '各環境の収集データ' @('環境','収集日時（JST）','収集範囲') $Inputs.EnvironmentRows @(1)
            $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
            Add-InputTable $inputRows 'FILE・S3の起点の対応' $Inputs.RootHeaders $Inputs.RootRows @()
            if($Inputs.Contains('PathMappingRows') -and $Inputs.PathMappingRows.Count){
                $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
                Add-InputTable $inputRows '環境別の配置パス' @('区分','比較ID','環境','Git側の相対パス','配置後の相対パス') $Inputs.PathMappingRows @()
            }
            Save-Worksheet 2 $inputRows $inputWidths '' ''
        }finally{$zip.Dispose()}
        Move-Item -LiteralPath $partial -Destination $output -Force
    }finally{
        if(Test-Path -LiteralPath $partial){Remove-Item -LiteralPath $partial -Force}
    }
}
