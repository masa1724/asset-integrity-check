function New-DbRecord([string]$Kind,[string]$Name,[string]$Text) {
    $key=Get-HexKey $Name; $bytes=[Text.Encoding]::Unicode.GetBytes($Text); $hash=Get-BytesSha $bytes
    return @("$Kind|$key|$hash")+@(Get-BodyRecords $Kind $key $hash $bytes)
}
function New-DataFixture([int]$Count=2,[string]$Value='ORIGINAL_VALUE') {
    $name='[dbo].[CodeMaster]'
    $metadata='{"hasCompleteKey":false,"columns":[{"alias":"c1","name":"Code","keyOrdinal":0},{"alias":"c2","name":"Name","keyOrdinal":0},{"alias":"c3","name":"Amount","keyOrdinal":0}]}'
    $records=@(New-DbRecord L $name $metadata)+@(New-DbRecord T $name ([string]$Count))
    $row='{"c1":1,"c2":'+($Value | ConvertTo-Json -Compress)+',"c3":12345678901234567890.123456789}'
    for ($i=0; $i -lt $Count; $i++) { $records+=@(New-DbRecord M $name $row) }
    return $records
}
function Replace-FileRecord([string[]]$Records,[string]$Kind,[string]$Name,[byte[]]$Bytes) {
    $key=Get-HexKey $Name
    $keep=@($Records | Where-Object { -not $_.StartsWith($Kind+'|'+$key+'|') -and -not $_.StartsWith('B|'+$Kind+'|'+$key+'|') })
    $hash=Get-BytesSha $Bytes
    return $keep+@("$Kind|$key|$hash")+@(Get-BodyRecords $Kind $key $hash $Bytes)
}
function Read-XlsxXml([string]$Path,[string]$Entry) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=[IO.Compression.ZipFile]::OpenRead($Path)
    try { $reader=New-Object IO.StreamReader ($zip.GetEntry($Entry).Open()); try { $doc=New-Object Xml.XmlDocument; $doc.LoadXml($reader.ReadToEnd()); return ,$doc } finally { $reader.Dispose() } } finally { $zip.Dispose() }
}
function Get-TestComparisonReport([string]$OutputDirectory) {
    foreach($run in Get-ChildItem -LiteralPath $OutputDirectory -Directory | Sort-Object CreationTimeUtc -Descending){
        if($run.Name -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}(-[0-9]+)?$'){continue}
        $path=Join-Path $run.FullName 'comparison.xlsx'
        if(Test-Path -LiteralPath $path -PathType Leaf){return $path}
    }
}
function Get-ReportRows([string]$Path) {
    $doc=Read-XlsxXml $Path 'xl/worksheets/sheet1.xml'
    foreach ($row in $doc.SelectNodes("//*[local-name()='row']")) {
        $values=@{}
        foreach ($cell in $row.SelectNodes("*[local-name()='c']")) {
            $column=$cell.GetAttribute('r') -replace '[0-9]',''
            $values[$column]=$cell.InnerText
        }
        [pscustomobject]@{Index=[int]$row.GetAttribute('r');A=$values['A'];B=$values['B'];C=$values['C'];D=$values['D'];E=$values['E'];F=$values['F']}
    }
}

