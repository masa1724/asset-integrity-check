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
    $verdictClasses=@{'一致'='match';'不一致'='different';'比較不可'='unavailable';'許容差分'='allowed'}
    $rowNumber=0;$rowProgress=@{}
    foreach($row in $Rows){
        $rowNumber++
        Write-TaskProgress 'HTML出力' '比較結果の行を書き出しています' $rowNumber $Rows.Count -Throttle $rowProgress
        $category=Get-HtmlReportText $row.Category
        $name=Get-HtmlReportText $row.Name
        $verdict=Get-HtmlReportText $row.Status
        $archiveBody=$row.PSObject.Properties['ArchiveBody'] -and $row.ArchiveBody
        $archiveErrors=if($row.PSObject.Properties['ArchiveErrors']){$row.ArchiveErrors}
        $comparisonDetail=$row.Reason
        if(-not $comparisonDetail -and $row.Participants.Count){$comparisonDetail=($row.Participants -join '・')+'で比較'}
        $Writer.WriteLine('<tr data-asset="'+$name+'" data-category="'+$category+'" data-verdict="'+$verdict+'"><td class="asset-kind">'+$category+'</td><th scope="row" class="asset-name">'+$name+'</th><td><span class="verdict '+$verdictClasses[$row.Status]+'">'+$verdict+'</span></td><td class="comparison-status">'+(Get-HtmlReportText $comparisonDetail)+'</td>')
        $assetEntries=$EntriesByAsset[$row.Key]
        $collectionErrors=if($row.PSObject.Properties['CollectionErrors']){$row.CollectionErrors}
        if($assetEntries -or $collectionErrors){
            $Writer.WriteLine('<td class="comparison-summary"><ul>')
            foreach($environment in $Environments){
                $id=$environment.Name
                $target=Get-HtmlReportText $id
                if($collectionErrors -and $collectionErrors.ContainsKey($id)){
                    $summary=Get-HtmlReportText ($id+'・'+$collectionErrors[$id])
                    $Writer.WriteLine('<li data-env="'+$target+'" data-type="collection-error">'+$summary+'</li>')
                }
                if($assetEntries -and $assetEntries.Contains($id)){
                    $entry=$assetEntries[$id]
                    $Writer.WriteLine('<li data-env="'+$target+'" data-type="'+$entry.Pair.Type+'">'+$entry.Summary+'</li>')
                }
            }
            $Writer.WriteLine('</ul></td>')
        }else{$Writer.WriteLine('<td class="comparison-summary">—</td>')}
        $assetTime=$AssetTimestamps[$row.Key]
        for($i=0;$i -lt $columnCount;$i++){
            $id=$Environments[$i].Name
            $hash=[string]$(if($id -ceq 'LOCAL'){$row.Reference}else{$row.EnvironmentHashes[$id]})
            $anchor=if($assetEntries -and $assetEntries.Contains($id)){$assetEntries[$id].Anchor}
            $hasHash=$hash -cmatch '^[0-9A-F]{64}$'
            $value=if($archiveBody -and $hasHash){'（あり）'}else{$hash}
            $tone=if($hash -in @('（点検対象外）','（比較元なし）','未収集','比較不可')){' inactive-cell'}
                  elseif($anchor -or ($row.Status -ceq '不一致' -and $value -cne $row.BasisHash)){' changed-cell'}else{''}
            $Writer.WriteLine('<td class="environment-cell'+$tone+'" data-environment="'+(Get-HtmlReportText $id)+'">')
            if($id -ceq 'LOCAL' -and $row.PSObject.Properties['ExpectedMarker']){
                $Writer.WriteLine('<span class="asset-state">あり（設定）</span>')
            }elseif($hasHash){
                if($archiveBody){$Writer.WriteLine('<small class="hash-reference">あり・参考 SHA-256</small>')}
                $Writer.WriteLine('<code class="hash-prefix">'+$hash.Substring(0,12)+'</code><code class="hash-full" hidden="hidden">'+$hash+'</code>')
            }else{
                $state=if($display.ContainsKey($hash)){$display[$hash]}else{$hash}
                $Writer.WriteLine('<span class="asset-state">'+(Get-HtmlReportText $state)+'</span>')
            }
            $date=if($assetTime){$assetTime[$i]}
            if(-not $date -or $date -in @('（点検対象外）','（なし）','（比較元なし）')){$date='—'}
            $Writer.WriteLine('<span class="asset-date">'+(Get-HtmlReportText $date)+'</span>')
            if($archiveErrors -and $archiveErrors[$id]){
                $Writer.WriteLine('<span class="archive-error">'+(Get-HtmlReportText $archiveErrors[$id])+'</span>')
            }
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

function Write-HtmlIndex($Writer,[object[]]$Entries,[object[]]$Environments,$IndexRoots) {
    $environmentOrder=@{}
    for($i=0;$i -lt $Environments.Count;$i++){$environmentOrder[$Environments[$i].Name]=$i}
    $assets=@(foreach($owner in ($Entries | Group-Object -CaseSensitive -Property {$_.Pair.OwnerKey})){
        $archive=$owner.Group.Where({$_.Pair.TargetKey -cne $_.Pair.OwnerKey},'First').Count -gt 0
        foreach($asset in ($owner.Group | Group-Object -CaseSensitive -Property {$_.Pair.TargetKey})){
            $pair=$asset.Group[0].Pair
            $rootId=$pair.Category
            $rootKey=$pair.Category
            $path=$pair.AssetName
            if($pair.Category -cin @('FILE','S3')){
                if($archive -and $asset.Name -ceq $owner.Name){$path+='!/本体'}
                if($path.EndsWith('/')){$path+='フォルダの有無'}
                $rootId,$path=$path.Split('/',2)
                $rootKey=$pair.Category+'|'+$rootId
            }
            [pscustomobject]@{Id=$rootId;RootKey=$rootKey;Category=$pair.Category;Path=$path;Name=$pair.AssetName;Key=$asset.Name
                Entries=@($asset.Group | Sort-Object {$environmentOrder[$_.Pair.TargetId]})}
        }
    })
    $roots=@($assets | Group-Object -CaseSensitive RootKey | Sort-Object {$_.Group[0].Id},{$_.Group[0].Category})
    $sameIds=@{}
    foreach($root in $roots){$sameIds[$root.Group[0].Id]++}
    foreach($root in $roots){
        $assetRoot=$root.Group[0]
        $id=Get-HtmlReportText $assetRoot.Id
        $Writer.WriteLine('<li class="index-root"><div class="index-root-heading"><strong>'+$id+'</strong>')
        if($sameIds[$assetRoot.Id] -gt 1){$Writer.WriteLine('<span class="index-root-kind">'+(Get-HtmlReportText $assetRoot.Category)+'</span>')}
        $Writer.WriteLine('</div>')
        if($IndexRoots -and $IndexRoots[$root.Name]){
            $Writer.WriteLine('<dl class="index-roots">')
            foreach($recorded in $IndexRoots[$root.Name]){
                $label=if($recorded.Environment -ceq 'LOCAL'){'Git正本'}else{Get-HtmlReportText $recorded.Environment}
                $path=Get-HtmlReportText $recorded.Path
                $Writer.WriteLine('<dt>'+$label+'</dt><dd title="'+$path+'">'+$path+'</dd>')
            }
            $Writer.WriteLine('</dl>')
        }
        $Writer.WriteLine('<ul class="index-children">')
        $ordered=New-Object 'Collections.Generic.SortedDictionary[string,object]' ([StringComparer]::Ordinal)
        foreach($asset in $root.Group){$ordered.Add($asset.Path+"`0"+$asset.Key,$asset)}
        $folders=New-Object 'Collections.Generic.List[string]'
        foreach($asset in $ordered.Values){
            $segments=@(if($asset.Category -cin @('FILE','S3')){$asset.Path.Split('/')}else{$asset.Path})
            $depth=$segments.Length-1
            $shared=0
            while($shared -lt $depth -and $shared -lt $folders.Count -and $folders[$shared] -ceq $segments[$shared]){$shared++}
            while($folders.Count -gt $shared){
                $Writer.WriteLine('</ul></details></li>')
                $folders.RemoveAt($folders.Count-1)
            }
            for($level=$shared;$level -lt $depth;$level++){
                $folders.Add($segments[$level])
                $path=Get-HtmlReportText ($assetRoot.Id+'/'+($folders -join '/')+'/')
                $label=Get-HtmlReportText ($segments[$level]+'/')
                $Writer.WriteLine('<li class="index-folder"><details open="open"><summary title="'+$path+'"><span>'+$label+'</span></summary><ul class="index-children">')
            }
            $name=Get-HtmlReportText $segments[-1]
            $path=Get-HtmlReportText $asset.Name
            $firstAnchor=$asset.Entries[0].Anchor
            $Writer.WriteLine('<li class="index-asset"><a class="index-file-link" href="#'+$firstAnchor+'" title="'+$path+'">'+$name+'</a><ul class="index-env-links">')
            Write-DifferenceIndexLinks $Writer $asset.Entries
            $Writer.WriteLine('</ul></li>')
        }
        foreach($folder in $folders){$Writer.WriteLine('</ul></details></li>')}
        $Writer.WriteLine('</ul></li>')
    }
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
        $allowance=if($pair.PSObject.Properties['Allowance']){$pair.Allowance}
        $typeLabel=switch($pair.Type){'presence'{'片側のみ'} 'allowed'{'許容差分'} default{if($allowance){'内容変更（一部許容）'}else{'内容変更'}}}
        if($pair.PSObject.Properties['ChangeLabel']){$typeLabel=$pair.ChangeLabel}
        $summary=$pair.Basis+' → '+$pair.Target+'・'+$typeLabel
        if($allowance){$summary+='。'+($allowance.Reasons -join '／')}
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
    $sections=[regex]::Split($template,'<!-- (?:RESULT_CATEGORIES|RESULT_ENVIRONMENTS|COMPARISON|ENVIRONMENTS|CATEGORIES|INDEX|DIFFERENCES|INPUTS|REFERENCES) -->')
    $templateMarker='<body data-report="template">'
    if($sections.Count -ne 10 -or -not $sections[0].Contains($templateMarker)){throw 'HTMLレポートのテンプレートが無効です。'}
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
        foreach($environment in $Environments){
            if($environment.Name -cne 'LOCAL'){$writer.WriteLine('<option>'+(Get-HtmlReportText $environment.Name)+'</option>')}
        }
        $writer.Write($sections[2])
        Write-HtmlComparison $writer $Rows $Environments $entriesByAsset $AssetTimestamps
        $writer.Write($sections[3].Replace('data-differences="empty"',('data-differences="'+$differenceState+'"')))
        foreach($id in @($entries | ForEach-Object {$_.Pair.TargetId} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($id)+'</option>')
        }
        $writer.Write($sections[4])
        foreach($category in @($entries | ForEach-Object {$_.Pair.Category} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($category)+'</option>')
        }
        $writer.Write($sections[5])
        Write-HtmlIndex $writer $entries $Environments $Inputs.IndexRoots
        $writer.Write($sections[6])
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
        $writer.Write($sections[7])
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
        if($Inputs.Contains('GlueJobAliasRows') -and $Inputs.GlueJobAliasRows.Count){
            Write-HtmlInputTable $writer 'Glueジョブの比較用名称' @('比較用名称','環境','実ジョブ名') $Inputs.GlueJobAliasRows
        }
        $writer.Write($sections[8])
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
        $writer.Write($sections[9])
    }finally{$writer.Dispose()}
}
