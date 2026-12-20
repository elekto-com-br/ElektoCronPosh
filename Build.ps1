<#
.SYNOPSIS
Validates the module, runs the tests and stages the files that go to the PowerShell Gallery.

.DESCRIPTION
The PowerShell equivalent of "does it compile and pass": every script is parsed for syntax errors,
the manifest is validated (and must have the release notes of its version), PSScriptAnalyzer runs (when
installed) and the Pester tests run (when Pester 6 or later is installed). If everything passes, the
package is staged at ./out/ElektoCronPosh, with all the functions in a single .psm1, and tried in a clean
process: every function in the manifest is exported and has its help, and the sample schedule runs a job,
from the scheduler to the history. It is then ready for Publish-PSResource.

Used by the GitHub workflows; can also be run locally before committing or tagging.

.PARAMETER ExpectedVersion
When given (the publish workflow passes the tag version), fails unless the manifest declares this
version.

.PARAMETER SkipTests
Does not run the Pester tests.

.PARAMETER StageOnly
Only checks the syntax and the manifest, and stages the package. It runs nothing but this script and
PowerShell itself: no analyzer, no Pester, no other module. The publish workflow builds so the package it
publishes, away from the tools of the tests.

.EXAMPLE
./Build.ps1

.EXAMPLE
./Build.ps1 -ExpectedVersion 1.0.0
#>
param (
    [string]$ExpectedVersion,
    [switch]$SkipTests,
    [switch]$StageOnly
)

$ErrorActionPreference = 'Stop'
$moduleName = 'ElektoCronPosh'
$source = Join-Path $PSScriptRoot $moduleName
$manifestPath = Join-Path $source "$moduleName.psd1"
$packageFiles = @("$moduleName.psd1", "$moduleName.Format.ps1xml", 'Schemas', 'Examples', 'en-US')

# 1. Syntax: parse every PowerShell file
$scripts = Get-ChildItem -Path $PSScriptRoot -Recurse -Include '*.ps1', '*.psm1', '*.psd1' |
    Where-Object { $_.FullName -notmatch '[\\/](out|\.git)[\\/]' }
