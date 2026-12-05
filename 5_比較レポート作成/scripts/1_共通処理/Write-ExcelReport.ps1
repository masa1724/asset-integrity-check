function Write-ExcelReport([string]$Path, [object[]]$Rows, [object[]]$Timestamps, [object[]]$Environments, [object[]]$Inputs, [object[]]$Details, $AssetTimestamps) {
    # The first-available-source expression stays within Excel's nested IF limit.
    if (-not $Environments.Count -or $Environments.Count -gt 60) { throw 'Excel reports support 1 to 60 environment columns.' }
    function Get-ColumnLetter([int]$Index) {
        $label=''
        while ($Index -gt 0) { $Index--; $label=([char](65+($Index % 26))).ToString()+$label; $Index=[Math]::Floor($Index/26) }
        return $label
    }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $template=Join-Path $PSScriptRoot '../2_Excelひな形/ReportTemplate.xlsx'
    $output=[IO.Path]::GetFullPath($Path)
    Copy-Item -LiteralPath $template -Destination ($output+'.partial') -Force
    $zip=[IO.Compression.ZipFile]::Open(($output+'.partial'),[IO.Compression.ZipArchiveMode]::Update)
    function Read-ZipXml([string]$Name) {
        $reader=New-Object IO.StreamReader ($zip.GetEntry($Name).Open())
        try { $doc=New-Object Xml.XmlDocument; $doc.PreserveWhitespace=$true; $doc.LoadXml($reader.ReadToEnd()); return ,$doc } finally { $reader.Dispose() }
    }
    function Save-ZipXml([string]$Name,$Document) {
        if($zip.GetEntry($Name)){$zip.GetEntry($Name).Delete()}
        $entry=$zip.CreateEntry($Name,[IO.Compression.CompressionLevel]::Optimal)
        $stream=$entry.Open()
        try { $settings=New-Object Xml.XmlWriterSettings; $settings.Encoding=New-Object Text.UTF8Encoding $false; $writer=[Xml.XmlWriter]::Create($stream,$settings); try { $Document.Save($writer) } finally { $writer.Dispose() } } finally { $stream.Dispose() }
    }
    function Get-Style($Doc,[string]$Address) {
        $cell=$Doc.SelectSingleNode("//*[local-name()='c' and @r='$Address']")
        if ($null -eq $cell -or -not $cell.HasAttribute('s')) { return '0' }
        return $cell.GetAttribute('s')
    }
    function Xml-Text([string]$Value) {
        $safe=[regex]::Replace($Value,'[\x00-\x08\x0B\x0C\x0E-\x1F]',{ param($m) '\u'+([int][char]$m.Value).ToString('X4') })
        return [Security.SecurityElement]::Escape($safe)
    }
    function Text-Cell([string]$Address,[string]$Style,[string]$Value) {
        return '<c r="'+$Address+'" s="'+$Style+'" t="inlineStr"><is><t xml:space="preserve">'+(Xml-Text $Value)+'</t></is></c>'
    }
    function Date-Cell([string]$Address,[string]$Style,$Value) {
        if($Value -isnot [DateTime]){return (Text-Cell $Address $Style ([string]$Value))}
        $culture=[Globalization.CultureInfo]::InvariantCulture
        if($Value.Year -lt 1900){return (Text-Cell $Address $Style $Value.ToString('yyyy-MM-dd HH:mm:ss',$culture))}
        $serial=$Value.ToOADate()
        if($serial -lt 61){$serial--} # Excel's 1900 system includes a fictitious February 29.
        return '<c r="'+$Address+'" s="'+$Style+'"><v>'+$serial.ToString('R',$culture)+'</v></c>'
    }
    function Set-SheetRows($Doc,[string]$Xml,[string]$Dimension) {
        $data=$Doc.SelectSingleNode("//*[local-name()='sheetData']")
        $newData=New-Object Xml.XmlDocument
        $newData.LoadXml('<sheetData xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'+$Xml+'</sheetData>')
        [void]$data.ParentNode.ReplaceChild($Doc.ImportNode($newData.DocumentElement,$true),$data)
        $dim=$Doc.SelectSingleNode("//*[local-name()='dimension']")
        if ($dim) { $dim.SetAttribute('ref',$Dimension) }
    }
    try {
        $doc=Read-ZipXml 'xl/worksheets/sheet1.xml'
        $hashHeaders=@('種別','資材名','Git正本のハッシュ')+@($Environments | ForEach-Object { $_.Name+'のハッシュ' })
        $hashColumnCount=$hashHeaders.Count
        $headers=$hashHeaders+@('日時の種類')+@($Environments|ForEach-Object{$_.Name+'の日時'})
        $columnCount=$headers.Count
        $letters=@(1..$columnCount | ForEach-Object { Get-ColumnLetter $_ })
        $lastColumn=$letters[-1]
        $lastHashColumn=$letters[$hashColumnCount-1]
        $styles=@{}; $headerStyles=@{}
        for ($i=0; $i -lt $columnCount; $i++) {
            $c=$letters[$i]
            $templateColumn=if($i -lt 3){$c}elseif($i -lt $hashColumnCount){'D'}elseif($i -eq $hashColumnCount){'G'}else{'H'}
            $styles[$c]=Get-Style $doc ($templateColumn+'2'); $headerStyles[$c]=Get-Style $doc ($templateColumn+'1')
        }
        $cols=$doc.SelectSingleNode("//*[local-name()='cols']")
        if ($cols) {
            $hashColumn=$cols.SelectSingleNode("*[local-name()='col' and number(@min)<=3 and number(@max)>=3]")
            if ($hashColumn) {
                $width=$hashColumn.GetAttribute('width')
                $labelWidth=$cols.SelectSingleNode("*[local-name()='col' and number(@min)<=2 and number(@max)>=2]").GetAttribute('width')
                $newCols=New-Object Xml.XmlDocument
                $dateKindColumn=$hashColumnCount+1
                $newCols.LoadXml('<cols xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><col min="1" max="1" width="'+$cols.FirstChild.GetAttribute('width')+'" customWidth="1"/><col min="2" max="2" width="'+$labelWidth+'" customWidth="1"/><col min="3" max="'+$hashColumnCount+'" width="'+$width+'" customWidth="1"/><col min="'+$dateKindColumn+'" max="'+$dateKindColumn+'" width="32" customWidth="1"/><col min="'+($dateKindColumn+1)+'" max="'+$columnCount+'" width="24" customWidth="1"/></cols>')
                [void]$cols.ParentNode.ReplaceChild($doc.ImportNode($newCols.DocumentElement,$true),$cols)
            }
        }
        $xml=New-Object Text.StringBuilder
        [void]$xml.Append('<row r="1" ht="28" customHeight="1">')
        for ($i=0; $i -lt $columnCount; $i++) { [void]$xml.Append((Text-Cell ($letters[$i]+'1') $headerStyles[$letters[$i]] $headers[$i])) }
        [void]$xml.Append('</row>')
        $rowIndex=2
        foreach ($row in $Rows) {
            $values=@($row.Category,$row.Name,$row.Reference)+@($Environments | ForEach-Object { $row.EnvironmentHashes[$_.Name] })
            $weighted=0
            foreach ($ch in ([string]$row.Name).ToCharArray()) { $weighted+= $(if ([int]$ch -gt 255) { 2 } else { 1 }) }
            $height=[Math]::Min(409,[Math]::Max(32,14*[Math]::Ceiling($weighted/45.0)))
            [void]$xml.Append('<row r="'+$rowIndex+'" ht="'+$height.ToString([Globalization.CultureInfo]::InvariantCulture)+'" customHeight="1">')
            for ($i=0; $i -lt $hashColumnCount; $i++) { [void]$xml.Append((Text-Cell ($letters[$i]+$rowIndex) $styles[$letters[$i]] ([string]$values[$i]))) }
            if($AssetTimestamps -and $AssetTimestamps.ContainsKey($row.Key)){
                $assetTime=$AssetTimestamps[$row.Key]
                $c=$letters[$hashColumnCount]
                [void]$xml.Append((Text-Cell ($c+$rowIndex) $styles[$c] $assetTime.DateKind))
                for($i=0;$i -lt $Environments.Count;$i++){
                    $c=$letters[$hashColumnCount+1+$i]
                    [void]$xml.Append((Date-Cell ($c+$rowIndex) $styles[$c] $assetTime.Values[$i]))
                }
            }
            [void]$xml.Append('</row>'); $rowIndex++
        }
        $last=[Math]::Max(1,$rowIndex-1)
        Set-SheetRows $doc $xml.ToString() ('A1:'+$lastColumn+$last)
        $sourceRange='$C2:$'+$lastHashColumn+'2'
        $sourceCount='COUNTA('+$sourceRange+')-COUNTIF('+$sourceRange+',"未収集")-COUNTIF('+$sourceRange+',"（点検対象外）")-COUNTIF('+$sourceRange+',"（比較元なし）")'
        $reference='$'+$lastHashColumn+'2'
        for ($i=$hashColumnCount-2; $i -ge 2; $i--) { $cell='$'+$letters[$i]+'2'; $reference='IF(AND('+$cell+'<>"未収集",'+$cell+'<>"（点検対象外）",'+$cell+'<>"（比較元なし）"),'+$cell+','+$reference+')' }
        $presentCount=$sourceCount+'-COUNTIF('+$sourceRange+',"（なし）")'
        $formulas=@(('OR(D2="（点検対象外）",D2="未収集",'+$sourceCount+'<2,'+$presentCount+'=0)'),('AND(D2<>"（点検対象外）",D2<>"未収集",'+$sourceCount+'>=2,'+$presentCount+'>0,EXACT(D2,'+$reference+'))'),('AND(D2<>"（点検対象外）",D2<>"未収集",'+$sourceCount+'>=2,'+$presentCount+'>0,NOT(EXACT(D2,'+$reference+')))'))
        foreach ($cf in $doc.SelectNodes("//*[local-name()='conditionalFormatting']")) {
            $cf.SetAttribute('sqref',('D2:'+$lastHashColumn+[Math]::Max(2,$last)))
            $rules=@($cf.SelectNodes("*[local-name()='cfRule']"))
            if ($rules.Count -ne 3) { throw 'Invalid conditional formatting template.' }
            for ($i=0; $i -lt 3; $i++) { $rules[$i].SelectSingleNode("*[local-name()='formula']").InnerText=$formulas[$i] }
        }
        $filter=$doc.SelectSingleNode("//*[local-name()='autoFilter']")
        if (-not $filter) { $filter=$doc.CreateElement('autoFilter',$doc.DocumentElement.NamespaceURI); [void]$doc.DocumentElement.InsertAfter($filter,$doc.SelectSingleNode("//*[local-name()='sheetData']")) }
        $filter.SetAttribute('ref',('A1:'+$lastColumn+$last))
        Save-ZipXml 'xl/worksheets/sheet1.xml' $doc

        $doc=Read-ZipXml 'xl/worksheets/sheet2.xml'
        $a=Get-Style $doc 'A2'; $b=Get-Style $doc 'B2'
        $xml=New-Object Text.StringBuilder
        [void]$xml.Append('<row r="1" ht="20" customHeight="1">'+(Text-Cell 'A1' (Get-Style $doc 'A1') '対象')+(Text-Cell 'B1' (Get-Style $doc 'B1') 'タイムスタンプ（JST）')+'</row>')
        $i=2
        foreach ($stamp in $Timestamps) {
            [void]$xml.Append('<row r="'+$i+'" ht="20" customHeight="1">'+(Text-Cell ('A'+$i) $a $stamp.Label))
            if ($stamp.Value) {
                $utc=if($stamp.Value -is [DateTime]){$stamp.Value.ToUniversalTime()}elseif($stamp.Value -is [DateTimeOffset]){$stamp.Value.UtcDateTime}else{[DateTimeOffset]::Parse($stamp.Value,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime}
                $time=$utc.AddHours(9)
                [void]$xml.Append('<c r="B'+$i+'" s="'+$b+'"><v>'+$time.ToOADate().ToString('R',[Globalization.CultureInfo]::InvariantCulture)+'</v></c>')
            } else { [void]$xml.Append((Text-Cell ('B'+$i) $a '未収集')) }
            [void]$xml.Append('</row>'); $i++
        }
        Set-SheetRows $doc $xml.ToString() ('A1:B'+($i-1))
        Save-ZipXml 'xl/worksheets/sheet2.xml' $doc
        $timestampLast=$i-1
        $doc=Read-ZipXml 'xl/worksheets/sheet3.xml'
        $inputHeaders=@('種別','環境','資材・対象','参照先・入力ファイル','ブランチ','コミット','作成日時','定義変更日時','備考')
        $inputColumns=@('A','B','C','D','E','F','G','H','I')
        $inputProperties=@('Category','Environment','Name','Source','Branch','Commit','Created','Modified','Note')
        $inputWidths=@(16,18,38,62,24,46,24,24,48)
        $xml=New-Object Text.StringBuilder
        [void]$xml.Append('<row r="1" ht="28" customHeight="1">')
        for($c=0;$c -lt 9;$c++){[void]$xml.Append((Text-Cell ($inputColumns[$c]+'1') (Get-Style $doc ($inputColumns[$c]+'1')) $inputHeaders[$c]))}
        [void]$xml.Append('</row>');$inputIndex=2
        foreach($inputRow in $Inputs){
            $values=@();$height=28
            for($c=0;$c -lt 9;$c++){
                $value=[string]$inputRow.($inputProperties[$c]);if(-not $value){$value='未取得'};$values+=$value
                $weighted=0;foreach($ch in $value.ToCharArray()){$weighted+=$(if([int]$ch -gt 255){2}else{1})}
                $height=[Math]::Min(409,[Math]::Max($height,14*[Math]::Ceiling($weighted/[Math]::Max(8,($inputWidths[$c]-2)))))
            }
            [void]$xml.Append('<row r="'+$inputIndex+'" ht="'+$height+'" customHeight="1">')
            for($c=0;$c -lt 9;$c++){[void]$xml.Append((Text-Cell ($inputColumns[$c]+$inputIndex) (Get-Style $doc ($inputColumns[$c]+'2')) $values[$c]))}
            [void]$xml.Append('</row>');$inputIndex++
        }
        $inputLast=[Math]::Max(1,$inputIndex-1)
        Set-SheetRows $doc $xml.ToString() ('A1:I'+$inputLast)
        $inputFilter=$doc.SelectSingleNode("//*[local-name()='autoFilter']")
        if(-not $inputFilter){$inputFilter=$doc.CreateElement('autoFilter',$doc.DocumentElement.NamespaceURI);[void]$doc.DocumentElement.InsertAfter($inputFilter,$doc.SelectSingleNode("//*[local-name()='sheetData']"))}
        $inputFilter.SetAttribute('ref',('A1:I'+$inputLast))
        Save-ZipXml 'xl/worksheets/sheet3.xml' $doc
        $doc=Read-ZipXml 'xl/worksheets/sheet4.xml'
        $detailHeaders=@('種別','資材名','比較基準','比較先','行・判定','基準の内容','比較先の内容','基準ファイル','比較先ファイル')
        $detailColumns=@('A','B','C','D','E','F','G','H','I')
        $detailProperties=@('Category','Name','Basis','Target','Position','Left','Right','LeftFile','RightFile')
        $detailWidths=@(14,32,16,16,36,58,58,22,22)
        $xml=New-Object Text.StringBuilder
        [void]$xml.Append('<row r="1" ht="28" customHeight="1">')
        for($c=0;$c -lt 9;$c++){[void]$xml.Append((Text-Cell ($detailColumns[$c]+'1') (Get-Style $doc ($detailColumns[$c]+'1')) $detailHeaders[$c]))}
        [void]$xml.Append('</row>');$detailIndex=2
        $links=New-Object 'Collections.Generic.List[object]'
        if(-not $Details.Count){$Details=@([pscustomobject]@{Category='';Name='差分はありません';Basis='';Target='';Position='';Left='';Right='';LeftFile='';RightFile=''})}
        foreach($detail in $Details){
            $height=28;$values=@()
            for($c=0;$c -lt 9;$c++){
                $value=[string]$detail.($detailProperties[$c])
                if($c -ge 7){
                    if($value){$links.Add([pscustomobject]@{Cell=($detailColumns[$c]+$detailIndex);Target=$value});$value='ファイルを開く'}elseif($detail.Category){$value='（なし）'}
                }
                $values+=$value;$lineCount=0
                foreach($line in $value.Split("`n")){
                    $weighted=0;foreach($ch in $line.ToCharArray()){$weighted+=$(if([int]$ch -gt 255){2}else{1})}
                    $lineCount+=[Math]::Max(1,[Math]::Ceiling($weighted/[Math]::Max(8,$detailWidths[$c]-2)))
                }
                $height=[Math]::Min(409,[Math]::Max($height,14*$lineCount+4))
            }
            [void]$xml.Append('<row r="'+$detailIndex+'" ht="'+$height+'" customHeight="1">')
            for($c=0;$c -lt 9;$c++){[void]$xml.Append((Text-Cell ($detailColumns[$c]+$detailIndex) (Get-Style $doc ($detailColumns[$c]+'2')) $values[$c]))}
            [void]$xml.Append('</row>');$detailIndex++
        }
        $detailLast=$detailIndex-1
        Set-SheetRows $doc $xml.ToString() ('A1:I'+$detailLast)
        $detailFilter=$doc.SelectSingleNode("//*[local-name()='autoFilter']")
        if(-not $detailFilter){$detailFilter=$doc.CreateElement('autoFilter',$doc.DocumentElement.NamespaceURI);[void]$doc.DocumentElement.InsertAfter($detailFilter,$doc.SelectSingleNode("//*[local-name()='sheetData']"))}
        $detailFilter.SetAttribute('ref',('A1:I'+$detailLast))
        foreach($oldLink in @($doc.SelectNodes("//*[local-name()='hyperlinks']"))){[void]$oldLink.ParentNode.RemoveChild($oldLink)}
        $relationships=New-Object Xml.XmlDocument
        $relationships.LoadXml('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>')
        if($links.Count){
            $hyperlinks=$doc.CreateElement('hyperlinks',$doc.DocumentElement.NamespaceURI);$linkIndex=1
            foreach($link in $links){
                $id='rDiff'+$linkIndex;$linkIndex++
                $node=$doc.CreateElement('hyperlink',$doc.DocumentElement.NamespaceURI);$node.SetAttribute('ref',$link.Cell)
                $attribute=$doc.CreateAttribute('r','id','http://schemas.openxmlformats.org/officeDocument/2006/relationships');$attribute.Value=$id;[void]$node.Attributes.Append($attribute);[void]$hyperlinks.AppendChild($node)
                $relationship=$relationships.CreateElement('Relationship',$relationships.DocumentElement.NamespaceURI)
                $relationship.SetAttribute('Id',$id);$relationship.SetAttribute('Type','http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink')
                $relationship.SetAttribute('Target',(@($link.Target.Split('/')|ForEach-Object{[Uri]::EscapeDataString($_)}) -join '/'));$relationship.SetAttribute('TargetMode','External');[void]$relationships.DocumentElement.AppendChild($relationship)
            }
            $following=$doc.DocumentElement.SelectSingleNode("*[local-name()='printOptions' or local-name()='pageMargins' or local-name()='pageSetup' or local-name()='headerFooter' or local-name()='rowBreaks' or local-name()='colBreaks' or local-name()='drawing' or local-name()='extLst']")
            if($following){[void]$doc.DocumentElement.InsertBefore($hyperlinks,$following)}else{[void]$doc.DocumentElement.AppendChild($hyperlinks)}
        }
        Save-ZipXml 'xl/worksheets/sheet4.xml' $doc
        Save-ZipXml 'xl/worksheets/_rels/sheet4.xml.rels' $relationships

        if ($zip.GetEntry('xl/sharedStrings.xml')) {
            $empty=New-Object Xml.XmlDocument
            $empty.LoadXml('<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="0" uniqueCount="0"/>')
            Save-ZipXml 'xl/sharedStrings.xml' $empty
        }
        $book=Read-ZipXml 'xl/workbook.xml'
        foreach ($defined in $book.SelectNodes("//*[local-name()='definedName' and @name='_xlnm.Print_Area']")) {
            if ($defined.GetAttribute('localSheetId') -eq '0') { $defined.InnerText="'比較結果'!" + '$A$1:$'+$lastColumn+'$' + $last }
            if ($defined.GetAttribute('localSheetId') -eq '1') { $defined.InnerText="'タイムスタンプ'!" + '$A$1:$B$' + $timestampLast }
            if ($defined.GetAttribute('localSheetId') -eq '2') { $defined.InnerText="'インプット情報'!" + '$A$1:$I$' + $inputLast }
            if ($defined.GetAttribute('localSheetId') -eq '3') { $defined.InnerText="'差分詳細'!" + '$A$1:$I$' + $detailLast }
        }
        Save-ZipXml 'xl/workbook.xml' $book
    } finally { $zip.Dispose() }
    Move-Item -LiteralPath ($output+'.partial') -Destination $output -Force
}
