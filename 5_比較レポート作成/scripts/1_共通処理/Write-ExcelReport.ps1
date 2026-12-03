function Write-ExcelReport([string]$Path, [object[]]$Rows, [object[]]$Timestamps, [object[]]$Environments, [object[]]$Inputs) {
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
        $zip.GetEntry($Name).Delete()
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
        $headers=@('種別','資材名','Git正本のハッシュ')+@($Environments | ForEach-Object { $_.DisplayName+'のハッシュ' })
        $columnCount=$headers.Count
        $letters=@(1..$columnCount | ForEach-Object { Get-ColumnLetter $_ })
        $lastColumn=$letters[-1]
        $styles=@{}; $headerStyles=@{}
        for ($i=0; $i -lt $columnCount; $i++) { $c=$letters[$i]; $templateColumn=if ($i -lt 3) { $c } else { 'D' }; $styles[$c]=Get-Style $doc ($templateColumn+'2'); $headerStyles[$c]=Get-Style $doc ($templateColumn+'1') }
        $cols=$doc.SelectSingleNode("//*[local-name()='cols']")
        if ($cols) {
            $hashColumn=$cols.SelectSingleNode("*[local-name()='col' and number(@min)<=3 and number(@max)>=3]")
            if ($hashColumn) {
                $width=$hashColumn.GetAttribute('width')
                $labelWidth=$cols.SelectSingleNode("*[local-name()='col' and number(@min)<=2 and number(@max)>=2]").GetAttribute('width')
                $newCols=New-Object Xml.XmlDocument
                $newCols.LoadXml('<cols xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><col min="1" max="1" width="'+$cols.FirstChild.GetAttribute('width')+'" customWidth="1"/><col min="2" max="2" width="'+$labelWidth+'" customWidth="1"/><col min="3" max="'+$columnCount+'" width="'+$width+'" customWidth="1"/></cols>')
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
            for ($i=0; $i -lt $columnCount; $i++) { [void]$xml.Append((Text-Cell ($letters[$i]+$rowIndex) $styles[$letters[$i]] ([string]$values[$i]))) }
            [void]$xml.Append('</row>'); $rowIndex++
        }
        $last=[Math]::Max(1,$rowIndex-1)
        Set-SheetRows $doc $xml.ToString() ('A1:'+$lastColumn+$last)
        $sourceRange='$C2:$'+$lastColumn+'2'
        $sourceCount='COUNTA('+$sourceRange+')-COUNTIF('+$sourceRange+',"未収集")-COUNTIF('+$sourceRange+',"（点検対象外）")'
        $reference='$'+$lastColumn+'2'
        for ($i=$columnCount-2; $i -ge 2; $i--) { $cell='$'+$letters[$i]+'2'; $reference='IF(AND('+$cell+'<>"未収集",'+$cell+'<>"（点検対象外）"),'+$cell+','+$reference+')' }
        $formulas=@(('OR(D2="（点検対象外）",D2="未収集",'+$sourceCount+'<2)'),('AND(D2<>"（点検対象外）",D2<>"未収集",'+$sourceCount+'>=2,EXACT(D2,'+$reference+'))'),('AND(D2<>"（点検対象外）",D2<>"未収集",'+$sourceCount+'>=2,NOT(EXACT(D2,'+$reference+')))'))
        foreach ($cf in $doc.SelectNodes("//*[local-name()='conditionalFormatting']")) {
            $cf.SetAttribute('sqref',('D2:'+$lastColumn+[Math]::Max(2,$last)))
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
        }
        Save-ZipXml 'xl/workbook.xml' $book
    } finally { $zip.Dispose() }
    Move-Item -LiteralPath ($output+'.partial') -Destination $output -Force
}
