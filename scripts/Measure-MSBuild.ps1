param([Parameter(Mandatory)][string]$RuntimeIdentifier)

$ErrorActionPreference = 'Stop'
$sourceRoot = (Get-Location).Path
$resultsRoot = Join-Path $sourceRoot 'benchmark-results'
New-Item -ItemType Directory -Path $resultsRoot | Out-Null
$samples = @()
$sequence = @('normal', 'mt', 'mt', 'normal', 'normal', 'mt', 'mt', 'normal')

for ($i = 0; $i -lt $sequence.Count; $i++) {
    $mode = $sequence[$i]
    $sampleRoot = Join-Path $env:RUNNER_TEMP ("copilotd-msbuild-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $sampleRoot | Out-Null
    git archive HEAD -o (Join-Path $sampleRoot 'source.tar')
    if ($LASTEXITCODE -ne 0) { throw 'git archive failed' }
    tar -xf (Join-Path $sampleRoot 'source.tar') -C $sampleRoot
    if ($LASTEXITCODE -ne 0) { throw 'Source extraction failed' }
    Push-Location $sampleRoot
    try {
        $sample = [ordered]@{ index = $i; mode = $mode; rid = $RuntimeIdentifier; sdk = (dotnet --version).Trim() }
        $commands = [ordered]@{
            restore = @('restore', 'copilotd.slnx', '--nologo', '--tl:off')
            build = @('build', 'copilotd.slnx', '--configuration', 'Release', '--no-restore', '--nologo', '--tl:off', '-p:ContinuousIntegrationBuild=true')
            publish = @('publish', './src/copilotd/copilotd.csproj', '--configuration', 'Release', '--runtime', $RuntimeIdentifier, '--self-contained', 'true', '--nologo', '--tl:off', '-p:ContinuousIntegrationBuild=true')
        }
        foreach ($stage in $commands.Keys) {
            $arguments = $commands[$stage]
            if ($mode -eq 'mt' -and $stage -ne 'restore') { $arguments += '-mt' }
            $logPath = Join-Path $resultsRoot "$i-$mode-$stage.log"
            $timer = [Diagnostics.Stopwatch]::StartNew()
            & dotnet @arguments *> $logPath
            $exitCode = $LASTEXITCODE
            $timer.Stop()
            $sample["${stage}Seconds"] = $timer.Elapsed.TotalSeconds
            $sample["${stage}ExitCode"] = $exitCode
            if ($exitCode -ne 0) {
                $sample | ConvertTo-Json | Set-Content (Join-Path $resultsRoot "$i-$mode-failure.json")
                Get-Content $logPath
                throw "$stage failed ($mode), exit $exitCode"
            }
        }
        $binary = if ($IsWindows) { 'copilotd.exe' } else { 'copilotd' }
        $binaryPath = Join-Path $sampleRoot "src/copilotd/bin/Release/net10.0/$RuntimeIdentifier/publish/$binary"
        if (-not (Test-Path $binaryPath)) { throw "Missing NativeAOT output: $binaryPath" }
        & $binaryPath --help *> (Join-Path $resultsRoot "$i-$mode-help.log")
        if ($LASTEXITCODE -ne 0) { throw 'NativeAOT smoke check failed' }
        $sample['binaryBytes'] = (Get-Item $binaryPath).Length
        $sample['totalSeconds'] = $sample.restoreSeconds + $sample.buildSeconds + $sample.publishSeconds
        $samples += $sample
        $samples | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $resultsRoot 'samples.json')
        $sample | ConvertTo-Json -Compress
    }
    finally {
        Pop-Location
        Remove-Item -LiteralPath $sampleRoot -Recurse -Force
    }
}