function Get-ReportDifferenceLinks([string]$Path) {
    $sheet=Read-XlsxXml $Path 'xl/worksheets/sheet4.xml'
    $relationships=Read-XlsxXml $Path 'xl/worksheets/_rels/sheet4.xml.rels'
    $cells=@{}
    foreach($cell in $sheet.SelectNodes("//*[local-name()='c']")){$cells[$cell.GetAttribute('r')]=$cell.InnerText}
    $targets=@{}
    foreach($relationship in $relationships.DocumentElement.ChildNodes){$targets[$relationship.GetAttribute('Id')]=$relationship}
    $directory=Split-Path $Path -Parent
    foreach($link in $sheet.SelectNodes("//*[local-name()='hyperlink']")){
        $cell=$link.GetAttribute('ref')
        $relationship=$targets[$link.GetAttribute('id','http://schemas.openxmlformats.org/officeDocument/2006/relationships')]
        if($cell -cnotmatch '^[HI][0-9]+$' -or $cells[$cell] -cne 'ファイルを開く' -or -not $relationship -or
           $relationship.GetAttribute('TargetMode') -cne 'External' -or -not $relationship.GetAttribute('Type').EndsWith('/hyperlink')){
            throw "Invalid difference hyperlink in $cell."
        }
        $file=[Uri]::UnescapeDataString($relationship.GetAttribute('Target'))
        if($file -cnotmatch '^diff/[A-Za-z][A-Za-z0-9_-]*/[^/\\:]+$' -or
           -not (Test-Path -LiteralPath (Join-Path $directory $file) -PathType Leaf)){
            throw "Difference hyperlink in $cell does not resolve to a relative reference file: $file"
        }
        $row=$cell.Substring(1)
        $environmentColumn=if($cell.StartsWith('H')){'C'}else{'D'}
        [pscustomobject]@{Category=$cells['A'+$row];Name=$cells['B'+$row];Environment=$cells[$environmentColumn+$row];File=$file}
    }
}

# Config serialization is used only to create test fixtures.
function Convert-ConfigLiteral($Value,[int]$Depth=0) {
    if($null -eq $Value){return '$null'}
    if($Value -is [bool]){return $(if($Value){'$true'}else{'$false'})}
    if($Value -is [Collections.IDictionary]){return '@{'+"`n"+(@(foreach($key in @($Value.Keys|Sort-Object)){(' '*($Depth+4))+"'"+([string]$key).Replace("'","''")+"' = "+(Convert-ConfigLiteral $Value[$key] ($Depth+4))}) -join "`n")+"`n"+(' '*$Depth)+'}'}
    if($Value -is [Array]){return '@('+(@(foreach($v in $Value){Convert-ConfigLiteral $v $Depth}) -join ', ')+')'}
    if($Value -is [int] -or $Value -is [long]){return [string]$Value}
    return "'"+([string]$Value).Replace("'","''")+"'"
}
function ConvertTo-EnvironmentConfigText([Collections.IDictionary]$Config) {
    $data=ConvertFrom-EnvironmentConfig $Config;$map=Get-ConfigKeyMap
    $sections=@(
        @{Prefix='Common_';Title='共通設定';Help=@('全機能で使用。環境IDはファイル名と一致。DB認証はここに一度だけ設定します。','SQL認証はCommon_DBUser / Common_DBPasswordを両方指定。統合認証は両方空文字。')},
        @{Prefix='Git_';Title='2_Git資材の取得';Help=@('Git_SourcesにURL・取得フォルダ・ブランチを指定。Commit未指定・空・HEADなら最新。')},
        @{Prefix='LocalDb_';Title='3_ローカルDB最新化';Help=@('SQL資材のGitルートと適用順。専用DBを削除・再作成しDDL→DMLの順に適用します。')},
        @{Prefix='Collect_';Title='4_環境情報の収集';Help=@('Collect_FileRoots / Collect_S3Rootsに起点があれば収集し、空なら点検対象外です。','Collect_FileRootsは比較IDごとのLinux絶対パス。Collect_S3Rootsはs3://bucket/prefix/（末尾/必須）。','Collect_SshHostは必須のSSH接続先。Collect_TeraTermPathはttermpro.exe。AWS認証は収集先のAWS CLI標準設定を使用します。')},
        @{Prefix='Compare_';Title='5_比較レポート作成';Help=@('Excelの環境名はCommon_EnvironmentId、列順はCompare_ReportOrderで指定します。','Compare_FileSets / Compare_S3Setsの比較IDで環境側の起点と対応付けます。')}
    )
    $lines=@('@{')
    foreach($section in $sections){
        $keys=@($map.Keys|Where-Object{$data.ContainsKey($_) -and $map[$_].StartsWith($section.Prefix)})
        if(-not $keys.Count){continue}
        $lines+='';$lines+='    # ===== '+$section.Title+'（'+$section.Prefix+'） ====='
        foreach($help in $section.Help){$lines+='    # '+$help}
        foreach($key in $keys){$lines+='    '+$map[$key]+' = '+(Convert-ConfigLiteral $data[$key] 4)}
    }
    $lines+='}';return ($lines -join "`n")+"`n"
}
