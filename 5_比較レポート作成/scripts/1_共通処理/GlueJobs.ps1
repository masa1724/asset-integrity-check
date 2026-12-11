if($PSVersionTable.PSEdition -eq 'Desktop'){Add-Type -AssemblyName System.Runtime.Serialization}

function Convert-GlueJobJson([Xml.XmlElement]$Node) {
    switch($Node.GetAttribute('type')){
        'object' {
            $properties=[Collections.Generic.SortedDictionary[string,Xml.XmlElement]]::new([StringComparer]::Ordinal)
            foreach($child in $Node.psbase.ChildNodes){
                $key=if($child.HasAttribute('item')){$child.GetAttribute('item')}else{$child.psbase.LocalName}
                $properties.Add($key,$child)
            }
            $pairs=foreach($key in $properties.Keys){
                (ConvertTo-Json -InputObject $key -Compress)+':'+(Convert-GlueJobJson $properties[$key])
            }
            return '{'+($pairs -join ',')+'}'
        }
        'array' {
            $items=foreach($child in $Node.psbase.ChildNodes){Convert-GlueJobJson $child}
            return '['+($items -join ',')+']'
        }
        'string' {return (ConvertTo-Json -InputObject $Node.psbase.InnerText -Compress)}
        'null' {return 'null'}
        'boolean' {return $Node.psbase.InnerText}
        'number' {return $Node.psbase.InnerText}
        default {throw 'Glueジョブ定義のJSON形式が無効です。'}
    }
}

function Get-GlueJobDate([Xml.XmlElement]$Node) {
    if(-not $Node){return}
    $culture=[Globalization.CultureInfo]::InvariantCulture
    $time=[DateTimeOffset]::MinValue
    if($Node.GetAttribute('type') -eq 'number'){
        $seconds=0.0
        if([double]::TryParse($Node.psbase.InnerText,[Globalization.NumberStyles]::Float,$culture,[ref]$seconds) -and
           $seconds -ge -62135596800 -and $seconds -lt 253402268399){
            $time=[DateTimeOffset]::FromUnixTimeMilliseconds([long]($seconds*1000))
        }
    }elseif($Node.GetAttribute('type') -eq 'string'){
        [void][DateTimeOffset]::TryParse($Node.psbase.InnerText,$culture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$time)
    }
    if($time -ne [DateTimeOffset]::MinValue){return $time.UtcDateTime.AddHours(9).ToString('yyyy-MM-dd HH:mm:ss',$culture)}
}

function Read-GlueJobDefinition([byte[]]$Bytes,[string]$JobName,[string]$ComparisonName) {
    try {
        $quota=[Xml.XmlDictionaryReaderQuotas]::new()
        $quota.MaxDepth=256
        $quota.MaxStringContentLength=$Bytes.Length
        $quota.MaxArrayLength=[Math]::Max(4096,$Bytes.Length)
        $reader=[Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader($Bytes,$quota)
        try{$document=[Xml.XmlDocument]::new();$document.Load($reader)}finally{$reader.Dispose()}
        if($document.DocumentElement.psbase.ChildNodes.Count -eq 1 -and
           $document.SelectSingleNode('/root[@type="object"]/DefinitionUnavailable[@type="boolean" and text()="true"]')){
            return [pscustomobject]@{Error='ジョブ定義を取得できませんでした。'}
        }
        $jobs=$document.SelectNodes('/root[@type="object"]/Job[@type="object"]')
        if($jobs.Count -ne 1){throw 'Job オブジェクトがありません。'}
        $job=$jobs[0]
        $names=$job.SelectNodes('./Name[@type="string"]')
        if($names.Count -ne 1 -or $names[0].psbase.InnerText -cne $JobName){throw 'ジョブ名が一覧と一致しません。'}
        $names[0].psbase.InnerText=$ComparisonName
        $created=Get-GlueJobDate $job.SelectSingleNode('./CreatedOn')
        $modified=Get-GlueJobDate $job.SelectSingleNode('./LastModifiedOn')
        foreach($field in $job.SelectNodes('./CreatedOn | ./LastModifiedOn')){[void]$job.RemoveChild($field)}
        $json=Convert-GlueJobJson $job
        return [pscustomobject]@{
            Json=$json;Hash=(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($json)))
            Created=$created;Modified=$modified;Error=''
        }
    }catch{return [pscustomobject]@{Error='ジョブ定義のJSONを読み取れませんでした。'}}
}
