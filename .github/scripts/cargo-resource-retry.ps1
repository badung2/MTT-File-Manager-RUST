# Candidate-only Windows CI: step down Cargo jobs on proven memory exhaustion.
# A test/assertion/compiler failure is not a reason to retrigger the same work.
param([Parameter(Mandatory=$true)][ValidateSet('test','build')][string]$Mode)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) { throw 'Disposable GitHub Actions runner only.' }

Add-Type @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
public static class CargoResourceProbe {
    [StructLayout(LayoutKind.Sequential)]
    private struct PerformanceInfo {
        public uint Size;
        public UIntPtr CommitTotal, CommitLimit, CommitPeak, PhysicalTotal, PhysicalAvailable, SystemCache, KernelTotal, KernelPaged, KernelNonpaged, PageSize;
        public uint HandleCount, ProcessCount, ThreadCount;
    }
    [DllImport("psapi.dll", SetLastError=true)]
    private static extern bool GetPerformanceInfo(out PerformanceInfo info, uint size);
    public sealed class Sample {
        public ulong CommitBytes, CommitLimitBytes, PhysicalBytes, AvailablePhysicalBytes;
    }
    public sealed class Result {
        public int ExitCode, MemorySamples;
        public double DurationSeconds, PeakCommitRatio;
        public ulong PeakCommitBytes, PeakUsedPhysicalBytes, MinimumAvailablePhysicalBytes;
        public Sample Initial, Final;
    }
    private static Sample ReadSample() {
        PerformanceInfo p;
        if (!GetPerformanceInfo(out p, (uint)Marshal.SizeOf<PerformanceInfo>())) return null;
        ulong page = p.PageSize.ToUInt64();
        return new Sample {
            CommitBytes = p.CommitTotal.ToUInt64() * page,
            CommitLimitBytes = p.CommitLimit.ToUInt64() * page,
            PhysicalBytes = p.PhysicalTotal.ToUInt64() * page,
            AvailablePhysicalBytes = p.PhysicalAvailable.ToUInt64() * page,
        };
    }
    private static void Record(Result r, Sample s) {
        if (s == null) return;
        if (r.MemorySamples == 0) r.MinimumAvailablePhysicalBytes = s.AvailablePhysicalBytes;
        r.MemorySamples++;
        r.PeakCommitBytes = Math.Max(r.PeakCommitBytes, s.CommitBytes);
        r.PeakCommitRatio = Math.Max(r.PeakCommitRatio, (double)s.CommitBytes / Math.Max(1UL,s.CommitLimitBytes));
        r.PeakUsedPhysicalBytes = Math.Max(r.PeakUsedPhysicalBytes, s.PhysicalBytes - s.AvailablePhysicalBytes);
        r.MinimumAvailablePhysicalBytes = Math.Min(r.MinimumAvailablePhysicalBytes, s.AvailablePhysicalBytes);
    }
    public static Result Run(string exe, string[] args, string cwd, string stdout, string stderr) {
        var result = new Result();
        object outputLock = new object();
        using (var output = new StreamWriter(stdout))
        using (var error = new StreamWriter(stderr))
        using (var process = new Process()) {
            output.AutoFlush = true;
            error.AutoFlush = true;
            var psi = new ProcessStartInfo(exe) {
                UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true,
                WorkingDirectory = cwd, CreateNoWindow = true
            };
            foreach (string arg in args) psi.ArgumentList.Add(arg);
            process.StartInfo = psi;
            process.OutputDataReceived += (s,e) => { if (e.Data != null) lock(outputLock) { output.WriteLine(e.Data); Console.WriteLine(e.Data); } };
            process.ErrorDataReceived += (s,e) => { if (e.Data != null) lock(outputLock) { error.WriteLine(e.Data); Console.WriteLine(e.Data); } };
            result.Initial = ReadSample();
            Record(result,result.Initial);
            var watch = Stopwatch.StartNew();
            if (!process.Start()) throw new InvalidOperationException("Cargo process did not start");
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            while (!process.WaitForExit(1000)) Record(result, ReadSample());
            process.WaitForExit(); // flush both redirected streams
            watch.Stop();
            result.DurationSeconds = watch.Elapsed.TotalSeconds;
            result.ExitCode = process.ExitCode;
            result.Final = ReadSample();
            Record(result,result.Final);
        }
        return result;
    }
}
'@

