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
