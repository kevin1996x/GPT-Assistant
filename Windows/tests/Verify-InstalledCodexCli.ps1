param([Parameter(Mandatory=$true)][string]$AppDirectory)
$ErrorActionPreference = 'Stop'
if (-not [OperatingSystem]::IsWindows()) { throw 'This regression requires Windows.' }
$package = Get-AppxPackage -Name 'OpenAI.Codex' | Where-Object { $_.PackageFamilyName -eq 'OpenAI.Codex_2p2nqsd0c76g0' -and $_.SignatureKind -eq 'Store' } | Select-Object -First 1
if (-not $package) { throw 'Official Codex Store package not installed; real-device test not run.' }
$cli = [string](Join-Path $package.InstallLocation 'app\resources\codex.exe')
if ((Get-AuthenticodeSignature -LiteralPath $cli).Status -ne 'Valid') { throw 'Fixture CLI signature is not valid.' }
$dll = [string](Join-Path (Resolve-Path -LiteralPath $AppDirectory).Path 'GptAssistant.Windows.dll')
$assembly = [Reflection.Assembly]::LoadFrom($dll)
$trust = $assembly.GetType('GptAssistant.Windows.PublisherTrust', $true)
$verify = $trust.GetMethod('OpenVerified', [Reflection.BindingFlags]'Public,Static')
$arguments = [object[]]::new(3)
$arguments[0] = $cli; $arguments[1] = [bool]$true; $arguments[2] = [bool]$false
$handle = $verify.Invoke($null, $arguments)
if ($null -eq $handle) { throw 'Regression: official signed Store Codex CLI was rejected.' }
$handle.Dispose()
$detected = $trust.GetMethod('FindVerifiedStoreCli', [Reflection.BindingFlags]'Public,Static').Invoke($null, $null)
if (-not [string]::Equals([string]$detected, $cli, [StringComparison]::OrdinalIgnoreCase)) { throw 'Regression: installed Store CLI auto-detection failed.' }
# The desktop host is not the CLI even though it is signed by the same publisher.
$arguments[0] = [string](Join-Path $package.InstallLocation 'app\ChatGPT.exe')
$wrong = $verify.Invoke($null, $arguments)
if ($null -ne $wrong) { $wrong.Dispose(); throw 'Regression: wrong executable accepted as CLI.' }
Write-Output 'PASS installed Store Codex CLI identity and auto-detection; wrong binary rejected. No CLI execution or account access.'
