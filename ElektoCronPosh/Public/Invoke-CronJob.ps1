<#
.SYNOPSIS
Runs a job of the schedule now, waiting for it to end.

.DESCRIPTION
This is the executor the scheduler starts for each job, and also the way to run a job by hand, outside
its time, with the same command, timeout, retries and log as the scheduled run.

- Timeout: when the time is up, the process is killed along with the processes under it, and the
  attempt counts as a failure.
- Retries: an attempt that ends with a code outside successExitCodes (or by timeout) is repeated up to
  retries times, with retryInterval between them.
- Overlap: with allowOverlap false (the default), if the previous run of the same job is still going,
  this one is skipped and the log says so.
- Output: the standard output and the standard error of the program go to the log as they happen.
- Environment: the program gets ELEKTOCRON_SCHEDULE, ELEKTOCRON_JOB_ID, ELEKTOCRON_SCHEDULED_TIME,
  ELEKTOCRON_ATTEMPT and ELEKTOCRON_DEADLINE, the local time when this attempt will be killed.
- History: the end of the run goes to the history (see Get-CronHistory).

A manual run ignores the cron expression or the interval, the calendar condition and whether the job is enabled: running
by hand is the decision of whoever ran it. For the same reason, its failure does not trigger OnFailure. It
has to be done by the account that runs the scheduler, if there is one already. From any other account, ask
the scheduler for a run with Request-CronJob.

.PARAMETER Path
The schedule file.

.PARAMETER Id
The id of the job.

.PARAMETER ScheduledTime
The time the run refers to, passed on to the program in ELEKTOCRON_SCHEDULED_TIME. Now, when omitted.

.EXAMPLE
Invoke-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export -Verbose

