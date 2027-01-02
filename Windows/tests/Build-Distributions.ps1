param(
    [ValidateSet('Both','Full','Lite')][string]$Edition = 'Both',
    [string]$OutputDirectory = ''
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$OutputDirectory) { $OutputDirectory = Join-Path $root 'Windows/artifacts' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
if ((Test-Path $OutputDirectory) -and @(Get-ChildItem -Force $OutputDirectory).Count) {
    throw "Output directory must be new or empty: $OutputDirectory"
}
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$project = Join-Path $root 'Windows/GptAssistant.Windows/GptAssistant.Windows.csproj'
$projectXml = [xml](Get-Content -LiteralPath $project -Raw)
$versionNodes = $projectXml.SelectNodes('/Project/PropertyGroup[not(@Condition)]/Version[not(@Condition)]')
if ($versionNodes.Count -ne 1) { throw 'Expected exactly one unconditional release Version' }
$version = $versionNodes.Item(0).InnerText.Trim()
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid release version" }
$names = if ($Edition -eq 'Both') { @('Full','Lite') } else { @($Edition) }
$hashes = @()
foreach ($name in $names) {
    $lite = $name -eq 'Lite'
    $selfContained = if ($lite) {'false'} else {'true'}
    $suffix = if ($lite) {'win-x64-lite'} else {'win-x64'}
    $app = Join-Path $OutputDirectory "$suffix-app"
    $fixture = Join-Path $OutputDirectory "$suffix-fixture"
    $preview = Join-Path $OutputDirectory "$suffix-preview"
    dotnet publish $project -c Release -r win-x64 --self-contained $selfContained -p:PublishSingleFile=false "-p:RemiMateEdition=$name" -o $app
    if ($LASTEXITCODE -ne 0) { throw "Publish failed: $name" }
    $config = (Get-Content -Raw (Join-Path $app 'GptAssistant.Windows.runtimeconfig.json') | ConvertFrom-Json).runtimeOptions
    $desktop = if ($lite) { $config.frameworks } else { $config.includedFrameworks }
    if ($config.tfm -ne 'net10.0' -or @($desktop | Where-Object {$_.name -eq 'Microsoft.WindowsDesktop.App' -and $_.version -like '10.*'}).Count -ne 1 -or
        @($desktop | Where-Object {$_.name -eq 'Microsoft.NETCore.App' -and $_.version -like '10.*'}).Count -ne 1 -or
        ((Test-Path (Join-Path $app 'coreclr.dll')) -eq $lite)) { throw "Runtime metadata mismatch: $name" }
    if ($lite -and $config.includedFrameworks) { throw 'Lite unexpectedly bundles frameworks' }
    $binary = Get-Item (Join-Path $app 'GptAssistant.Windows.exe')
    if ($binary.VersionInfo.ProductVersion.Split('+')[0] -ne $version) { throw "Version mismatch: $name" }
    # Test against the actual selected apphost/runtime, not the SDK process.
    New-Item -ItemType Directory $preview | Out-Null
    $env:GPT_ASSISTANT_TEST_PREVIEW_DIR = $preview
    try {
        $p = Start-Process -FilePath $binary.FullName -ArgumentList '--self-test' -Wait -PassThru -NoNewWindow
        if ($p.ExitCode -ne 0) { throw "Offline self-test failed: $name ($($p.ExitCode))" }
        if (@(Get-ChildItem $preview -Filter *.png).Count -ne 12 -or !(Test-Path (Join-Path $preview 'artwork-safety.txt')) -or !(Test-Path (Join-Path $preview 'update-safety.txt'))) { throw "Missing self-test evidence: $name" }
    } finally { Remove-Item Env:GPT_ASSISTANT_TEST_PREVIEW_DIR -ErrorAction SilentlyContinue }
    dotnet publish $project -c Release -r win-x64 --self-contained $selfContained -p:PublishSingleFile=false "-p:RemiMateEdition=$name" -p:PanelFixture=true -o $fixture
    if ($LASTEXITCODE -ne 0) { throw "Fixture publish failed: $name" }
    $fixtureLog = Join-Path $OutputDirectory "$suffix-fixture.txt"
    & (Join-Path $fixture 'RemiMate.PanelFixture.exe') | Tee-Object $fixtureLog
    if ($LASTEXITCODE -ne 0) { throw "Isolated panel fixture failed: $name" }
    Copy-Item (Join-Path $root 'LICENSE'),(Join-Path $root 'NOTICE.md') -Destination $app
    Copy-Item (Join-Path $root 'Windows/README.md') -Destination (Join-Path $app 'README-Windows.md')
    # PDBs are useful for development, but never part of the release.
    Get-ChildItem $app -Recurse -File -Filter *.pdb | Remove-Item
    $zip = Join-Path $OutputDirectory "GPT-Assistant-$version-$suffix.zip"
    Compress-Archive -Path (Join-Path $app '*') -DestinationPath $zip
    $hash = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
    $hashes += "$hash  $(Split-Path -Leaf $zip)"
    Write-Output "$name $((Get-Item $zip).Length) bytes $hash"
}
$hashes | Set-Content -Encoding ascii (Join-Path $OutputDirectory 'SHA256SUMS.txt')
