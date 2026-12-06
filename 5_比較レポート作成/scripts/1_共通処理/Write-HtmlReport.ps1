function Get-HtmlReportText($Value) {
    if($Value -is [DateTime]){$Value=$Value.ToString('yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)}
    return [Net.WebUtility]::HtmlEncode([string]$Value)
}

function Write-HtmlComparison($Writer,[object[]]$Rows,[object[]]$Environments,$EntriesByAsset,$AssetTimestamps) {
    $columnCount=$Environments.Count
    $minWidth=700+155*$columnCount
    $Writer.WriteLine('<table id="results" class="report-table result-table" style="min-width:'+ $minWidth +'px"><colgroup><col class="kind-col"/><col class="name-col"/><col class="decision-col"/><col class="status-col"/><col class="summary-col"/><col span="'+$columnCount+'" class="environment-col"/></colgroup>')
    $Writer.WriteLine('<thead><tr><th scope="col">区分</th><th scope="col">資材名</th><th scope="col">判定</th><th scope="col">比較状況</th><th scope="col">差分概要</th>')
    foreach($environment in $Environments){
        $label=if($environment.Name -ceq 'LOCAL'){'Git正本（LOCAL）'}else{$environment.Name}
        $Writer.WriteLine('<th scope="col" class="environment-title" data-environment="'+(Get-HtmlReportText $environment.Name)+'">'+(Get-HtmlReportText $label)+'<small>ハッシュ・状態 ／ 資材日時</small></th>')
    }
    $Writer.WriteLine('</tr></thead><tbody>')
    $display=@{'（点検対象外）'='対象外';'（なし）'='なし';'（あり）'='あり';'（比較元なし）'='比較元なし'}
    $verdictClasses=@{'一致'='match';'不一致'='different';'比較不可'='unavailable'}
    $rowNumber=0;$rowProgress=@{}
    foreach($row in $Rows){
        $rowNumber++
        Write-TaskProgress 'HTML出力' '比較結果の行を書き出しています' $rowNumber $Rows.Count -Throttle $rowProgress
        $category=Get-HtmlReportText $row.Category
        $name=Get-HtmlReportText $row.Name
        $verdict=Get-HtmlReportText $row.Status
        $comparisonDetail=$row.Reason
        if(-not $comparisonDetail -and $row.Participants.Count){$comparisonDetail=($row.Participants -join '・')+'で比較'}
        $Writer.WriteLine('<tr data-asset="'+$name+'" data-category="'+$category+'" data-verdict="'+$verdict+'"><td class="asset-kind">'+$category+'</td><th scope="row" class="asset-name">'+$name+'</th><td><span class="verdict '+$verdictClasses[$row.Status]+'">'+$verdict+'</span></td><td class="comparison-status">'+(Get-HtmlReportText $comparisonDetail)+'</td>')
        $assetEntries=$EntriesByAsset[$row.Key]
        if($assetEntries){
            $Writer.WriteLine('<td class="comparison-summary"><ul>')
            foreach($entry in $assetEntries.Values){$Writer.WriteLine('<li>'+$entry.Summary+'</li>')}
            $Writer.WriteLine('</ul></td>')
        }else{$Writer.WriteLine('<td class="comparison-summary">—</td>')}
        $assetTime=$AssetTimestamps[$row.Key]
        for($i=0;$i -lt $columnCount;$i++){
            $id=$Environments[$i].Name
            $hash=[string]$(if($id -ceq 'LOCAL'){$row.Reference}else{$row.EnvironmentHashes[$id]})
            $anchor=if($assetEntries -and $assetEntries.Contains($id)){$assetEntries[$id].Anchor}
            $tone=if($hash -in @('（点検対象外）','（比較元なし）','未収集')){' inactive-cell'}
                  elseif($anchor -or ($row.Status -ceq '不一致' -and $hash -cne $row.BasisHash)){' changed-cell'}else{''}
            $Writer.WriteLine('<td class="environment-cell'+$tone+'" data-environment="'+(Get-HtmlReportText $id)+'">')
            if($id -ceq 'LOCAL' -and $row.PSObject.Properties['ExpectedMarker']){
                $Writer.WriteLine('<span class="asset-state">あり（設定）</span>')
            }elseif($hash -cmatch '^[0-9A-F]{64}$'){
                $Writer.WriteLine('<code class="hash-prefix">'+$hash.Substring(0,12)+'</code><code class="hash-full" hidden="hidden">'+$hash+'</code>')
            }else{
                $state=if($display.ContainsKey($hash)){$display[$hash]}else{$hash}
                $Writer.WriteLine('<span class="asset-state">'+(Get-HtmlReportText $state)+'</span>')
            }
            $date=if($assetTime){$assetTime[$i]}
            if(-not $date -or $date -in @('（点検対象外）','（なし）','（比較元なし）')){$date='—'}
            $Writer.WriteLine('<span class="asset-date">'+(Get-HtmlReportText $date)+'</span>')
            if($anchor){
                $label=Get-HtmlReportText ($row.Name+' の '+$id+' の差分を開く')
                $Writer.WriteLine('<a class="open-diff" href="#'+$anchor+'" aria-label="'+$label+'">差分を開く <span aria-hidden="true">›</span></a>')
            }
            $Writer.WriteLine('</td>')
        }
        $Writer.WriteLine('</tr>')
    }
    $Writer.WriteLine('</tbody></table>')
}

function Write-HtmlIndexGroupStart($Writer,[string]$Name) {
    $separator=$Name.TrimEnd('/').LastIndexOf('/')
    $leaf=Get-HtmlReportText $Name.Substring($separator+1)
    $path=if($separator -ge 0){'<span class="index-path">'+(Get-HtmlReportText $Name.Substring(0,$separator+1))+'</span>'}else{''}
    $Writer.WriteLine('<li class="index-group"><details open="open"><summary title="'+(Get-HtmlReportText $Name)+'"><span class="index-heading"><span class="index-name">'+$leaf+'</span>'+$path+'</span></summary><ul>')
}

function Write-HtmlInputTable($Writer,[string]$Title,[string[]]$Headers,[object[]]$Rows,[int[]]$DateColumns=@()) {
    $Writer.WriteLine('<section class="input-card"><h2>'+(Get-HtmlReportText $Title)+'</h2><div class="table-frame"><table class="report-table info-table"><thead><tr>')
    foreach($label in $Headers){$Writer.WriteLine('<th scope="col">'+(Get-HtmlReportText $label)+'</th>')}
    $Writer.WriteLine('</tr></thead><tbody>')
    if(-not $Rows.Count){$Writer.WriteLine('<tr><td colspan="'+$Headers.Count+'">データはありません。</td></tr>')}
    foreach($row in $Rows){
        $Writer.WriteLine('<tr>')
        for($i=0;$i -lt $Headers.Count;$i++){
            $value=if($i -lt $row.Count -and $row[$i]){$row[$i]}else{'—'}
            if($i -in $DateColumns -and $value -cne '—'){$value=ConvertTo-ReportJst $value}
            $Writer.WriteLine('<td>'+(Get-HtmlReportText $value)+'</td>')
        }
        $Writer.WriteLine('</tr>')
    }
    $Writer.WriteLine('</tbody></table></div></section>')
}

function Write-HtmlReport($Details,[object[]]$Rows,[object[]]$Environments,$Inputs,$AssetTimestamps,[DateTime]$CreatedJst) {
    $entriesByAsset=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $anchors=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $previewRefs=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $entries=@(foreach($group in ($Details.Rows | Group-Object -CaseSensitive -Property { $_.Key+'|'+$_.TargetId })){
        $pair=$group.Group[0]
        $anchor='diff-'+(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($group.Name))).Substring(0,16).ToLowerInvariant()
        if(-not $anchors.Add($anchor)){throw 'HTML内の差分リンク先が重複しています。'}
        if(-not $entriesByAsset.ContainsKey($pair.Key)){
            $entriesByAsset[$pair.Key]=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        }
        $typeLabel=if($pair.Type -eq 'presence'){'片側のみ'}else{'内容変更'}
        $summary=$pair.Basis+' → '+$pair.Target+'・'+$typeLabel
        if($pair.Position){$summary+='。'+$pair.Position}
        $entry=[pscustomobject]@{
            Anchor=$anchor;Pair=$pair;Rows=$group.Group;Title=[Net.WebUtility]::HtmlEncode($pair.Name)
            Comparison=[Net.WebUtility]::HtmlEncode($pair.Category+' '+$pair.Basis+' → '+$pair.Target)
            TypeLabel=$typeLabel;Summary=Get-HtmlReportText $summary
        }
        $entriesByAsset[$pair.Key].Add($pair.TargetId,$entry)
        $entry
    })
    $template=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'DifferenceReport.html'))
    $sections=[regex]::Split($template,'<!-- (?:RESULT_CATEGORIES|COMPARISON|ENVIRONMENTS|CATEGORIES|INDEX|DIFFERENCES|INPUTS|REFERENCES) -->')
    $templateMarker='<body data-report="template">'
    if($sections.Count -ne 9 -or -not $sections[0].Contains($templateMarker)){throw 'HTMLレポートのテンプレートが無効です。'}
    $differenceState=if($entries.Count){'present'}else{'empty'}

    $file=Join-Path $Details.Root 'diff.html'
    $stream=[IO.File]::Open($file,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $writer=New-Object IO.StreamWriter ($stream,(New-Object Text.UTF8Encoding $false))
    try{
        $writer.Write($sections[0].Replace($templateMarker,'<body data-report="generated">'))
        foreach($category in @($Rows | ForEach-Object {$_.Category} | Select-Object -Unique)){
            $writer.WriteLine('<option>'+(Get-HtmlReportText $category)+'</option>')
        }
        $writer.Write($sections[1])
        Write-HtmlComparison $writer $Rows $Environments $entriesByAsset $AssetTimestamps
        $writer.Write($sections[2].Replace('data-differences="empty"',('data-differences="'+$differenceState+'"')))
        foreach($id in @($entries | ForEach-Object {$_.Pair.TargetId} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($id)+'</option>')
        }
        $writer.Write($sections[3])
        foreach($category in @($entries | ForEach-Object {$_.Pair.Category} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($category)+'</option>')
        }
        $writer.Write($sections[4])
        foreach($owner in ($entries | Group-Object -CaseSensitive -Property {$_.Pair.OwnerKey})){
            $pair=$owner.Group[0].Pair
            $archive=$owner.Group.Where({$_.Pair.TargetKey -cne $_.Pair.OwnerKey},'First').Count -gt 0
            $groupName=if($archive){$pair.OwnerName}else{$pair.AssetName}
            Write-HtmlIndexGroupStart $writer $groupName
            if($archive){
                $assets=@($owner.Group | Group-Object -CaseSensitive -Property {$_.Pair.TargetKey})
                foreach($asset in $assets | Sort-Object @{Expression={$_.Name -cne $owner.Name}},@{Expression={$_.Group[0].Pair.AssetName}}){
                    $label=if($asset.Name -ceq $owner.Name){'本体'}else{$asset.Group[0].Pair.AssetName.Substring($groupName.Length+2)}
                    Write-HtmlIndexGroupStart $writer $label
                    Write-DifferenceIndexLinks $writer $asset.Group
                    $writer.WriteLine('</ul></details></li>')
                }
            }else{Write-DifferenceIndexLinks $writer $owner.Group}
            $writer.WriteLine('</ul></details></li>')
        }
        $writer.Write($sections[5])
        $entryNumber=0;$entryProgress=@{}
        foreach($entry in $entries){
            $entryNumber++
            Write-TaskProgress 'HTML出力' '差分詳細を書き出しています' $entryNumber $entries.Count -Throttle $entryProgress
            $pair=$entry.Pair
            $target=[Net.WebUtility]::HtmlEncode($pair.TargetId)
            $writer.WriteLine('<article class="entry" id="'+$entry.Anchor+'" data-env="'+$target+'" data-case="'+$entry.Title+' · '+$target+'" tabindex="-1">')
            $writer.WriteLine('<table class="diff-table"><colgroup><col class="line-column"/><col/></colgroup><colgroup><col class="line-column"/><col/></colgroup><thead>')
            $writer.WriteLine('<tr><td class="entry-title-cell" colspan="4"><header class="entry-title"><h2>'+$entry.Title+'</h2><p class="difference-summary"><strong>差分概要</strong> '+$entry.Summary+'</p>')
            if($entry.Rows.Where({$_.BlockIndex -ge 0 -and ($_.Before -or $_.After)},'First').Count){
                $writer.WriteLine('<div class="line-view" role="group" aria-label="共通行の表示"><button type="button" data-line-view="near" aria-pressed="false">前後2行を表示</button><button type="button" data-line-view="full" aria-pressed="false">全文を表示</button></div>')
            }
            $writer.WriteLine('</header></td></tr><tr>')
            $sides=@(@('比較基準',$pair.BasisId,$pair.LeftReference,$pair.Basis),@('比較先',$pair.TargetId,$pair.RightReference,$pair.Target))
            foreach($side in $sides){
                $environmentLabel=Get-HtmlReportText $side[3]
                $environmentId=Get-HtmlReportText $side[1]
                $reference=if($side[2]){' data-ref="'+$side[2]+'"'}else{''}
                $writer.WriteLine('<th colspan="2" scope="colgroup" data-environment="'+$environmentId+'"'+$reference+'>'+$side[0]+' <span>'+$environmentLabel+'</span></th>')
            }
            $writer.WriteLine('</tr></thead><tbody>')
            foreach($block in $entry.Rows){
                Write-DifferenceHtmlRow $writer $block
            }
            if($pair.BlockIndex -lt 0 -and ($pair.LeftReference -or $pair.RightReference)){
                $previewId=$entry.Anchor+'-sources'
                $writer.WriteLine('<tr class="context-control"><td colspan="4"><button type="button" data-source-toggle="true" aria-controls="'+$previewId+'" aria-expanded="false">全文・参照情報を表示</button></td></tr>')
                $writer.WriteLine('<tr class="source-previews" id="'+$previewId+'" hidden="hidden">')
                foreach($side in $sides){
                    $environment=Get-HtmlReportText $side[1]
                    $heading='<h3>'+$side[0]+'（'+$environment+'）</h3>'
                    if($side[2]){
                        [void]$previewRefs.Add($side[2])
                        $writer.WriteLine('<td colspan="2" data-ref="'+$side[2]+'" data-environment="'+$environment+'">'+$heading+'<div class="preview"></div></td>')
                    }else{
                        $writer.WriteLine('<td colspan="2">'+$heading+'<p>なし</p></td>')
                    }
                }
                $writer.WriteLine('</tr>')
            }
            $writer.WriteLine('</tbody></table><a class="return" href="#index">差分一覧へ戻る</a></article>')
        }
        $writer.Write($sections[6])
        $writer.WriteLine('<div class="view-heading"><h1 id="inputs-title">比較に使ったデータ</h1><p class="timestamp">レポート作成日時（JST） <time>'+(Get-HtmlReportText $CreatedJst)+'</time></p></div><div class="input-grid">')
        Write-HtmlInputTable $writer 'Git資材' @('リポジトリ名','用途','ブランチ名','コミット','DB最新化日時（JST）') $Inputs.GitRows @(4)
        Write-HtmlInputTable $writer '各環境の収集データ' @('環境','収集日時（JST）','収集範囲') $Inputs.EnvironmentRows @(1)
        $writer.WriteLine('</div>')
        Write-HtmlInputTable $writer 'FILE・S3の起点の対応' $Inputs.RootHeaders $Inputs.RootRows
        if($Inputs.Contains('PathMappingRows') -and $Inputs.PathMappingRows.Count){
            Write-HtmlInputTable $writer '環境別の配置パス' @('区分','比較ID','環境','Git側の相対パス','配置後の相対パス') $Inputs.PathMappingRows
        }
        if($Inputs.Contains('AliasRows') -and $Inputs.AliasRows.Count){
            Write-HtmlInputTable $writer '照合名に読み替えたファイル' @('区分','比較ID','環境','実際の相対パス','照合に使う相対パス') $Inputs.AliasRows
        }
        $writer.Write($sections[7])
        $attachmentNumber=0;$attachmentProgress=@{}
        foreach($attachment in $Details.Cache.Values){
            $attachmentNumber++
            Write-TaskProgress 'HTML出力' '参照ファイルを埋め込んでいます' $attachmentNumber $Details.Cache.Count -Throttle $attachmentProgress
            $name=[Net.WebUtility]::HtmlEncode($attachment.File)
            $writer.Write('<script type="application/octet-stream" id="'+$attachment.Id+'" data-filename="'+$name+'">')
            [byte[]]$bytes=if($null -ne $attachment.Raw){,$attachment.Raw}else{,([Text.Encoding]::UTF8.GetBytes($attachment.Text))}
            for($offset=0;$offset -lt $bytes.Length;$offset+=49152){
                $writer.Write([Convert]::ToBase64String($bytes,$offset,[Math]::Min(49152,$bytes.Length-$offset)))
            }
            $writer.WriteLine('</script>')
            if(-not $previewRefs.Contains($attachment.Id)){continue}
            $preview=if($attachment.CanDiff -and -not $attachment.Text.Length){
                '<p>本文は空です。</p>'
            }elseif($attachment.Text.Length -le 1048576 -and $attachment.Text.Length){
                $encodedText=[Net.WebUtility]::HtmlEncode($attachment.Text)
                if($attachment.CanDiff){'<pre data-line-count="'+$attachment.Lines.Length+'"><span>'+$encodedText+'</span></pre>'}
                else{'<pre>'+$encodedText+'</pre>'}
            }else{
                '<p>'+[Net.WebUtility]::HtmlEncode($attachment.Note)+'</p><button type="button" data-download="'+$attachment.Id+'">元のデータを保存</button>'
            }
            $writer.WriteLine('<template id="preview-'+$attachment.Id+'">'+$preview+'</template>')
        }
        $writer.Write($sections[8])
    }finally{$writer.Dispose()}
}
