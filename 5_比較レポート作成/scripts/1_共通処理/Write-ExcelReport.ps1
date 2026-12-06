function Write-ExcelReport([string]$Path,[object[]]$Rows,[object[]]$Environments,$Inputs,$Links,$AssetTimestamps,[DateTime]$CreatedJst=[DateTime]::UtcNow.AddHours(9)) {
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
    function Read-WorkbookPart([string]$Entry) {
        $reader=New-Object IO.StreamReader ($zip.GetEntry($Entry).Open())
        try{return $reader.ReadToEnd()}finally{$reader.Dispose()}
    }
    function Read-TemplateStyles {
        [xml]$sheet=Read-WorkbookPart 'xl/worksheets/sheet1.xml'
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
    function Add-ReportMacro([string]$Project) {
        [xml]$types=Read-WorkbookPart '[Content_Types].xml'
        $workbookType=$types.CreateElement('Override',$types.DocumentElement.NamespaceURI)
        $workbookType.SetAttribute('PartName','/xl/workbook.xml')
        $workbookType.SetAttribute('ContentType','application/vnd.ms-excel.sheet.macroEnabled.main+xml')
        [void]$types.DocumentElement.AppendChild($workbookType)
        $projectType=$types.CreateElement('Override',$types.DocumentElement.NamespaceURI)
        $projectType.SetAttribute('PartName','/xl/vbaProject.bin')
        $projectType.SetAttribute('ContentType','application/vnd.ms-office.vbaProject')
        [void]$types.DocumentElement.AppendChild($projectType)
        Save-WorkbookPart '[Content_Types].xml' $types.OuterXml

        [xml]$relations=Read-WorkbookPart 'xl/_rels/workbook.xml.rels'
        $projectRelation=$relations.CreateElement('Relationship',$relations.DocumentElement.NamespaceURI)
        $projectRelation.SetAttribute('Id','RVbaProject')
        $projectRelation.SetAttribute('Type','http://schemas.microsoft.com/office/2006/relationships/vbaProject')
        $projectRelation.SetAttribute('Target','vbaProject.bin')
        [void]$relations.DocumentElement.AppendChild($projectRelation)
        Save-WorkbookPart 'xl/_rels/workbook.xml.rels' $relations.OuterXml

        [xml]$workbook=Read-WorkbookPart 'xl/workbook.xml'
        $properties=$workbook.DocumentElement.SelectSingleNode("*[local-name()='workbookPr']")
        if(-not $properties){
            $properties=$workbook.CreateElement('workbookPr',$ns)
            $next=$workbook.DocumentElement.SelectSingleNode("*[not(local-name()='fileVersion' or local-name()='fileSharing')]")
            [void]$workbook.DocumentElement.InsertBefore($properties,$next)
        }
        $properties.SetAttribute('codeName','ThisWorkbook')
        Save-WorkbookPart 'xl/workbook.xml' $workbook.OuterXml
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$Project,'xl/vbaProject.bin')
    }
    function Save-Worksheet([int]$Number,$Rows,[int[]]$Widths,[string]$Pane,[string]$Extras,[int]$VisibleColumns=$Widths.Count) {
        $hasOutline=$VisibleColumns -lt $Widths.Count
        $columns=@(for($i=0;$i -lt $Widths.Count;$i++){
            $n=$i+1
            $outline=if($n -gt $VisibleColumns){' hidden="1" outlineLevel="1"'}elseif($hasOutline -and $n -eq $VisibleColumns){' collapsed="1"'}
            '<col min="'+$n+'" max="'+$n+'" width="'+$Widths[$i]+'" customWidth="1"'+$outline+'/>'
        }) -join ''
        $outlineProperties=if($hasOutline){'<outlinePr summaryRight="0" showOutlineSymbols="1"/>'}
        $sheetProperties='<sheetPr codeName="Sheet'+$Number+'">'+$outlineProperties+'</sheetPr>'
        $formatOutline=if($hasOutline){' outlineLevelCol="1"'}
        $last=(Get-ColumnLetter $Widths.Count)+$Rows.Count
        $markup='<worksheet xmlns="'+$ns+'" xmlns:r="'+$relationshipNs+'">'+$sheetProperties+'<dimension ref="A1:'+$last+'"/><sheetViews><sheetView showGridLines="0" workbookViewId="0">'+$Pane+'</sheetView></sheetViews><sheetFormatPr defaultRowHeight="15"'+$formatOutline+'/><cols>'+$columns+'</cols><sheetData>'+($Rows -join '')+'</sheetData>'+$Extras+'<pageMargins left="0.25" right="0.25" top="0.25" bottom="0.25" header="0" footer="0"/><pageSetup orientation="landscape"/></worksheet>'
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
                if($i -in $DateColumns){$value=if($value){ConvertTo-ReportJst $value}else{'—'};if($value -is [DateTime]){$style=$styles.Date}}
                if(-not $value){$value='—'}
                if($value -in @('—','設定なし','未収集')){$style=$styles.Muted}
                if($value -isnot [DateTime]){$height=[Math]::Max($height,14*(Get-TextLines $value $inputWidths[$i])+4)}
                New-Cell ((Get-ColumnLetter ($i+1))+$index) $style $value
            })
            $SheetRows.Add((New-Row $index ([Math]::Min($height,409)) $cells))
        }
    }

    function Add-GuideNotes($Rows,$Merges,[string]$Title,[object[]]$Notes,[int]$Width) {
        $index=$Rows.Count+1
        $Merges.Add('<mergeCell ref="A'+$index+':E'+$index+'"/>')
        $Rows.Add((New-Row $index 19 (New-Cell "A$index" $styles.Section $Title)))
        foreach($note in $Notes){
            $index=$Rows.Count+1
            $Merges.Add('<mergeCell ref="B'+$index+':E'+$index+'"/>')
            $Rows.Add((New-Row $index (14*(Get-TextLines $note.Text $Width)+4) @(
                (New-Cell "A$index" $note.Style $note.Label),
                (New-Cell "B$index" $styles.Text $note.Text)
            )))
        }
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $template=Join-Path $PSScriptRoot '../2_Excelひな形/ReportTemplate.xlsx'
    $macroProject=Join-Path $PSScriptRoot '../2_Excelひな形/vbaProject.bin'
    $output=[IO.Path]::GetFullPath($Path)
    $partial=$output+'.partial'
    Copy-Item -LiteralPath $template -Destination $partial -Force
    try{
        $zip=[IO.Compression.ZipFile]::Open($partial,[IO.Compression.ZipArchiveMode]::Update)
        try{
            $styles=Read-TemplateStyles
            Add-ReportMacro $macroProject
            $legendTitle='判定・状態の見方'
            $reportRows=New-Object 'Collections.Generic.List[string]'
            $reportRows.Add((New-Row 1 14 @()))
            $reportRows.Add((New-Row 2 24 (New-Cell 'A2' $styles.Title '資材の比較結果')))
            $reportRows.Add((New-Row 3 18 (New-Cell 'A3' $styles.Text '「判定」で結果を、「比較状況」で比較対象や比較不可の理由を確認します。差分は環境欄の「差分を開く」から確認できます。')))
            $reportRows.Add((New-Row 4 32 (New-Cell 'A4' $styles.Muted ('ハッシュは先頭12桁を表示します。全64桁は表の右端の「＋」で展開できます。'+"`n"+'diff.html はExcelと同じ場所に置いてください。「差分を開く」にはマクロの実行許可が必要です。'))))
            $diffCount=@($Rows|Where-Object{$_.Status -eq '不一致'}).Count
            $unavailableCount=@($Rows|Where-Object{$_.Status -eq '比較不可'}).Count
            $matchCount=@($Rows|Where-Object{$_.Status -eq '一致'}).Count
            $reportRows.Add((New-Row 5 20 @(
                (New-Cell 'A5' $styles.Muted "全$($Rows.Count)件（一致$($matchCount)件／不一致$($diffCount)件／比較不可$($unavailableCount)件）"),
                (New-Cell 'E5' $styles.Section ($legendTitle+'を開く'))
            )))

            $reportWidths=@(11,28,12,28)
            $merges=New-Object 'Collections.Generic.List[string]'
            foreach($range in @('A2:D2','A3:H3','A4:H4','A5:D5','E5:G5')){
                $merges.Add('<mergeCell ref="'+$range+'"/>')
            }
            $groups=New-Object 'Collections.Generic.List[string]'
            $headers=New-Object 'Collections.Generic.List[string]'
            $headers.Add((New-Cell 'A7' $styles.Header '区分'))
            $headers.Add((New-Cell 'B7' $styles.Header '資材名'))
            $headers.Add((New-Cell 'C7' $styles.Header '判定'))
            $headers.Add((New-Cell 'D7' $styles.Header '比較状況'))
            for($i=0;$i -lt $Environments.Count;$i++){
                $hashColumn=Get-ColumnLetter (5+2*$i);$dateColumn=Get-ColumnLetter (6+2*$i)
                $groups.Add((New-Cell ($hashColumn+'6') $styles.Group $Environments[$i].Name))
                $groups.Add((New-Cell ($dateColumn+'6') $styles.Group ''))
                $merges.Add('<mergeCell ref="'+$hashColumn+'6:'+$dateColumn+'6"/>')
                $headers.Add((New-Cell ($hashColumn+'7') $styles.Header 'ハッシュ・状態'))
                $headers.Add((New-Cell ($dateColumn+'7') $styles.Header '資材日時'))
                $reportWidths+=@(17,17)
            }
            $visibleColumns=$reportWidths.Count
            for($i=0;$i -lt $Environments.Count;$i++){
                $fullHashColumn=Get-ColumnLetter ($visibleColumns+1+$i)
                $groups.Add((New-Cell ($fullHashColumn+'6') $styles.Group $(if($i -eq 0){'SHA-256（全64桁）'})))
                $headers.Add((New-Cell ($fullHashColumn+'7') $styles.Header $Environments[$i].Name))
                $reportWidths+=72
            }
            $reportRows.Add((New-Row 6 20 $groups.ToArray()))
            $reportRows.Add((New-Row 7 22 $headers.ToArray()))
            $linkNodes=New-Object 'Collections.Generic.List[string]'
            $display=@{'（点検対象外）'='対象外';'（なし）'='なし';'（あり）'='あり';'（比較元なし）'='比較元なし'}
            $decisionStyles=@{'一致'=$styles.Match;'不一致'=$styles.Mismatch;'比較不可'=$styles.Unavailable}
            $rowNumber=0;$rowProgress=@{}
            foreach($row in $Rows){
                $rowNumber++
                Write-TaskProgress 'Excel出力' '比較結果の行を書き出しています' $rowNumber $Rows.Count -Throttle $rowProgress
                $index=$reportRows.Count+1
                $cells=New-Object 'Collections.Generic.List[string]'
                $fullHashes=New-Object 'Collections.Generic.List[string]'
                $name=$row.Name
                $comparisonDetail=$row.Reason
                if(-not $comparisonDetail -and $row.Participants.Count){
                    $comparisonDetail=($row.Participants -join '・')+'で比較'
                }
                $cells.Add((New-Cell "A$index" $styles.Text $row.Category))
                $cells.Add((New-Cell "B$index" $styles.Text $name))
                $cells.Add((New-Cell "C$index" $decisionStyles[$row.Status] $row.Status))
                $cells.Add((New-Cell "D$index" $styles.Text $comparisonDetail))
                $height=[Math]::Max((Get-TextLines $name $reportWidths[1]),(Get-TextLines $comparisonDetail $reportWidths[3]))
                $assetTime=$AssetTimestamps[$row.Key]
                for($i=0;$i -lt $Environments.Count;$i++){
                    $environment=$Environments[$i].Name
                    $hash=[string]$(if($environment -eq 'LOCAL'){$row.Reference}else{$row.EnvironmentHashes[$environment]})
                    $value=if($display.ContainsKey($hash)){$display[$hash]}else{$hash}
                    $style=$styles.Text
                    if($hash -in @('（点検対象外）','（比較元なし）','未収集')){$style=$styles.Excluded}
                    elseif($row.Status -eq '不一致' -and $hash -cne $row.BasisHash){$style=$styles.Mismatch}
                    if($environment -ceq 'LOCAL' -and $row.PSObject.Properties['ExpectedMarker']){
                        $value='あり（設定）'
                    }elseif($hash -match '^[0-9A-F]{64}$'){
                        $value=$hash.Substring(0,12)
                        $fullHashColumn=Get-ColumnLetter ($visibleColumns+1+$i)
                        $fullHashes.Add((New-Cell ($fullHashColumn+$index) $styles.Text $hash))
                    }
                    $cell=(Get-ColumnLetter (5+2*$i))+$index
                    $anchor=$null
                    if($Links.TryGetValue(($row.Key+'|'+$environment),[ref]$anchor)){
                        $self=Get-WorksheetText ("'比較結果'!"+$cell)
                        $tip=Get-WorksheetText ('差分をブラウザーで開く ['+$anchor+']')
                        $linkNodes.Add('<hyperlink ref="'+$cell+'" location="'+$self+'" tooltip="'+$tip+'"/>')
                        $value+="`n差分を開く";$style=$styles.Link
                    }
                    $height=[Math]::Max($height,(Get-TextLines $value ($reportWidths[4]+2)))
                    $cells.Add((New-Cell $cell $style $value))
                    $date=if($assetTime){$assetTime[$i]}else{$null}
                    $dateStyle=if($date -is [DateTime]){$styles.Date}else{$styles.Muted}
                    if($date -in @('（点検対象外）','（なし）','（比較元なし）') -or -not $date){$date='—'}
                    $cells.Add((New-Cell ((Get-ColumnLetter (6+2*$i))+$index) $dateStyle $date))
                }
                $reportRows.Add((New-Row $index ([Math]::Min(409,14*$height+6)) ($cells.ToArray()+$fullHashes.ToArray())))
            }
            $inputWidths=@(20,25,20,44,26)
            for($i=$inputWidths.Count;$i -lt $Inputs.RootHeaders.Count;$i++){$inputWidths+=26}
            $inputRows=New-Object 'Collections.Generic.List[string]'
            $inputRows.Add((New-Row 1 14 @()))
            $inputRows.Add((New-Row 2 24 (New-Cell 'A2' $styles.Title '比較に使ったデータ')))
            $inputRows.Add((New-Row 3 14 @()))
            $inputRows.Add((New-Row 4 8 @()))
            $inputRows.Add((New-Row 5 18 @((New-Cell 'A5' $styles.Text 'Excelの作成日時（JST）'),(New-Cell 'B5' $styles.Date $CreatedJst))))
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
            if($Inputs.Contains('AliasRows') -and $Inputs.AliasRows.Count){
                $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
                Add-InputTable $inputRows '照合名に読み替えたファイル' @('区分','比較ID','環境','実際の相対パス','照合に使う相対パス') $Inputs.AliasRows @()
            }
            $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
            $legendRow=$inputRows.Count+1
            $legendMerges=New-Object 'Collections.Generic.List[string]'
            $legendMerges.Add('<mergeCell ref="A'+$legendRow+':C'+$legendRow+'"/>')
            $legendMerges.Add('<mergeCell ref="D'+$legendRow+':E'+$legendRow+'"/>')
            $inputRows.Add((New-Row $legendRow 19 @(
                (New-Cell "A$legendRow" $styles.Section $legendTitle),
                (New-Cell "D$legendRow" $styles.Section '比較結果へ戻る')
            )))
            $introRow=$inputRows.Count+1
            $legendMerges.Add('<mergeCell ref="A'+$introRow+':E'+$introRow+'"/>')
            $inputRows.Add((New-Row $introRow 22 (New-Cell "A$introRow" $styles.Text 'LOCALは、Gitの配布予定や、GitのSQLを反映した比較用データベースを表します。')))
            $noteWidth=($inputWidths[1..4] | Measure-Object -Sum).Sum
            Add-GuideNotes $inputRows $legendMerges '判定欄の見方' @(
                @{Label='一致（緑）';Style=$styles.Match;Text='比較できた範囲で、資材の内容や有無が一致しています。'}
                @{Label='不一致（赤）';Style=$styles.Mismatch;Text='比較できた範囲で、資材の内容や有無が異なります。色が付いた環境の欄にある「差分を開く」で詳しく確認できます。'}
                @{Label='比較不可（黄）';Style=$styles.Unavailable;Text='比較できる収集元が2つ未満か、対象のJAR・ZIPがどの収集元にもありません。各行の理由は「比較状況」欄に表示します。'}
            ) $noteWidth
            $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
            $headerRow=$inputRows.Count+1
            $legendMerges.Add('<mergeCell ref="C'+$headerRow+':E'+$headerRow+'"/>')
            $inputRows.Add((New-Row $headerRow 22 @(
                (New-Cell "A$headerRow" $styles.Header 'ハッシュ・状態'),
                (New-Cell "B$headerRow" $styles.Header '比較に使うか'),
                (New-Cell "C$headerRow" $styles.Header '表示の意味')
            )))
            $legend=@(
                @{Label='対象外';Style=$styles.Excluded;Use='使わない';Text=('この環境の点検範囲に入らないため、欄をグレーで表示します。'+"`n"+'例えば、収集場所を設定していないファイルや、直下だけを点検する場合のサブフォルダ内のファイルです。')}
                @{Label='未収集';Style=$styles.Excluded;Use='使わない';Text=('この環境の収集結果がないか、確認したい情報が入っていません。'+"`n"+'例えば、比較用データベースの定義や登録データ、フォルダの有無を確認できていない場合です。')}
                @{Label='比較元なし';Style=$styles.Excluded;Use='LOCAL欄は使わない';Text='このJAR・ZIPは収集済みの環境同士で照合します。Gitの比較元を省く設定の場合に、LOCAL欄に表示します。'}
                @{Label='なし';Style=$styles.Text;Use='使う';Text='収集した範囲やGitの配布予定に、その資材がありません。その資材がある収集元と比べると不一致になります。'}
                @{Label='あり';Style=$styles.Text;Use='使う';Text='環境の欄では、そのフォルダが収集先にあることを示します。LOCAL欄では、Gitの配布予定にそのフォルダが含まれています。'}
                @{Label='あり（設定）';Style=$styles.Text;Use='使う';Text='LOCALの設定で存在を期待しているS3マーカーです。'}
                @{Label='ハッシュ値';Style=$styles.Text;Use='使う';Text=('ファイルの中身やデータベースの定義・登録データから計算したSHA-256です。一覧には先頭12桁を表示します。'+"`n"+'判定は全64桁で行います。全64桁は「比較結果」の右端の「＋」で展開できます。')}
            )
            $descriptionWidth=($inputWidths[2..4] | Measure-Object -Sum).Sum
            foreach($entry in $legend){
                $index=$inputRows.Count+1
                $useStyle=if($entry.Use -ceq '使う'){$styles.Section}else{$entry.Style}
                $legendMerges.Add('<mergeCell ref="C'+$index+':E'+$index+'"/>')
                $inputRows.Add((New-Row $index (14*(Get-TextLines $entry.Text $descriptionWidth)+4) @(
                    (New-Cell "A$index" $entry.Style $entry.Label),
                    (New-Cell "B$index" $useStyle $entry.Use),
                    (New-Cell "C$index" $styles.Text $entry.Text)
                )))
            }
            $inputRows.Add((New-Row ($inputRows.Count+1) 8 @()))
            Add-GuideNotes $inputRows $legendMerges '列名と資材名の見方' @(
                @{Label='基準';Style=$styles.Text;Text='色分けや差分表示で、各環境と照合する欄です。LOCALを比較に使う行ではLOCALが基準です。それ以外は、比較に使える収集済み環境のうちExcelで最も左の環境が基準です。'}
                @{Label='資材日時';Style=$styles.Text;Text=('FILE・S3は資材の最終更新日時（JST）です。DB(DDL)のテーブルは作成日時（各SQL Serverの時刻）です。'+"`n"+'比較判定には資材の内容や有無を使います。')}
                @{Label='収集日時';Style=$styles.Text;Text='各環境から点検用データを取得した日時（JST）です。このシートの「各環境の収集データ」で確認できます。'}
                @{Label='未取得';Style=$styles.Muted;Text='照合に使う資材の情報はあります。資材日時の記録がありません。'}
                @{Label='—';Style=$styles.Muted;Text='日時を表示しない欄です。例えば、フォルダ、DB(DML)、JAR・ZIP内部のファイル、対象外の環境などです。'}
                @{Label='!/';Style=$styles.Text;Text='アーカイブ名と中のファイル名を区切る記号です。release.zip!/added.txt は、release.zip の中の added.txt を表します。'}
                @{Label='（IT1）など';Style=$styles.Text;Text='その行で比較する環境です。環境ごとに配布するファイルや配置先が違う場合などに、資材を環境別の行で表示します。'}
                @{Label='table:・sequence:';Style=$styles.Text;Text='DB(DDL)の table: はテーブル定義、sequence: はシーケンス定義です。DB(DML)のテーブル名は登録データを表します。'}
                @{Label='JAR・ZIP本体と内部';Style=$styles.Text;Text='内部ファイルがすべて一致していても、タイムスタンプや圧縮情報の違いで本体は不一致になることがあります。'}
                @{Label='差分を開く';Style=$styles.Text;Text='マクロの実行が許可されていると、同じ場所にある diff.html の該当箇所がMicrosoft Edgeで開きます。HTMLの一覧からも資材名と比較先環境で探せます。'}
            ) $noteWidth
            $returnLocation=Get-WorksheetText "'比較結果'!A1"
            $inputExtras='<mergeCells count="'+$legendMerges.Count+'">'+($legendMerges -join '')+'</mergeCells><hyperlinks><hyperlink ref="D'+$legendRow+'" location="'+$returnLocation+'"/></hyperlinks>'
            Save-Worksheet 2 $inputRows $inputWidths '' $inputExtras

            $legendLocation=Get-WorksheetText ("'比較に使ったデータ'!A"+$legendRow)
            $linkNodes.Insert(0,('<hyperlink ref="E5" location="'+$legendLocation+'"/>'))
            $filter='A7:'+(Get-ColumnLetter $reportWidths.Count)+$reportRows.Count
            $extras='<autoFilter ref="'+$filter+'"/><mergeCells count="'+$merges.Count+'">'+($merges -join '')+'</mergeCells><hyperlinks>'+($linkNodes -join '')+'</hyperlinks>'
            Save-Worksheet 1 $reportRows $reportWidths '<pane xSplit="4" ySplit="7" topLeftCell="E8" activePane="bottomRight" state="frozen"/><selection pane="bottomRight" activeCell="E8" sqref="E8"/>' $extras $visibleColumns
        }finally{$zip.Dispose()}
        Move-Item -LiteralPath $partial -Destination $output -Force
    }finally{
        if(Test-Path -LiteralPath $partial){Remove-Item -LiteralPath $partial -Force}
    }
}
