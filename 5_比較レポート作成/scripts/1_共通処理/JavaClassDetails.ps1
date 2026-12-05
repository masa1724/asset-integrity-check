function Get-ComparisonEclipseFolder($Setting,[string]$ConfigDirectory) {
    if($null -ne $Setting -and $Setting -isnot [string]){
        throw 'Compare_EclipseFolder に Eclipse のフォルダパスを文字列で指定してください。'
    }
    if(-not [string]::IsNullOrWhiteSpace($Setting)){
        $folder=Resolve-ConfigPath $ConfigDirectory $Setting
        if(Test-Path -LiteralPath (Join-Path $folder 'eclipse.exe') -PathType Leaf){return $folder}
        throw 'Compare_EclipseFolder に eclipse.exe があるフォルダを指定してください。'
    }

    $command=Get-Command 'eclipse.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if($command){return [IO.Path]::GetDirectoryName($command.Source)}
    $programs=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs/Eclipse'
    if(Test-Path -LiteralPath $programs -PathType Container){
        $folders=@($programs)+@(Get-ChildItem -LiteralPath $programs -Directory | ForEach-Object FullName)
        $installations=@($folders | Where-Object {Test-Path -LiteralPath (Join-Path $_ 'eclipse.exe') -PathType Leaf})
        if($installations.Count -eq 1){return $installations[0]}
    }
    throw 'Eclipse を特定できませんでした。LOCAL.psd1 の Compare_EclipseFolder に eclipse.exe があるフォルダを指定してください。'
}

function Get-EclipseCfrBundle([string]$EclipseFolder) {
    # The active bundle may be in the installation or in a shared Eclipse plug-in pool.
    $bundleList=Join-Path $EclipseFolder 'configuration/org.eclipse.equinox.simpleconfigurator/bundles.info'
    if(Test-Path -LiteralPath $bundleList -PathType Leaf){
        foreach($line in [IO.File]::ReadLines($bundleList)){
            if(-not $line.StartsWith('org.sf.feeling.decompiler.cfr,',[StringComparison]::Ordinal)){continue}
            $location=($line.Split(',')[2] -creplace '^reference:','')
            if($location.StartsWith('file:/',[StringComparison]::Ordinal)){return ([uri]$location).LocalPath}
            return Resolve-ConfigPath $EclipseFolder ([uri]::UnescapeDataString(($location -creplace '^file:','')))
        }
    }
    $bundles=@(Get-ChildItem -LiteralPath (Join-Path $EclipseFolder 'plugins') -Filter 'org.sf.feeling.decompiler.cfr_*.jar' -File -ErrorAction SilentlyContinue)
    if($bundles.Count -eq 1){return $bundles[0].FullName}
    throw 'Eclipse の CFR プラグインを特定できませんでした。Enhanced Class Decompiler の CFR を確認してください。'
}

function Get-EclipseJavaCommand([string]$EclipseFolder) {
    $ini=Join-Path $EclipseFolder 'eclipse.ini'
    if(Test-Path -LiteralPath $ini -PathType Leaf){
        $lines=[IO.File]::ReadAllLines($ini)
        $vm=[Array]::IndexOf($lines,'-vm')
        if($vm -ge 0 -and $vm+1 -lt $lines.Length -and $lines[$vm+1].Trim()){
            $vmPath=Resolve-ConfigPath $EclipseFolder $lines[$vm+1].Trim().Trim('"')
            $vmItem=Get-Item -LiteralPath $vmPath -ErrorAction SilentlyContinue
            if($vmItem){
                $bin=if($vmItem.PSIsContainer){$vmItem.FullName}elseif($vmItem.Name -ieq 'jvm.dll'){$vmItem.Directory.Parent.FullName}else{$vmItem.DirectoryName}
                $java=Join-Path $bin 'java.exe'
                if(Test-Path -LiteralPath $java -PathType Leaf){return $java}
            }
        }
    }
    if($env:JAVA_HOME){
        $java=Join-Path $env:JAVA_HOME 'bin/java.exe'
        if(Test-Path -LiteralPath $java -PathType Leaf){return $java}
    }
    $command=Get-Command 'java.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if($command){return $command.Source}
    throw 'CFR の実行に使う java.exe が見つかりません。Eclipse の -vm、JAVA_HOME、または PATH を確認してください。'
}

