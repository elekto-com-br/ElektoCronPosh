<#
.SYNOPSIS
Lists the last runs of the jobs.

.DESCRIPTION
Returns one object per run that ended, oldest first. The schedule keeps the last 50 runs of each job,
unless historyRuns, in Settings, says otherwise. What the programs wrote is in the daily log, not here.

Status is Succeeded, Failed or Skipped. Reason says why it was not a success:

- ExitCode: the program ended with a code outside successExitCodes.
- Timeout: the program was killed for running longer than its timeout.
- NotStarted: the program, or the executor that runs it, did not start.
- Interrupted: the executor died in the middle of the run (killed, or the machine restarted).
- Missed: the scheduler was not called, or the included file was away, and the run got later than
  maxDelay.
- Calendar: the calendar could not tell whether the day was a business day.
- StillRunning: skipped, because the previous run had not ended.
- Expired: skipped, because the run was asked for with Request-CronJob and could not start within an hour.

Manual is $true for the runs by hand, with Invoke-CronJob. RequestedBy says who asked for the run with
Request-CronJob.

.PARAMETER Path
The schedule file.

.PARAMETER Id
Filters by the id of the job; wildcards are accepted.

.PARAMETER Last
How many runs of each job, at most. All that the history has, when omitted.

.EXAMPLE
Get-CronHistory -Path D:\Jobs\schedule.xml -Id nightly-export -Last 10

.EXAMPLE
Get-CronHistory -Path D:\Jobs\schedule.xml | Where-Object Status -EQ Failed

.EXAMPLE
Get-CronHistory -Path D:\Jobs\schedule.xml | Group-Object Id | ForEach-Object {
    [pscustomobject]@{ Id = $_.Name; Average = ($_.Group.Duration.TotalSeconds | Measure-Object -Average).Average }
}

The average duration of each job, in seconds.
#>
function Get-CronHistory {
    [CmdletBinding()]
    [OutputType('ElektoCron.Run')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Position = 1)]
        [SupportsWildcards()]
        [string[]]$Id = '*',

        [ValidateRange(1, 10000)]
        [int]$Last = 10000
    )

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    Write-CronIncludeWarning $schedule
    Assert-CronStateAccess $schedule
    foreach ($job in $schedule.Jobs) {
        if (-not ($Id | Where-Object { $job.Id -like $_ })) { continue }
        Read-CronHistory -Schedule $schedule -JobId $job.Id -Last $Last
    }
}
