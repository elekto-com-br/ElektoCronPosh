# Daily log, one file per schedule: <logDirectory>\<schedule-name>-yyyymmdd.log
#
# The scheduler and the executors of all jobs write to the same file, each from its own process. Every
# write opens the file for exclusive writing and, if it is busy, tries again shortly after, so that
# lines from different processes never mix.
#
# On Windows, others can read the file meanwhile. On other systems, .NET only locks out other writers when
# nothing is shared, and two of them would write over each other; readers such as tail ignore the lock.
#
# Levels: INFO, WARN and ERROR for the life cycle; OUT and ERR for the standard output and the standard
# error of the program.

# A log that cannot be written (a missing drive, a server that does not answer, a full disk) must not stop or
# slow down the jobs: after a failure, this process leaves it alone for a minute. What went wrong goes to the
# state, for Get-CronStatus to tell
$script:CronLogProblem = $null
$script:CronLogRetryAt = 0

function Format-CronLogLine {
    param([string]$Level, [string]$JobId, [string]$Message)

    $job = if ($JobId) { " [$JobId]" } else { '' }
    '{0} {1,-5} [{2,6}]{3} {4}' -f (Format-CronTime (Get-Date) 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $PID, $job, $Message
}

function Get-CronLogPath {
    # The log of the day
    param([Parameter(Mandatory)]$Schedule, [datetime]$Date = (Get-Date))

    Join-CronPath $Schedule.LogDirectory "$($Schedule.Name)-$(Format-CronTime $Date 'yyyyMMdd').log"
}

function Add-CronLogLine {
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string[]]$Line)

    $file = Get-CronLogPath $Schedule
    $share = $IsWindows ? [IO.FileShare]::Read : [IO.FileShare]::None
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Line -join [Environment]::NewLine) + [Environment]::NewLine)

    if ([Environment]::TickCount64 -lt $script:CronLogRetryAt) { return }
    for ($attempt = 1; ; $attempt++) {
        try {
            if (-not [IO.Directory]::Exists($Schedule.LogDirectory)) {
                # Without a schedule to say where the log goes, a directory is not made up for it
                if ($Schedule.Fallback) { return }
                [void][IO.Directory]::CreateDirectory($Schedule.LogDirectory)
            }
            $stream = [IO.FileStream]::new($file, [IO.FileMode]::Append, [IO.FileAccess]::Write, $share)
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            $script:CronLogProblem = $null
            return
        }
        catch {
            if ($attempt -lt 200 -and (Test-CronSharingViolation $_.Exception)) {
                Start-Sleep -Milliseconds (Get-Random -Minimum 5 -Maximum 30)
                continue
            }
            $script:CronLogProblem = "The log '$file' could not be written: $(Get-CronErrorMessage $_)"
            $script:CronLogRetryAt = [Environment]::TickCount64 + 60000
            Write-Warning $script:CronLogProblem
            return
        }
    }
}

function Write-CronLog {
    param(
        [Parameter(Mandatory)]$Schedule,
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OUT', 'ERR')][string]$Level = 'INFO',
        [string]$JobId
    )

    $lines = foreach ($text in $Message) { Format-CronLogLine -Level $Level -JobId $JobId -Message $text }
    foreach ($line in $lines) { Write-Verbose $line }
    if ($Schedule.DryRun) { return }
    Add-CronLogLine -Schedule $Schedule -Line $lines
}

function Remove-CronOldLog {
    # Deletes the logs of this schedule older than logRetentionDays (zero keeps them all)
    param([Parameter(Mandatory)]$Schedule, [datetime]$Today = (Get-Date))

    if ($Schedule.LogRetentionDays -le 0) { return }
    if (-not [IO.Directory]::Exists($Schedule.LogDirectory)) { return }

    $limit = $Today.Date.AddDays(-$Schedule.LogRetentionDays)
    $pattern = '^' + [regex]::Escape($Schedule.Name) + '-(\d{8})$'
    foreach ($file in Get-ChildItem -LiteralPath $Schedule.LogDirectory -Filter '*.log' -File) {
        if ($file.BaseName -notmatch $pattern) { continue }
        $date = [datetime]::ParseExact($Matches[1], 'yyyyMMdd', [cultureinfo]::InvariantCulture)
        if ($date -ge $limit) { continue }
        try {
            Remove-Item -LiteralPath $file.FullName -ErrorAction Stop
            Write-CronLog -Schedule $Schedule -Message "Log '$($file.Name)' deleted (older than $($Schedule.LogRetentionDays) days)."
        }
        catch {
            Write-CronLog -Schedule $Schedule -Level WARN -Message "Could not delete the log '$($file.Name)': $($_.Exception.Message)"
        }
    }
}
