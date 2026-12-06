function Get-LinuxSshSettings($Config) {
    $hops=@()
    foreach($prefix in @('Ssh','SecondSsh')){
        $hostKey=$prefix+'Host'
        $hostName=if($Config.ContainsKey($hostKey)){[string]$Config[$hostKey]}else{''}
        if($prefix -eq 'Ssh' -and -not $hostName){throw 'Collect_SshHost is required for Linux collection.'}
        $user=if($Config.ContainsKey($prefix+'User')){[string]$Config[$prefix+'User']}else{''}
        $password=if($Config.ContainsKey($prefix+'Password')){[string]$Config[$prefix+'Password']}else{''}
        if($prefix -eq 'SecondSsh' -and -not $hostName){
            if($user -or $password){throw 'Collect_SecondSshHost is required when second-hop credentials are set.'}
            continue
        }
        $address=$null
        if($hostName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' -and -not [Net.IPAddress]::TryParse($hostName,[ref]$address)){throw "Collect_$hostKey must be a host name or IP address. Specify the port separately."}
        $portText=if($Config.ContainsKey($prefix+'Port')){[string]$Config[$prefix+'Port']}else{'22'}
        $port=0
        if($portText -notmatch '^[0-9]+$' -or -not [int]::TryParse($portText,[ref]$port) -or $port -lt 1 -or $port -gt 65535){throw "Collect_$($prefix)Port must be between 1 and 65535."}
        $prompt=if($Config.ContainsKey($prefix+'Prompt')){[string]$Config[$prefix+'Prompt']}else{'[#$>] ?$'}
        if(-not $prompt){throw "Collect_$($prefix)Prompt must contain the shell prompt regular expression."}
        if($password -and -not $user){throw "Collect_$($prefix)User is required when its SSH password is set."}
        foreach($value in @($user,$password,$prompt)){[void](ConvertTo-TtlLiteral $value)}
        $hops+=@{Host=$hostName;Port=$port;User=$user;Password=$password;Prompt=$prompt}
    }
    return @{First=$hops[0];Second=$(if($hops.Count -eq 2){$hops[1]}else{$null})}
}
function Quote-TeraTermOption([string]$Value) { '"'+$Value.Replace('"','""')+'"' }
function Get-SshShellProbe([string]$ProbeId,[int]$Hop,[string]$Prompt) {
    $token='LOGIN'+$Hop+':'+$ProbeId
    return @(
        ('sendln '+(ConvertTo-TtlLiteral ("printf 'MC_%s\n' "+(Quote-Sh $token)))),
        'timeout = 30',
        ("waitln 'MC_"+$token+"'"),
        'if result <> 1 goto loginfailed',
        ('waitregex '+(ConvertTo-TtlLiteral $Prompt)),
        'if result <> 1 goto loginfailed'
    )
}
function New-SshLoginMacro($Settings,[string]$ProbeId) {
    $first=$Settings.First
    $target=if($first.Host.Contains(':')){'['+$first.Host+']'}else{$first.Host}
    $connection=$target+':'+$first.Port+' /ssh /2 /timeout=30'
    if($first.User){$connection+=' /user='+(Quote-TeraTermOption $first.User)}
    if($first.Password){$connection+=' /auth=password /passwd='+(Quote-TeraTermOption $first.Password)}
    else{$connection+=' /ask4passwd'}
    $lines=@(
        '; Tera Term is already linked by /M; credentials stay out of process arguments.',
        'timeout = 120',
        ('connect '+(ConvertTo-TtlLiteral $connection)),
        'if result <> 2 goto loginfailed',
        ('waitregex '+(ConvertTo-TtlLiteral $first.Prompt)),
        'if result <> 1 goto loginfailed'
    )
    $lines+=@(Get-SshShellProbe $ProbeId 1 $first.Prompt)
    if($Settings.Second){
        $second=$Settings.Second
        $command='ssh -tt -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none -o ConnectTimeout=30'
        if($second.Password){$command+=' -o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=1'}
        $command+=' -p '+$second.Port
        if($second.User){$command+=' -l '+(Quote-Sh $second.User)}
        $command+=' -- '+(Quote-Sh $second.Host)
        $errors='(?i)(permission denied|connection (refused|closed|timed out)|host key verification failed|could not resolve hostname|no route to host)'
        $lines+=@('flushrecv',('sendln '+(ConvertTo-TtlLiteral $command)),'timeout = 120')
        if($second.Password){
            $lines+=@(
                ('waitregex '+(ConvertTo-TtlLiteral '(?i)password[^:\r\n]*:[ \t]*$')+' '+(ConvertTo-TtlLiteral $second.Prompt)+' '+(ConvertTo-TtlLiteral $errors)),
                'if result = 0 goto loginfailed',
                'if result = 3 goto loginfailed',
                'if result = 1 then',
                ('    sendln '+(ConvertTo-TtlLiteral $second.Password)),
                ('    waitregex '+(ConvertTo-TtlLiteral $second.Prompt)+' '+(ConvertTo-TtlLiteral $errors)),
                '    if result <> 1 goto loginfailed',
                'endif'
            )
        }else{
            $lines+=@(('waitregex '+(ConvertTo-TtlLiteral $second.Prompt)+' '+(ConvertTo-TtlLiteral $errors)),'if result <> 1 goto loginfailed')
        }
        $lines+=@(Get-SshShellProbe $ProbeId 2 $second.Prompt)
    }
    return $lines -join "`n"
}