function Initialize-EclipseCfr($Details) {
    $folder=Get-ComparisonEclipseFolder $Details.EclipseFolder $Details.ConfigDirectory
    $bundle=Get-EclipseCfrBundle $folder
    if(-not (Test-Path -LiteralPath $bundle -PathType Leaf)){throw 'Eclipse の CFR プラグインのJARが見つかりませんでした。'}
    $java=Get-EclipseJavaCommand $folder
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=[IO.Compression.ZipFile]::OpenRead($bundle)
    try{
        $entry=$zip.GetEntry('lib/cfr.jar')
        if(-not $entry){throw 'Eclipse の CFR プラグインに同梱JAR（lib/cfr.jar）がありません。'}
        $inputStream=$entry.Open()
        try{
            $path=Join-Path $Details.Root '.cfr.jar'
            $outputStream=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $Details.CfrJar=$path
            try{$inputStream.CopyTo($outputStream)}finally{$outputStream.Dispose()}
        }finally{$inputStream.Dispose()}
    }finally{$zip.Dispose()}
    return [pscustomobject]@{Java=$java;Error=''}
}

function Get-JavaClassDecompilation($Details,$Source,$Record) {
    if($null -eq $Details.Cfr){
        try{$Details.Cfr=Initialize-EclipseCfr $Details}
        catch{$Details.Cfr=[pscustomobject]@{Error=$_.Exception.Message}}
    }
    if($Details.Cfr.Error){throw $Details.Cfr.Error}

    $archiveKey=$Source.Name+'|'+$Record.ArchiveOwner
    if(-not $Details.ClassArchives.ContainsKey($archiveKey)){
        $owner=$Source.Groups[$Record.ArchiveOwner][0]
        $memory=[IO.MemoryStream]::new([byte[]]$owner.Body,$false)
        try{
            $archive=[IO.Compression.ZipArchive]::new($memory,[IO.Compression.ZipArchiveMode]::Read,$false)
        }catch{$memory.Dispose();throw}
        $Details.ClassArchives.Add($archiveKey,$archive)
    }
    $entryName=$Record.Name.Substring($Record.ArchiveName.Length+2)
    $entry=$Details.ClassArchives[$archiveKey].GetEntry($entryName)
    if($null -eq $entry){throw 'JAR内のクラスを読み取れませんでした。'}

    # Pass the exact entry bytes to CFR, including versioned classes in multi-release JARs.
    $classPath=Join-Path $Details.Root '.cfr.class'
    try{
        $inputStream=$entry.Open()
        try{
            $classFile=[IO.File]::Open($classPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $Details.ClassInput=$classPath
            try{$inputStream.CopyTo($classFile)}finally{$classFile.Dispose()}
        }finally{$inputStream.Dispose()}

        $start=[Diagnostics.ProcessStartInfo]::new()
        $start.FileName=$Details.Cfr.Java
        # Windows uses a separate encoding for redirected Java output.
        $start.Arguments=('-Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -Dstderr.encoding=UTF-8 '+
            '-Dsun.stdout.encoding=UTF-8 -Dsun.stderr.encoding=UTF-8 -cp "'+$Details.CfrJar+
            '" org.benf.cfr.reader.Main "'+$classPath+'" --hideutf false --silent true')
        $start.UseShellExecute=$false
        $start.CreateNoWindow=$true
        $start.RedirectStandardOutput=$true
        $start.RedirectStandardError=$true
        $start.StandardOutputEncoding=[Text.Encoding]::UTF8
        $start.StandardErrorEncoding=[Text.Encoding]::UTF8
        $process=[Diagnostics.Process]::Start($start)
        try{
            $outputTask=$process.StandardOutput.ReadToEndAsync()
            $errorTask=$process.StandardError.ReadToEndAsync()
            if(-not $process.WaitForExit(30000)){
                $process.Kill()
                $process.WaitForExit()
                throw 'CFR の処理が30秒を超えました。'
            }
            $text=$outputTask.GetAwaiter().GetResult()
            $stderr=$errorTask.GetAwaiter().GetResult()
            # CFR can return zero when it cannot load the requested class.
            if($process.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($text)){
                $diagnostic=($stderr -split '\r?\n',2)[0].Trim().Replace($classPath,'対象クラス')
                throw "CFR がクラスを逆コンパイルできませんでした。$diagnostic"
            }
            return $text
        }finally{$process.Dispose()}
    }finally{
        if($Details.ClassInput){
            [IO.File]::Delete($Details.ClassInput)
            $Details.ClassInput=$null
        }
    }
}