# Capture Cargo's actual diagnostics. Never confuse a failed Rust test or a
# normal Rust compiler diagnostic with a resource-exhaustion retry.
$memoryPattern = '(?im)(?:\brustc-LLVM ERROR: out of memory\b|\bLLVM ERROR: out of memory\b|\bmemory allocation of \d+ bytes failed\b|\bfatal error LNK1102\b|\bfatal error C1060\b|\b(?:os error 1455|ERROR_COMMITMENT_LIMIT|STATUS_COMMITMENT_LIMIT|STATUS_NO_MEMORY)\b|\bthe paging file is too small for this operation to complete\b|\bnot enough memory resources are available to process this command\b|\bnot enough memory to complete this operation\b|\b0xc0000017\b|\b0xc000012d\b)'
$nonResourcePattern = '(?im)^\s*(?:test result:\s*FAILED\b|error:\s*test failed\b|error\[E\d{4}\])'
function ResourceRetryAllowed([int]$ExitCode,[string]$Diagnostics) {
    if ($ExitCode -eq 0 -or $Diagnostics -match $nonResourcePattern) { return $false }
    return ($Diagnostics -match $memoryPattern -or $ExitCode -eq -1073741801 -or $ExitCode -eq -1073741523)
}
# Verify the classifier itself before spending a build minute.
if (-not (ResourceRetryAllowed 101 'rustc-LLVM ERROR: out of memory') -or
    -not (ResourceRetryAllowed 101 'The paging file is too small for this operation to complete. (os error 1455)') -or
    (ResourceRetryAllowed 101 "error[E0308]: mismatched types`nLLVM ERROR: out of memory") -or
    (ResourceRetryAllowed 101 "memory allocation of 1048576 bytes failed`nerror: test failed") -or
    (ResourceRetryAllowed 101 'error: No space left on device')) { throw 'Resource retry classifier self-check failed.' }

$root = (New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE "cargo-resource-proof-$Mode") -Force).FullName
$cargo = (Get-Command cargo.exe -CommandType Application).Source
$baseArguments = @('+1.99.0-x86_64-pc-windows-msvc', $Mode, '--locked', '--workspace', '--features', 'argus-experiment', '--color', 'never')
if ($Mode -eq 'build') { $baseArguments += '--release' }
else { $baseArguments += '--no-fail-fast' } # collect every crate result without hiding failures
$env:CARGO_TERM_PROGRESS_WHEN = 'never'
$attempts = [Collections.Generic.List[object]]::new()
$GiB = 1073741824.0
foreach ($jobs in @(4,3,2)) {
    $env:CARGO_BUILD_JOBS = [string]$jobs
    $output = Join-Path $root "jobs-$jobs.stdout.log"
    $errorLog = Join-Path $root "jobs-$jobs.stderr.log"
    Write-Host "Cargo $Mode jobs=$jobs. Reuse the existing target directory; no clean."
    $arguments = [string[]]($baseArguments + @('--jobs',[string]$jobs))
    $r = [CargoResourceProbe]::Run($cargo,$arguments,$env:GITHUB_WORKSPACE,$output,$errorLog)
    $diagnostics = [IO.File]::ReadAllText($output) + "`n" + [IO.File]::ReadAllText($errorLog)
    $memory = ResourceRetryAllowed $r.ExitCode $diagnostics
    $reason = if ($r.ExitCode -eq 0) {'success'} elseif ($memory) {'explicit-memory-exhaustion'} else {'non-resource-failure'}
    $entry = [ordered]@{
        Jobs=$jobs; Mode=$Mode; ExitCode=$r.ExitCode; Outcome=$reason
        DurationSeconds=[Math]::Round($r.DurationSeconds,3); MemorySamples=$r.MemorySamples
        PeakCommitGiB=[Math]::Round($r.PeakCommitBytes/$GiB,3)
        PeakCommitPercent=[Math]::Round($r.PeakCommitRatio*100,2)
        PeakUsedPhysicalGiB=[Math]::Round($r.PeakUsedPhysicalBytes/$GiB,3)
        MinimumAvailablePhysicalGiB=[Math]::Round($r.MinimumAvailablePhysicalBytes/$GiB,3)
        Initial=$r.Initial; Final=$r.Final
        Sampling='System-wide physical/commit snapshots at approximately 1s intervals, not Cargo-private memory.'
        Stdout=(Split-Path $output -Leaf); Stderr=(Split-Path $errorLog -Leaf)
    }
    $attempts.Add($entry)
    ConvertTo-Json -InputObject @($attempts.ToArray()) -Depth 5 | Set-Content -LiteralPath (Join-Path $root 'summary.json') -Encoding utf8
    Write-Host ($entry | ConvertTo-Json -Depth 5 -Compress)
    if ($r.ExitCode -eq 0) { return }
    if (-not $memory -or $jobs -eq 2) { throw "Cargo $Mode failed with jobs=$jobs, exit=$($r.ExitCode), $reason. No further retry." }
    Write-Warning "Explicit memory exhaustion at jobs=$jobs; retrying immediately with the next lower job limit."
}
