# Failure notices: what OnFailure asks for.
#
# The program of a job can report its own errors; these notices are for what it cannot: it was killed for
# taking too long, it never started, the machine restarted in the middle, the scheduler was not called.
#
# The same failure of the same job (for ExitCode, with the same code) is notified once per repeatInterval,
# or again after the job succeeds; that of an included file, or again after it comes back.
# A notice that could not be sent goes to the log, and does not count as sent.
#
# The executor of a job notifies its failure. For what the scheduler finds, another process does it: a
# slow mail server would hold the call, and with it the next ones.

$script:CronMailVersion = [version]'2.0.0'

function Edit-CronNoticeLog {
    # Reads, changes and writes notices.json, one process at a time. Edit gets the table of notices, by
    # key, and returns $true if it changed something
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][scriptblock]$Edit)

    $path = Get-CronStatePath $Schedule 'notices.json'
    $stream = Open-CronExclusive -Path $path -Wait ([timespan]::FromSeconds(5))
    if (-not $stream) { throw "'$path' is in use by another program." }
    try {
        $table = $null
        $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false), $false, 4096, $true)
        $text = $reader.ReadToEnd()
        try { if ($text) { $table = $text | ConvertFrom-Json -AsHashtable -DateKind String } } catch { Write-Verbose "'$path' is unreadable and was started over." }
        if ($table -isnot [Collections.IDictionary]) { $table = @{} }

        if (& $Edit $table) {
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($table | ConvertTo-Json -Depth 4))
            $stream.SetLength(0)
            $stream.Write($bytes, 0, $bytes.Length)
        }
    }
    finally {
        $stream.Dispose()
    }
}

function Clear-CronNotice {
    # It went well again (the job succeeded, the included file came back): the next failure is news. About is
    # how the keys of the notices begin: the id of the job, or /Include/ and the path of the file
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$About)

    if (-not $Schedule.OnFailure -or $Schedule.DryRun) { return }
    $start = ($About | ConvertTo-Json).TrimEnd('"')
    $text = Read-CronText (Get-CronStatePath $Schedule 'notices.json')
    if (-not $text -or -not $text.Contains($start)) { return }
    Edit-CronNoticeLog -Schedule $Schedule -Edit {
        param($table)
        $keys = @($table.psbase.Keys | Where-Object { $_ -eq $About -or $_.StartsWith("$About/") })
        foreach ($key in $keys) { $table.Remove($key) }
        $keys.Count -gt 0
    }
}

function Select-CronNotice {
    # Those that are due, marked as sent. Each one gets how many like it were held back since the last
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in the script block.')]
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][object[]]$Notices, [datetime]$Now = (Get-Date))

    $selected = [Collections.Generic.List[object]]::new()
    Edit-CronNoticeLog -Schedule $Schedule -Edit {
        param($table)
        foreach ($notice in $Notices) {
            $entry = $table[$notice.Key]
            $last = ConvertTo-CronDateTime $entry.Last
            if ($last -and $last -le $Now -and $Now - $last -lt $Schedule.OnFailure.RepeatInterval) {
                $entry.HeldBack = 1 + $entry.HeldBack
                continue
            }
            $notice.HeldBack = [int]$entry.HeldBack
            $table[$notice.Key] = @{ Last = Format-CronTime $Now $script:CronStamp; HeldBack = 0 }
            $selected.Add($notice)
        }
        $true
    }
    $selected
}

function Get-CronFailureCount {
    # How many runs of the job failed since the last one that succeeded, as far as the history goes
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$JobId)

    $count = 0
    foreach ($run in Read-CronHistory -Schedule $Schedule -JobId $JobId) {
        if ($run.Status -eq 'Succeeded') { $count = 0 }
        elseif ($run.Status -eq 'Failed' -and -not $run.Manual) { $count++ }
    }
    $count
}

