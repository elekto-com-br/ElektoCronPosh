# Helpers shared by the tests. Load them with: . $PSScriptRoot/TestHelpers.ps1

$script:ModuleManifestPath = Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'ElektoCronPosh.psd1'

# The system shell, under the name 'shell' in every test schedule
$script:ShellPath = if ($IsWindows) { $env:ComSpec } else { '/bin/sh' }
$script:ShellExecutable = if ($IsWindows) {
    '<Executable name="shell" path="%ComSpec%" arguments="/d /c" />'
}
else {
    '<Executable name="shell" path="/bin/sh" arguments="-c" />'
}

# The program that just waits, and how to wait N seconds with it
$script:SleeperName = if ($IsWindows) { 'ping' } else { 'sleep' }
function Get-SleepCommand([int]$Seconds) {
    if ($IsWindows) { "ping -n $($Seconds + 1) 127.0.0.1" } else { "sleep $Seconds" }
}

function New-ShellJob {
    # A <Job> that runs a command line in the system shell
    param([string]$Id, [string]$Windows, [string]$Unix, [string]$Attributes = '')

    $command = if ($IsWindows) { $Windows } else { '"' + $Unix.Replace('"', '\"') + '"' }
    $cron = if ($Attributes -match '\b(cron|every)=') { '' } else { 'cron="* * * * *"' }
    '<Job id="{0}" {3} executable="shell" arguments="{1}" {2} />' -f $Id, [Security.SecurityElement]::Escape($command), $Attributes, $cron
}

function New-TestSchedule {
    # Writes a schedule to a new directory of the TestDrive and returns its path
    param(
        [string]$Jobs = '',
        [string]$Calendars = '',
        [string]$Settings = '',
        [string]$OnFailure = '',
        [string]$Defaults = '',
        [string]$Executables = $ShellExecutable,
        [string]$Name = 'test',
        [hashtable]$Files = @{}
    )

    $directory = Join-Path $TestDrive ([guid]::NewGuid().ToString('n').Substring(0, 8))
    New-Item -ItemType Directory -Path $directory | Out-Null

    $calendarsElement = if ($Calendars) { "<Calendars>$Calendars</Calendars>" } else { '' }
    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<Schedule version="1">
  $Settings
  $OnFailure
  $Defaults
  $calendarsElement
  <Executables>$Executables</Executables>
  <Jobs>$Jobs</Jobs>
</Schedule>
"@
    $path = Join-Path $directory "$Name.xml"
    Set-Content -LiteralPath $path -Value $xml -Encoding utf8

    foreach ($file in $Files.Keys) {
        $target = Join-Path $directory $file
        New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
        Set-Content -LiteralPath $target -Value $Files[$file] -Encoding utf8
    }
    $path
}

function Get-TestLog {
    # Lines of all the logs of the schedule
    param([string]$SchedulePath, [string]$LogDirectory)

    if (-not $LogDirectory) { $LogDirectory = Join-Path (Split-Path $SchedulePath) 'logs' }
    if (-not (Test-Path $LogDirectory)) { return @() }
    @(Get-ChildItem -LiteralPath $LogDirectory -Filter '*.log' | Get-Content)
}

# Test holidays: 2026-11-20 (Friday) and 2026-12-25 (Friday); the calendar covers 2026-01-01 to 2027-01-01
$script:TestHolidays = @"
# test holidays
2026-01-01  New Year's Day
2026-11-20  Black Consciousness Day
2026-12-25  Christmas Day
2027-01-01  New Year's Day
"@

# The Brazilian national holidays that come with the module
$script:NationalHolidays = Get-Content (Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'Examples' 'complete' 'calendars' 'br-national.txt') -Raw

# A PID that no process has
$script:NobodyId = 2147483000

function Get-TestStatePath([string]$SchedulePath, [string]$Child) {
    $name = [IO.Path]::GetFileNameWithoutExtension($SchedulePath)
    [IO.Path]::Combine((Split-Path $SchedulePath), 'state', $name, $Child)
}

function Get-TestState([string]$SchedulePath) {
    Get-Content (Get-TestStatePath $SchedulePath 'state.json') -Raw | ConvertFrom-Json -AsHashtable -DateKind String
}

function Add-TestHistory {
    # Writes to the history what an executor would
    param([string]$SchedulePath, [string]$Id, [datetime]$Due, [string]$Status = 'Succeeded', [string]$Reason, [string]$RunId = [guid]::NewGuid().ToString('n').Substring(0, 12),
        [string]$Message = 'test')

    $now = (Get-Date).ToString('s')
    $path = Get-TestStatePath $SchedulePath "history/$Id.jsonl"
    New-Item -ItemType Directory (Split-Path $path) -Force | Out-Null
    $entry = [ordered]@{
        RunId = $RunId; Job = $Id; Due = $Due.ToString('s'); Started = $now; Ended = $now
        Seconds = 1; Status = $Status; Reason = $(if ($Reason) { $Reason }); ExitCode = 0; Attempts = 1; Manual = $false; Message = $Message
    }
    Add-Content -LiteralPath $path -Value ($entry | ConvertTo-Json -Compress) -Encoding utf8
}

function Add-TestRunRecord {
    # Writes the record of a run in progress
    param([string]$SchedulePath, [string]$Id, [hashtable]$Values = @{})

    $record = @{
        RunId = [guid]::NewGuid().ToString('n').Substring(0, 12); Job = $Id; Due = '2026-10-06T10:00:00'; Started = '2026-10-06T10:00:01'; Manual = $false
        ExecutorId = $NobodyId; ExecutorStart = 'x'; Attempt = 1; ProgramId = $null; ProgramStart = $null; Deadline = $null; Interrupted = $false
    }
    foreach ($key in $Values.Keys) { $record[$key] = $Values[$key] }
    $path = Get-TestStatePath $SchedulePath "running/$Id.$($record.RunId).json"
    New-Item -ItemType Directory (Split-Path $path) -Force | Out-Null
    $record | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding utf8
    $path
}

function Get-TestProcessStart([int]$Id) {
    InModuleScope ElektoCronPosh -Parameters @{ Id = $Id } { param($Id) Get-CronProcessStart $Id }
}

function Start-TestSleeper([int]$Seconds) {
    # A program that just waits, started by this process
    $name, $arguments = (Get-SleepCommand $Seconds) -split ' ', 2
    $info = [Diagnostics.ProcessStartInfo]::new($name, $arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    [Diagnostics.Process]::Start($info)
}