Runs the nightly-export job now, showing on the console what goes to the log.
#>
function Invoke-CronJob {
    [CmdletBinding()]
    [OutputType('ElektoCron.JobResult')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Mandatory, Position = 1)]
        [string]$Id,

        [datetime]$ScheduledTime,

        # Given by the scheduler, which looks for it afterwards to know that the run began
        [Parameter(DontShow)]
        [string]$RunId,

        # Given by the scheduler: who asked for the run, with Request-CronJob
        [Parameter(DontShow)]
        [string]$RequestedBy
    )

    $scheduled = [bool]$RunId
    if (-not $RunId) { $RunId = New-CronRunId }

    $fullPath = Get-CronFullPath $Path
    try {
        $schedule = Import-CronSchedule -Path $fullPath
    }
    catch {
        if ($scheduled) {
            # The scheduler sees that the run did not begin, and starts another executor
            Write-CronLog -Schedule (Get-CronFallbackSchedule -Path $fullPath) -JobId $Id -Level ERROR -Message "The schedule cannot be used, the job did not run. $(Get-CronErrorMessage $_)"
        }
        throw
    }

    try {
        $job = Find-CronJob -Schedule $schedule -Id $Id -Exact
    }
    catch {
        if ($scheduled) { Write-CronLog -Schedule $schedule -JobId $Id -Level ERROR -Message (Get-CronErrorMessage $_) }
        throw
    }

    if (-not $PSBoundParameters.ContainsKey('ScheduledTime')) { $ScheduledTime = Get-Date }
    $log = @{ Schedule = $schedule; JobId = $job.Id }

    $summary = [ordered]@{
        PSTypeName    = 'ElektoCron.JobResult'
        Id            = $job.Id
        ScheduledTime = $ScheduledTime
        Started       = Get-Date
        Ended         = $null
        Duration      = [timespan]::Zero
        Attempts      = 0
        ExitCode      = $null
        TimedOut      = $false
        Succeeded     = $false
        Skipped       = $false
        Reason        = $null
        Message       = $null
    }
    $record = [ordered]@{
        RunId         = $RunId
        Job           = $job.Id
        Due           = Format-CronTime $ScheduledTime $script:CronStamp
        Started       = Format-CronTime $summary.Started $script:CronStamp
        Manual        = -not $scheduled
        RequestedBy   = if ($RequestedBy) { $RequestedBy } else { $null }
        ExecutorId    = $PID
        ExecutorStart = Get-CronProcessStart $PID
        Attempt       = 0
        ProgramId     = $null
        ProgramStart  = $null
        Deadline      = $null
        Interrupted   = $false
    }
    $saveHistory = {
        param([string]$Status)
        Add-CronHistory -Schedule $schedule -Entry ([ordered]@{
                RunId = $record.RunId; Job = $job.Id; Due = $record.Due; Started = $record.Started
                Ended = Format-CronTime $summary.Ended $script:CronStamp; Seconds = [Math]::Round($summary.Duration.TotalSeconds, 1)
                Status = $Status; Reason = $summary.Reason; ExitCode = $summary.ExitCode; Attempts = $summary.Attempts
                Manual = $record.Manual; RequestedBy = $record.RequestedBy; Message = $summary.Message
            })
    }

    $guard = $null
    try {
        try {
            Assert-CronAccount -Schedule $schedule -Account (Read-CronState $schedule).Account
            Merge-CronDisabled $schedule
            if (-not $job.AllowOverlap) {
                $guard = Enter-CronJobLock -Schedule $schedule -Job $job
                if ($guard.Refusal) {
                    $summary.Skipped = $true
                    $summary.Ended = Get-Date
                    $summary.Reason = 'StillRunning'
                    $summary.Message = "Skipped: $($guard.Refusal)."
                    Write-CronLog @log -Level WARN -Message "The run due $(Format-CronTime $ScheduledTime) was skipped: $($guard.Refusal), and allowOverlap is false."
                    & $saveHistory 'Skipped'
                    return [pscustomobject]$summary
                }
            }
            # From here on, this run is known to exist. Without the record, nobody could tell that the job
            # is running, and it would be started again
            Save-CronRunRecord -Schedule $schedule -Record $record
        }
        catch {
            Write-CronLog @log -Level ERROR -Message "The run due $(Format-CronTime $ScheduledTime) did not begin: $(Get-CronErrorMessage $_)"
            throw
        }

        $note = if ($job.Enabled -or ($scheduled -and -not $RequestedBy)) { '' } else { ' The job is disabled, but this run was asked for.' }
        $what = if (-not $scheduled) { "Manual run, by $(Get-CronAccount)." }
        elseif ($RequestedBy) { "Starting the run due $(Format-CronTime $ScheduledTime), requested by $RequestedBy." }
        else { "Starting the run due $(Format-CronTime $ScheduledTime)." }
        Write-CronLog @log -Message "$what$note"

        $attempts = 1 + $job.Retries
        for ($attempt = 1; $attempt -le $attempts; $attempt++) {
            $deadline = Format-CronTime (Get-Date).Add($job.Timeout) $script:CronStamp
            $environment = @{
                ELEKTOCRON_SCHEDULE       = $schedule.Path
                ELEKTOCRON_JOB_ID         = $job.Id
                ELEKTOCRON_SCHEDULED_TIME = $record.Due
                ELEKTOCRON_ATTEMPT        = $attempt
                ELEKTOCRON_DEADLINE       = $deadline
            }
            $onStarted = {
                param($programId)
                $record.Attempt = $attempt
                $record.ProgramId = $programId
                $record.ProgramStart = Get-CronProcessStart $programId
                $record.Deadline = $deadline
                try { Save-CronRunRecord -Schedule $schedule -Record $record }
                catch { Write-CronLog @log -Level WARN -Message "The record of the run could not be updated: $(Get-CronErrorMessage $_)" }
            }
            $result = Invoke-CronJobAttempt -Schedule $schedule -Job $job -Environment $environment -Attempt $attempt -Attempts $attempts -OnStarted $onStarted
            $summary.Attempts = $attempt
            $summary.ExitCode = $result.ExitCode
            $summary.TimedOut = $result.TimedOut
            $summary.Succeeded = $result.Succeeded
            $summary.Reason = $result.Reason
            $summary.Message = $result.Message
            if ($result.Succeeded) { break }
            if ($result.StillAlive) {
                if ($attempt -lt $attempts) { Write-CronLog @log -Level WARN -Message 'There will be no other attempt over a program that is still going.' }
                break
            }

            if ($attempt -lt $attempts) {
                Write-CronLog @log -Level WARN -Message "Next attempt in $(Format-CronDuration $job.RetryInterval)."
                Start-Sleep -Duration $job.RetryInterval
            }
            elseif ($attempts -gt 1) {
                $summary.Message = "All $attempts attempts failed. The last one: $($result.Message)"
                Write-CronLog @log -Level ERROR -Message "All $attempts attempts failed."
            }
        }

        $summary.Ended = Get-Date
        $summary.Duration = $summary.Ended - $summary.Started
        $outcome = if ($summary.Succeeded) { 'succeeded' } else { 'failed' }
        Write-CronLog @log -Level ($summary.Succeeded ? 'INFO' : 'ERROR') -Message "Ended, $outcome, in $(Format-CronDuration $summary.Duration)."

        try {
            & $saveHistory ($summary.Succeeded ? 'Succeeded' : 'Failed')
            # A program that could not be killed keeps its place: the next calls of the scheduler follow it
            if (-not $result.StillAlive) { Remove-CronRunRecord $record }
        }
        catch {
            # The record stays, so that the scheduler does not take the run for one that never began
            Write-CronLog @log -Level WARN -Message "The end of the run could not be saved, and it will count as interrupted: $(Get-CronErrorMessage $_)"
        }
    }
    finally {
        if ($guard.Lock) { $guard.Lock.Dispose() }
    }

    try {
        if ($summary.Succeeded) {
            Clear-CronNotice -Schedule $schedule -About $job.Id
        }
        elseif ($scheduled) {
            Send-CronNotice -Schedule $schedule -Notices @(@{
                    JobId = $job.Id; Reason = $summary.Reason; Message = "$($summary.Message) It was due $(Format-CronTime $ScheduledTime)."
                    Due = $record.Due; ExitCode = $summary.ExitCode
                })
        }
    }
    catch {
        Write-CronLog @log -Level WARN -Message "The notices of the job could not be updated: $(Get-CronErrorMessage $_)"
    }

    [pscustomobject]$summary
}
