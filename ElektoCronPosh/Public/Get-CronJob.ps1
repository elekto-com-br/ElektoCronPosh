<#
.SYNOPSIS
Lists the jobs of the schedule: what they are, how the last run went and when the next one is.

.DESCRIPTION
Reads and validates the schedule, including the files it includes, and returns one object per job, with
the executable resolved, the defaults applied and the relative paths made absolute. Among the rest:

- Cron, or Every and StartingAt: when it runs. In the table, both are under Schedule.
- LastRun, LastResult, LastExitCode and LastSucceeded: the last run. LastResult is Succeeded or the
  reason of the failure: ExitCode, Timeout, NotStarted, Interrupted, Missed or Calendar.
- NextRun: the next time the job is due, with the calendar applied. Empty if the job is disabled, if it
  never runs, or if its calendar does not go that far.
- Requested: when somebody asked for a run, with Request-CronJob, that has not started yet.
- Enabled: whether the scheduler starts the job. DisabledSince and DisabledBy say since when it is off and
  who turned it off, if it was with Disable-CronJob, and not in the schedule file.
- RunningSince, ExecutorId and ProgramId: the run in progress, and the PIDs of the pwsh that runs the job
  and of the program itself.

A table shows the main ones; pipe to Format-List * to see them all.

.PARAMETER Path
The schedule file.

.PARAMETER Id
Filters by the id of the job; wildcards are accepted.

.EXAMPLE
Get-CronJob -Path D:\Jobs\schedule.xml

.EXAMPLE
Get-CronJob -Path D:\Jobs\schedule.xml | Where-Object LastSucceeded -EQ $false

The jobs whose last run failed.

.EXAMPLE
Get-CronJob -Path D:\Jobs\schedule.xml -Id export* | Format-List *

Everything that was resolved for the jobs that start with "export".

.EXAMPLE
$job = Get-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export
if ($job.ProgramId) { taskkill /PID $job.ProgramId /T /F }

Stops the program of a job, on Windows. The run ends as a failure, and is retried if the job has retries.
#>
function Get-CronJob {
    [CmdletBinding()]
    [OutputType('ElektoCron.Job')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Position = 1)]
        [SupportsWildcards()]
        [string[]]$Id = '*'
    )

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    Write-CronIncludeWarning $schedule
    $now = Get-Date
    Assert-CronStateAccess $schedule
    Merge-CronDisabled $schedule
    $requests = @(Get-CronWaitingRequest $schedule)
    $running = @(Get-CronActiveRun -Schedule $schedule)

    foreach ($job in $schedule.Jobs) {
        if (-not ($Id | Where-Object { $job.Id -like $_ })) { continue }

        $last = Get-CronLastRun -Schedule $schedule -JobId $job.Id
        $run = $running | Where-Object Id -EQ $job.Id | Select-Object -Last 1
        $next = $null
        try { $next = Get-CronNextRun -Job $job -After $now }
        catch { Write-Warning "Job '$($job.Id)': the next run is unknown. $(Get-CronErrorMessage $_)" }

        $job | Add-Member -NotePropertyMembers ([ordered]@{
                LastRun       = if ($last.Started) { $last.Started } else { $last.Due }
                LastResult    = if ($last.Status -eq 'Failed') { $last.Reason } else { $last.Status }
                LastExitCode  = $last.ExitCode
                LastSucceeded = if ($last) { $last.Status -eq 'Succeeded' } else { $null }
                NextRun       = $next
                Requested     = ($requests | Where-Object Id -EQ $job.Id | Select-Object -First 1).Requested
                RunningSince  = $run.Started
                ExecutorId    = $run.ExecutorId
                ProgramId     = $run.ProgramId
            }) -PassThru
    }
}
