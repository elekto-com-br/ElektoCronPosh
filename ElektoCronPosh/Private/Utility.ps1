function Get-CronFullPath {
    # Absolute path from PowerShell's current location (not the process's)
    param([Parameter(Mandatory)][string]$Path)

    try { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) }
    catch {
        # A disk that is not there, for now: from here on, it is a file that is not there
        if ([IO.Path]::IsPathFullyQualified($Path)) { return [IO.Path]::GetFullPath($Path) }
        throw (Get-CronErrorMessage $_)
    }
}

function Join-CronPath {
    # Join-Path fails when the disk is not there, even just to put two names together
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Child)

    [IO.Path]::GetFullPath([IO.Path]::Combine($Path, $Child))
}

function Resolve-CronPath {
    # Resolves a path from a schedule file: expands %VARIABLE% and, if relative, starts from the
    # directory of the file itself
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$BasePath)

    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    if ([IO.Path]::IsPathRooted($expanded)) {
        return [IO.Path]::GetFullPath($expanded)
    }
    [IO.Path]::GetFullPath([IO.Path]::Combine($BasePath, $expanded))
}

function ConvertTo-CronPwshLiteral {
    # PowerShell single-quoted string. PowerShell takes the typographic quotes for quotes, too
    param([string]$Value)

    "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Value) + "'"
}

function ConvertTo-CronWindowsArgument {
    # One argument on the Windows command line, with the quote and backslash rules of
    # CommandLineToArgvW
    param([string]$Value)

    if ($Value -and $Value -notmatch '[\s"]') { return $Value }

    $builder = [Text.StringBuilder]::new('"')
    $backslashes = 0
    foreach ($char in $Value.ToCharArray()) {
        if ($char -eq [char]'\') {
            $backslashes++
            continue
        }
        if ($char -eq [char]'"') {
            [void]$builder.Append([char]'\', 2 * $backslashes + 1)
        }
        elseif ($backslashes -gt 0) {
            [void]$builder.Append([char]'\', $backslashes)
        }
        $backslashes = 0
        [void]$builder.Append($char)
    }
    if ($backslashes -gt 0) { [void]$builder.Append([char]'\', 2 * $backslashes) }
    [void]$builder.Append([char]'"')
    $builder.ToString()
}

# Dates and times always go to the log and to the state in the same form, whatever the culture of the
# machine: in a custom format, ':' is the time separator of the culture, and the year is that of its calendar
$script:CronStamp = 'yyyy-MM-ddTHH:mm:ss'

function Format-CronTime {
    param([Parameter(Mandatory)][datetime]$Time, [string]$Format = 'yyyy-MM-dd HH:mm')

    $Time.ToString($Format, [cultureinfo]::InvariantCulture)
}

function Format-CronStamp {
    # A date and time from the state files, for a message: without the seconds if they are zero
    param([string]$Stamp)

    $Stamp.Replace('T', ' ') -replace ':00$', ''
}

function ConvertTo-CronDateTime {
    # A date and time from the state files; $null if it is not one
    param($Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value }

    $result = [datetime]::MinValue
    $formats = [string[]]@($script:CronStamp, 'yyyy-MM-ddTHH:mm', 'yyyy-MM-dd')
    if ([datetime]::TryParseExact([string]$Value, $formats, [cultureinfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$result)) {
        return $result
    }
    $null
}

function Format-CronDuration {
    param([timespan]$Duration)

    if ($Duration.TotalDays -ge 1) { return $Duration.ToString('d\.hh\:mm\:ss', [cultureinfo]::InvariantCulture) }
    $Duration.ToString('hh\:mm\:ss\.f', [cultureinfo]::InvariantCulture)
}

function Get-CronMinute {
    # The minute, without seconds
    param([datetime]$Time)

    [datetime]::new($Time.Year, $Time.Month, $Time.Day, $Time.Hour, $Time.Minute, 0)
}

function Get-CronUptime {
    # For how long the machine has been up. And not when it started, which depends on the clock being right
    [timespan]::FromMilliseconds([Environment]::TickCount64)
}

function Get-CronWaitEnd {
    # When the waitAfterBoot of the schedule ends; $null if it is over, or if there is none
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][datetime]$Now)

    $left = $Schedule.WaitAfterBoot - (Get-CronUptime)
    if ($left -gt [timespan]::Zero) { $Now + $left } else { $null }
}

function Get-CronSilence {
    # For how long the scheduler could have been called, and was not. The time the machine was off, and that of the
    # waitAfterBoot, do not count
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][datetime]$LastCall, [Parameter(Mandatory)][datetime]$Now)

    $silence = $Now - $LastCall
    $able = (Get-CronUptime) - $Schedule.WaitAfterBoot
    $silence -lt $able ? $silence : $able
}

function Get-CronAccount {
    if ($IsWindows) { return [Security.Principal.WindowsIdentity]::GetCurrent().Name }
    [Environment]::UserName
}

function Get-CronErrorMessage {
    # The message that matters: that of the .NET exception, without PowerShell's wrapping
    param([Parameter(Mandatory)][Management.Automation.ErrorRecord]$ErrorRecord)

    $exception = $ErrorRecord.Exception
    while ($exception -is [Management.Automation.MethodInvocationException] -and $exception.InnerException) {
        $exception = $exception.InnerException
    }
    $exception.Message
}

function Get-CronPwshPath {
    # The pwsh that is running, so that the executor uses the same version as the scheduler
    $candidate = Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')
    if ([IO.File]::Exists($candidate)) { return $candidate }

    $command = Get-Command -Name pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }

    throw 'pwsh was not found, neither in $PSHOME nor in the PATH.'
}

function Get-CronModuleReference {
    # By name, if the module is installed in a PSModulePath directory (so that an update takes effect
    # without registering the task again); by manifest, if it is being used straight from a folder
    $installed = Get-Module -ListAvailable -Name 'ElektoCronPosh' |
        Where-Object { $_.ModuleBase -eq $script:ModuleRoot }
    if ($installed) { return 'ElektoCronPosh' }
    $script:ModuleManifest
}

function Import-CronCompanion {
    # Loads one of the optional modules, only when the schedule asks for what it does
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][version]$MinimumVersion, [Parameter(Mandatory)][string]$Purpose)

    if (Get-Module -Name $Name | Where-Object Version -GE $MinimumVersion) { return }
    try {
        Import-Module -Name $Name -MinimumVersion $MinimumVersion -ErrorAction Stop -Verbose:$false
    }
    catch {
        throw ("$Purpose the $Name module, $MinimumVersion or later, and it could not be loaded by $(Get-CronAccount). " +
            "Install it with: Install-PSResource $Name -Repository PSGallery -Scope AllUsers. ($(Get-CronErrorMessage $_))")
    }
}
