<#
.SYNOPSIS
Keeps the scheduler from starting a job, without touching the schedule file.

.DESCRIPTION
The job stays off, on this machine, until Enable-CronJob: new versions of the schedule file and restarts do
not change that. It works for the jobs of included files, too.

- A run in progress goes on. To stop it, see Get-CronJob.
- What comes due in the meantime is not made up for when the job is enabled again.
- It can still be run, with Request-CronJob or Invoke-CronJob.

It does not have to be done by the account that runs the scheduler: any account that can read and write in the
stateDirectory can do it, such as an administrator. It counts from the next call of the scheduler, whose log
says who did it and when. Get-CronJob and Get-CronStatus show the jobs that are off.

What is off is the id. A job that gets another id, in a new version of the file, is another job, and is on.

To turn a job off for good, on every machine, use enabled="false" in the schedule file.

.PARAMETER Path
The schedule file.

.PARAMETER Id
The id of the job, or several; wildcards are accepted.

.EXAMPLE
Disable-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export

.EXAMPLE
Disable-CronJob -Path D:\Jobs\schedule.xml -Id *

Turns everything off before the maintenance of the machine, for instance. The scheduler goes on being called.

.OUTPUTS
The jobs, as in Get-CronJob.
#>
function Disable-CronJob {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ElektoCron.Job')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Mandatory, Position = 1)]
        [SupportsWildcards()]
        [string[]]$Id
    )

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    $jobs = @(Find-CronJob -Schedule $schedule -Id $Id)
    Assert-CronStateAccess $schedule
    Merge-CronDisabled $schedule

    foreach ($job in $jobs) {
        if ($job.DisabledSince -or -not $PSCmdlet.ShouldProcess($job.Id, 'Disable the job')) { continue }
        Save-CronControl -Schedule $schedule -Name "disabled/$($job.Id)"
    }
    if (-not $WhatIfPreference) { Get-CronJob -Path $schedule.Path -Id $jobs.Id }
}
