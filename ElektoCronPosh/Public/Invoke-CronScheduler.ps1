<#
.SYNOPSIS
Evaluates the schedule and starts the jobs that are due.

.DESCRIPTION
This is what the Windows Task Scheduler (see Register-CronSchedulerTask), cron or a systemd timer calls
every few minutes. Each call evaluates the minutes since the previous one, starts each job that matched
in its own pwsh executor, without waiting for it, and ends.

- Delay: a job starts at the first call after its time. If calls were missed (machine off, for
  instance), it still starts, as long as it is not late by more than its maxDelay (15 minutes, unless told
  otherwise). Past that, the run is missed: the log, the history and OnFailure say so.
- Merging: a job that came due more than once since the last call is started only once, for the latest.
- No repetition: what is about to be started is saved before it starts, and two calls in the same minute
  do not repeat jobs. If it cannot be saved, nothing starts and the call fails.
- Insistence: if the executor did not get to run the job (the schedule file was being replaced, for
  instance), the next call starts another one, up to three times and within maxDelay.
- Interruption: a run whose executor died (killed, or the machine restarted) is found by the next call,
  and counts as failed.
- Boot: with a waitAfterBoot in the schedule, nothing starts, and nothing is written, until the machine has been
  up for that long. The first call after that catches up, and the wait counts as delay.
- Clock: if it goes back by up to two hours (end of daylight saving time, or an adjustment), the minutes
  already evaluated are not evaluated again, and the log says until when. Beyond that, the clock is taken
  as having been wrong, and the evaluation goes on from the new time.
- Lock: if another call is still in progress, this one exits without doing anything.
- Calendar: a job whose calendar condition is not met on the day is not started, and the log says why,
  once a day.
- Requests: the jobs turned off with Disable-CronJob are not started, and the runs asked for with
  Request-CronJob are.

A main file that is missing or invalid, or a state that cannot be saved, is an error: pwsh -Command then
ends with exit code 1, which the Task Scheduler shows as the last result of the task.

.PARAMETER Path
The schedule file.

.PARAMETER Now
The instant to take as now. For tests and simulation: the waitAfterBoot of the schedule does not hold it.

.PARAMETER Continuous
Does not end: evaluates the schedule at every turn of the minute until interrupted (Ctrl+C). Meant for
following the schedule on the console, or for running as a service.

.EXAMPLE
Invoke-CronScheduler -Path D:\Jobs\schedule.xml

What the scheduled task runs.

.EXAMPLE
Invoke-CronScheduler -Path .\schedule.xml -Now '2026-10-06 22:00' -WhatIf

Shows what would be started at 10 PM, without starting or writing anything.

.EXAMPLE
Invoke-CronScheduler -Path .\schedule.xml -Continuous -Verbose

Runs the schedule on the console, showing the log as it happens.
#>
function Invoke-CronScheduler {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Invoke-CronSchedulerTick, which inherits -WhatIf, asks.')]
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Once')]
    [OutputType('ElektoCron.Dispatch')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(ParameterSetName = 'Once')]
        [datetime]$Now,

        [Parameter(ParameterSetName = 'Continuous')]
        [switch]$Continuous
    )

    $fullPath = Get-CronFullPath $Path

    if (-not $Continuous) {
        if ($PSBoundParameters.ContainsKey('Now')) { Invoke-CronSchedulerTick -Path $fullPath -Now $Now }
        else { Invoke-CronSchedulerTick -Path $fullPath -Now (Get-Date) -Uptime (Get-CronUptime) }
        return
    }

    while ($true) {
        try {
            Invoke-CronSchedulerTick -Path $fullPath -Now (Get-Date) -Uptime (Get-CronUptime)
        }
        catch {
            Write-Warning (Get-CronErrorMessage $_)
        }
        $current = Get-Date
        $next = (Get-CronMinute $current).AddMinutes(1).AddSeconds(1)
        Start-Sleep -Milliseconds ([int]($next - $current).TotalMilliseconds)
    }
}