function Send-CronNotice {
    <#
    .SYNOPSIS
    Notifies the failures given, as OnFailure says. Never throws: what goes wrong goes to the log.

    .DESCRIPTION
    Each notice is a table with JobId (empty for what is not about a job), Reason, Message, Due and
    ExitCode. Several with the same reason, found by the same call of the scheduler, go out as one.
    #>
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Notices)

    $onFailure = $Schedule.OnFailure
    if (-not $onFailure -or $Schedule.DryRun) { return }
    $wanted = @($Notices | Where-Object { $_.Reason -in $onFailure.Reasons })
    if ($wanted.Count -eq 0) { return }

    foreach ($notice in $wanted) {
        if ($notice.Key) { continue }
        $notice.Key = "$($notice.JobId)/$($notice.Reason)"
        # Another code is another failure: one that the program told by itself must not silence one that it did not
        if ($notice.Reason -eq 'ExitCode') { $notice.Key += "/$($notice.ExitCode)" }
    }
    try {
        $due = @(Select-CronNotice -Schedule $Schedule -Notices $wanted)
    }
    catch {
        # Better to repeat a notice than to lose it
        Write-CronLog -Schedule $Schedule -Level WARN -Message "The notices already sent could not be looked up: $(Get-CronErrorMessage $_)"
        $due = $wanted
    }

    $log = Get-CronLogPath $Schedule
    foreach ($group in $due | Group-Object { $_.Reason }) {
        $members = @($group.Group)
        $ids = @($members | ForEach-Object { $_.JobId } | Where-Object { $_ } | Select-Object -Unique)
        $subject = if ($ids.Count -eq 0) { 'schedule' } elseif ($ids.Count -le 3) { $ids -join ', ' } else { "$($ids.Count) jobs" }
        $lines = foreach ($notice in $members) {
            $prefix = if ($notice.JobId) { "Job $($notice.JobId): " } else { '' }
            $suffix = if ($notice.HeldBack) { " ($($notice.HeldBack) more like this since the last notice.)" } else { '' }
            "$prefix$($notice.Message)$suffix"
        }
        $sent = $true

        if ($onFailure.Run) {
            $environment = @{
                ELEKTOCRON_SCHEDULE       = $Schedule.Path
                ELEKTOCRON_REASON         = $group.Name
                ELEKTOCRON_MESSAGE        = $lines -join [Environment]::NewLine
                ELEKTOCRON_JOB_ID         = $ids -join ' '
                ELEKTOCRON_SCHEDULED_TIME = if ($members.Count -eq 1) { $members[0].Due } else { '' }
                ELEKTOCRON_EXIT_CODE      = if ($members.Count -eq 1) { $members[0].ExitCode } else { '' }
                ELEKTOCRON_FAILURES       = ''
                ELEKTOCRON_LOG            = $log
            }
            try {
                if ($members.Count -eq 1 -and $ids) { $environment.ELEKTOCRON_FAILURES = Get-CronFailureCount -Schedule $Schedule -JobId $ids[0] }
                $sent = (Invoke-CronJobAttempt -Schedule $Schedule -Job $onFailure.Run -Environment $environment).Succeeded
            }
            catch {
                $sent = $false
                Write-CronLog -Schedule $Schedule -JobId OnFailure -Level ERROR -Message "The program could not be run: $(Get-CronErrorMessage $_)"
            }
        }

        if ($onFailure.Mail) {
            $body = @($lines) + '' + @(
                "Machine:  $([Environment]::MachineName)"
                "Account:  $(Get-CronAccount)"
                "Schedule: $($Schedule.Path)"
                "Log:      $log"
            )
            $mail = @{ Subject = "[ElektoCron] $([Environment]::MachineName), $($Schedule.Name): $subject ($($group.Name))"; Body = $body -join [Environment]::NewLine }
            if ($onFailure.Mail.To) { $mail.To = $onFailure.Mail.To }
            if ($onFailure.Mail.Account) { $mail.Account = $onFailure.Mail.Account }
            try {
                Import-CronCompanion -Name ElektoMailPosh -MinimumVersion $script:CronMailVersion -Purpose 'The Mail of OnFailure needs'
                Send-Mail @mail -ErrorAction Stop -WarningAction SilentlyContinue
                Write-CronLog -Schedule $Schedule -JobId OnFailure -Message "Email sent: $subject ($($group.Name))."
            }
            catch {
                $sent = $false
                Write-CronLog -Schedule $Schedule -JobId OnFailure -Level ERROR -Message "The email about $subject ($($group.Name)) was not sent: $(Get-CronErrorMessage $_)"
            }
        }

        if (-not $sent) {
            # The next failure like this one tries again
            try {
                Edit-CronNoticeLog -Schedule $Schedule -Edit {
                    param($table)
                    foreach ($notice in $members) { $table.Remove($notice.Key) }
                    $true
                }
            }
            catch {
                Write-CronLog -Schedule $Schedule -Level WARN -Message "The notice that was not sent counts as sent: $(Get-CronErrorMessage $_)"
            }
        }
    }
}

function Start-CronNotice {
    # Hands over to another process what the scheduler found, and what an earlier one left. Never throws
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Notices)

    if (-not $Schedule.OnFailure -or $Schedule.DryRun) { return }
    $wanted = @($Notices | Where-Object { $_.Reason -in $Schedule.OnFailure.Reasons })
    try {
        $outbox = Get-CronStatePath $Schedule 'outbox'
        # The name puts them in order
        if ($wanted) { Write-CronJson -Path (Join-CronPath $outbox "$([datetime]::UtcNow.Ticks).$(New-CronRunId).json") -Data $wanted }
        if (-not [IO.Directory]::Exists($outbox) -or [IO.Directory]::GetFiles($outbox, '*.json').Count -eq 0) { return }
        [void](Start-CronPwsh -Schedule $Schedule -Command ('& (Get-Module ElektoCronPosh) {{ Send-CronOutbox -Path {0} }}' -f
                (ConvertTo-CronPwshLiteral $Schedule.Path)))
    }
    catch {
        Write-CronLog -Schedule $Schedule -Level ERROR -Message "The failures could not be notified: $(Get-CronErrorMessage $_)"
    }
}

function Send-CronOutbox {
    # What the process started by Start-CronNotice does. Each file leaves the outbox only after it was dealt
    # with: if this process does not get there, the next call of the scheduler starts another
    param([Parameter(Mandatory)][string]$Path)

    $schedule = $null
    $lock = $null
    try {
        $schedule = Import-CronSchedule -Path $Path
        $lock = Open-CronExclusive -Path (Get-CronStatePath $schedule 'outbox.lock') -Wait ([timespan]::FromMinutes(2))
        if (-not $lock) { return }
        foreach ($file in [IO.Directory]::GetFiles((Get-CronStatePath $schedule 'outbox'), '*.json') | Sort-Object) {
            $text = Read-CronText $file
            $notices = @(try { $text | ConvertFrom-Json -AsHashtable -DateKind String } catch { $null }) | Where-Object { $_ -is [Collections.IDictionary] }
            if ($notices) { Send-CronNotice -Schedule $schedule -Notices @($notices) }
            else { Write-CronLog -Schedule $schedule -Level WARN -Message "A file with failures to notify was damaged, and they were not told: '$file'." }
            [IO.File]::Delete($file)
        }
    }
    catch {
        $where = $schedule ?? (Get-CronFallbackSchedule -Path $Path)
        Write-CronLog -Schedule $where -Level ERROR -Message "The failures could not be notified now; the next call tries again. $(Get-CronErrorMessage $_)"
    }
    finally {
        if ($lock) { $lock.Dispose() }
    }
}
