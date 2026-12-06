param()
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$collection=Join-Path $root '4_環境情報の収集/scripts/5_共通処理'
. (Join-Path $collection 'CollectionCommon.ps1')
. (Join-Path $collection 'LinuxBridge.ps1')

$output=Join-Path $root ('7_開発・検証/outputs/result-transfer-'+[Guid]::NewGuid().ToString('N'))
$bin=Join-Path $output 'OpenSSH stub'
[void][IO.Directory]::CreateDirectory($bin)
$stub=Join-Path $bin 'ssh.exe'
Add-Type -OutputAssembly $stub -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;

static class TransferStub
{
    static void Check(bool success, string message)
    {
        if (!success) throw new Exception(message);
    }

    static void Prompt(string prompt, string expected)
    {
        var start = new ProcessStartInfo(Environment.GetEnvironmentVariable("SSH_ASKPASS"), "\"" + prompt + "\"") {
            UseShellExecute = false, RedirectStandardOutput = true, StandardOutputEncoding = Encoding.UTF8
        };
        using (var process = Process.Start(start))
        {
            string output = process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            Check(process.ExitCode == (expected == "" ? 1 : 0) && output == expected, "Unexpected askpass response.");
        }
    }

    static int Main(string[] args)
    {
        try
        {
            Check(Environment.GetEnvironmentVariable("SSH_ASKPASS_REQUIRE") == "force", "Askpass was not forced.");
            Check(Environment.GetEnvironmentVariable("SSH_ASKPASS") == @".\askpass.exe",
                "Askpass must be explicit and relative to the working directory.");
            if (Environment.GetEnvironmentVariable("ASSET_CHECK_Second_LOGIN") != null)
                Prompt("collector@target.example.invalid's password: ", " target-\u65e5 \n");
            Prompt("operator@relay.example.invalid's password: ", "relay-dummy\n");
            Prompt("Password: ", "");
            Check(!File.ReadAllText("ssh_config").Contains("relay-dummy"), "Password leaked to config.");
            string payloadSettings = File.ReadAllText(Path.Combine("payload", "config", "IT1.env"));
            Check(!payloadSettings.Contains("relay-dummy") && !payloadSettings.Contains("target-\u65e5"),
                "An SSH password was included in the Linux payload.");

            string mode = Environment.GetEnvironmentVariable("TEST_SFTP_MODE");
            byte[] result = Encoding.UTF8.GetBytes("fixture result archive");
            string hash;
            using (var sha = SHA256.Create())
                hash = BitConverter.ToString(sha.ComputeHash(result)).Replace("-", "");
            if (Path.GetFileName(Assembly.GetEntryAssembly().Location) == "sftp.exe")
            {
                Check(args[4] == "-oBatchMode=no" && args[5] == "-b" && args[7] == "aic-target",
                    "Incorrect SFTP arguments.");
                string[] batch = File.ReadAllLines(args[6]);
                string remote = "/tmp/asset-integrity-check-" + File.ReadAllText("test-run-id");
                Check(batch.Length == 2 && batch[1] == "bye", "Incorrect batch commands.");
                if (batch[0].StartsWith("put "))
                {
                    Check(batch[0] == "put payload.tar.gz " + remote + "/payload.tar.gz" &&
                        File.Exists("payload.tar.gz"), "Incorrect SFTP upload.");
                    File.WriteAllText("test-uploaded", "");
                }
                else
                {
                    Check(batch[0] == "get " + remote + "/work/result.tar.gz result.tar.gz.partial",
                        "Incorrect SFTP download.");
                    if (mode == "download-error") return 5;
                    if (mode == "bad-hash") result[0] = 0;
                    File.WriteAllBytes("result.tar.gz.partial", result);
                }
                return 0;
            }

            Check(args.Length == 5 && args[0] == "-T" && args[3] == "aic-target", "Incorrect SSH arguments.");
            string[] words = args[4].Split(' ');
            string run = words[words.Length - 3];
            File.WriteAllText("test-run-id", run);
            Console.WriteLine("MC_READY:" + run);
            Check(Console.ReadLine() == "collect" && File.Exists("test-uploaded"), "SSH started before SFTP upload.");
            Console.WriteLine("MC_RESULT:" + run + ":" + hash);
            if (Console.ReadLine() != "finish")
            {
                Console.WriteLine("MC_CLEANED:" + run);
                return 2;
            }
            Check(File.Exists("result.tar.gz.partial"), "SSH finished before SFTP download.");
            if (mode == "cleanup-error") return 3;
            Console.WriteLine("MC_CLEANED:" + run);
            Console.WriteLine("MC_DONE: IT1");
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return 2;
        }
    }
}
'@
Copy-Item -LiteralPath $stub -Destination (Join-Path $bin 'sftp.exe')
$oldPath=$env:PATH
$oldMode=$env:TEST_SFTP_MODE
$script:passwordPrompts=0
function Read-Host {
    param([string]$Prompt,[switch]$AsSecureString)
    if (-not $AsSecureString) { throw 'Configured SSH user should not prompt.' }
    $script:passwordPrompts++
    $dummy=if ($Prompt.Contains('operator@relay')) { 'relay-dummy' } else { ' target-'+[char]0x65e5+' ' }
    ConvertTo-SecureString $dummy -AsPlainText -Force
}
try {
    $env:PATH=$bin+';'+$oldPath
    foreach ($case in @('direct','jump','config-direct','config-jump','config-mixed','config-missing-user','config-invalid-password',
        'download-error','bad-hash','cleanup-error')) {
        $cfg=@{Name='IT1';SshHost='relay.example.invalid';SshUser='operator';Server='mock';Database='mock'
            User='';Password='';FileRoots=@{};S3Roots=@{}}
        $direct = $case -in @('direct','config-direct')
        $configured = $case.StartsWith('config-')
        if (-not $direct) { $cfg.SecondSshHost='target.example.invalid'; $cfg.SecondSshUser='collector' }
        if ($configured) {
            $cfg.SshPassword='relay-dummy'
            if (-not $direct) { $cfg.SecondSshPassword=' target-'+[char]0x65e5+' ' }
            if ($case -eq 'config-mixed') { $cfg.SecondSshPassword='' }
            if ($case -eq 'config-missing-user') { $cfg.SecondSshUser='' }
            if ($case -eq 'config-invalid-password') { $cfg.SecondSshPassword="fixture`npassword" }
        }
        $context=@{Config=$cfg;Plan=@{};PlanId=('A'*64);OutputDirectory=(Join-Path $output $case)}
        $info=@{FileRoots=@{};S3Roots=@{}}
        $script:passwordPrompts=0
        $env:TEST_SFTP_MODE=$case
        $errorMessage=$null
        try {
            $archive=Invoke-LinuxCollection $context @{ddl='SELECT 1;';data='SELECT 2;'} @('ddl','data') $info
        } catch { $errorMessage=$_.Exception.Message }
        $expectedPrompts = if ($direct -and -not $configured -or $case -eq 'config-mixed') { 1 }
            elseif ($configured) { 0 } else { 2 }
        if ($script:passwordPrompts -ne $expectedPrompts) { throw "Unexpected password prompt count for $case ($script:passwordPrompts): $errorMessage" }
        if ($case -in @('direct','jump','config-direct','config-jump','config-mixed')) {
            if ($errorMessage -or [IO.File]::ReadAllText($archive) -cne 'fixture result archive') {
                throw "Collection failed for $case : $errorMessage"
            }
        } else {
            $expectedError = @{
                'config-missing-user'='Collect_SecondSshUser is required'
                'config-invalid-password'='Collect_SecondSshPassword must fit'
                'download-error'='SFTP'
                'bad-hash'='SHA-256'
                'cleanup-error'='Linux収集セッション'
            }[$case]
            if ($errorMessage -cnotmatch $expectedError -or @(Get-ChildItem -LiteralPath $context.OutputDirectory -Filter '*.tar.gz').Count) {
                throw "Failed collection finalized a result or reported a different error for $case : $errorMessage"
            }
        }
        if (@(Get-ChildItem -LiteralPath $context.OutputDirectory -Filter 'linux-transfer-*').Count) {
            throw "Temporary files remained for $case"
        }
        Write-Host "PASS: $case"
    }
} finally {
    $env:PATH=$oldPath
    $env:TEST_SFTP_MODE=$oldMode
}