$syntaxErrors = foreach ($script in $scripts) {
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$null, [ref]$parseErrors) | Out-Null
    $parseErrors | ForEach-Object { "$($script.Name):$($_.Extent.StartLineNumber): $($_.Message)" }
}
if ($syntaxErrors) { throw "Syntax errors:`n$($syntaxErrors -join "`n")" }
Write-Host "Syntax OK ($($scripts.Count) files)."

# 2. Manifest, version against the tag, and the notes of that version. The release job of publish.yml takes
#    the section '## <version>' of ReleaseNotes, by this same pattern, after the publish to the Gallery,
#    which cannot be undone; so a section missing or empty fails here, on every build, before the tag.
$manifest = Test-ModuleManifest -Path $manifestPath
if ($ExpectedVersion -and $manifest.Version.ToString() -ne $ExpectedVersion) {
    throw "Tag means version '$ExpectedVersion', but the manifest declares '$($manifest.Version)'. Set them to the same value and re-tag."
}
$notesPattern = '(?ms)^## ' + [regex]::Escape($manifest.Version.ToString()) + '[ \t]*\r?\n(.*?)(?=^## |\z)'
if (-not [regex]::Match([string]$manifest.ReleaseNotes, $notesPattern).Groups[1].Value.Trim()) {
    throw "The manifest has no notes for $($manifest.Version) in ReleaseNotes, under '## $($manifest.Version)', where the release takes them from."
}
Write-Host "Manifest OK (version $($manifest.Version), with its release notes)."

# 3. Static analysis: errors fail the build, warnings are only shown. The internal functions need no
#    ShouldProcess: the public ones ask. In the tests, Pester's blocks share variables in ways the analyzer
#    cannot follow. The BOM only matters to Windows PowerShell, which is not supported.
if ($StageOnly) {
    Write-Host 'Only staging (-StageOnly): no static analysis, no tests.'
}
elseif (Get-Module -ListAvailable PSScriptAnalyzer) {
    $common = @{ Recurse = $true; Severity = 'Error', 'Warning' }
    $findings = @(
        foreach ($path in "$moduleName.psd1", "$moduleName.psm1", 'Public') {
            Invoke-ScriptAnalyzer -Path (Join-Path $source $path) @common -ExcludeRule PSUseBOMForUnicodeEncodedFile
        }
        Invoke-ScriptAnalyzer -Path (Join-Path $source 'Private') @common -ExcludeRule PSUseBOMForUnicodeEncodedFile,
        PSUseShouldProcessForStateChangingFunctions
        Invoke-ScriptAnalyzer -Path $PSCommandPath @common -ExcludeRule PSAvoidUsingWriteHost
        Invoke-ScriptAnalyzer -Path (Join-Path $PSScriptRoot 'Tests') @common -ExcludeRule PSUseBOMForUnicodeEncodedFile,
        PSUseShouldProcessForStateChangingFunctions, PSUseDeclaredVarsMoreThanAssignments, PSReviewUnusedParameter,
        PSAvoidUsingConvertToSecureStringWithPlainText
    )
    if ($findings) { $findings | Format-Table -AutoSize RuleName, Severity, ScriptName, Line, Message | Out-String | Write-Host }
    $analyzerErrors = @($findings | Where-Object Severity -EQ 'Error')
    if ($analyzerErrors) { throw "PSScriptAnalyzer found $($analyzerErrors.Count) error(s)." }
    Write-Host 'PSScriptAnalyzer OK.'
}
else {
    Write-Warning 'PSScriptAnalyzer not installed; skipping static analysis.'
}

# 4. Tests, on the source
if ($StageOnly) { }
elseif ($SkipTests) {
    Write-Warning 'Skipping the tests (-SkipTests).'
}
elseif ($pester = Get-Module -ListAvailable Pester | Where-Object Version -GE '6.0' | Sort-Object Version -Descending | Select-Object -First 1) {
    Import-Module $pester -Force
    $configuration = New-PesterConfiguration
    $configuration.Run.Path = Join-Path $PSScriptRoot 'Tests'
    $configuration.Run.PassThru = $true
    $configuration.Output.Verbosity = 'Normal'
    $result = Invoke-Pester -Configuration $configuration
    if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') { throw "Tests failed: $($result.FailedCount) of $($result.TotalCount)." }
    Write-Host "Tests OK ($($result.PassedCount) passed, Pester $($pester.Version))."
}
else {
    Write-Warning 'Pester 6 or later not installed; skipping the tests.'
}

# 5. Stage the package. Its .psm1 holds every function, in the order the source loader dot-sources them:
#    one file loads faster than many, which counts for what is started every few minutes.
$outDir = Join-Path $PSScriptRoot 'out' $moduleName
if (Test-Path -LiteralPath $outDir) { Remove-Item -LiteralPath $outDir -Recurse -Force }
New-Item -ItemType Directory -Path $outDir | Out-Null
foreach ($file in $packageFiles) { Copy-Item -Path (Join-Path $source $file) -Destination $outDir -Recurse }
foreach ($file in 'LICENSE', 'README.md') { Copy-Item -Path (Join-Path $PSScriptRoot $file) -Destination $outDir }
# What running the sample in place leaves behind
foreach ($example in 'complete', 'quick-start') {
    foreach ($folder in 'logs', 'state') {
        $leftover = Join-Path $outDir 'Examples' $example $folder
        if (Test-Path -LiteralPath $leftover) { Remove-Item -LiteralPath $leftover -Recurse -Force }
    }
}
$merged = foreach ($folder in 'Private', 'Public') {
    foreach ($script in Get-ChildItem -Path (Join-Path $source $folder) -Filter '*.ps1') {
        # The blank line keeps the region comment apart from the help comment that opens the file:
        # glued together, PowerShell reads them as one comment and the function loses its help
        "#region $folder/$($script.Name)"
        ''
        [IO.File]::ReadAllText($script.FullName).TrimEnd()
        '#endregion'
        ''
    }
}
[IO.File]::WriteAllLines((Join-Path $outDir "$moduleName.psm1"), [string[]]$merged, [Text.UTF8Encoding]::new($false))
Write-Host "Package staged at $outDir."
if ($StageOnly) { return }

# 6. Try the package in a clean process: exports, help, and a job of the sample from end to end
pwsh -NoProfile -NonInteractive -Command {
    param($Manifest, $Name)
    $ErrorActionPreference = 'Stop'
    Import-Module $Manifest -Force
    $functions = (Import-PowerShellDataFile $Manifest).FunctionsToExport
    $missing = $functions | Where-Object { -not (Get-Command $_ -Module $Name -ErrorAction SilentlyContinue) }
    if ($missing) { throw "Not exported: $($missing -join ', ')" }
    $withoutHelp = $functions | Where-Object { -not (Get-Help $_).Description }
    if ($withoutHelp) { throw "No help in the package for: $($withoutHelp -join ', ')" }

    $sample = Join-Path ([IO.Path]::GetTempPath()) "$Name-$PID"
    Copy-Item (Join-Path (Split-Path $Manifest) 'Examples' 'complete') $sample -Recurse
    try {
        $schedule = Join-Path $sample 'schedule.xml'
        if (-not (Test-CronSchedule $schedule)) { throw 'The sample schedule is not valid.' }
        if (-not (Test-CronSchedule (New-CronSchedule (Join-Path $sample 'new')))) { throw 'The schedule of New-CronSchedule is not valid.' }
        $dispatch = Invoke-CronScheduler $schedule -Now (Get-Date).Date.AddHours(12) | Where-Object Id -EQ heartbeat
        Wait-Process -Id $dispatch.ExecutorId -Timeout 60 -ErrorAction SilentlyContinue
        $result = (Get-CronJob $schedule heartbeat).LastResult
        if ($result -ne 'Succeeded') { throw "The heartbeat of the sample ended as '$result'.`n$(Get-Content (Join-Path $sample 'logs' '*.log') -Raw)" }
    }
    finally {
        Remove-Item -LiteralPath $sample -Recurse -Force
    }
} -args (Join-Path $outDir "$moduleName.psd1"), $moduleName
if ($LASTEXITCODE -ne 0) { throw 'The check of the package failed.' }
Write-Host 'Package OK.'
