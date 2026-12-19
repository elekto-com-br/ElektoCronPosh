<#
.SYNOPSIS
Lets the scheduler start again a job turned off with Disable-CronJob.

.DESCRIPTION
The job goes back to its schedule from now on: what came due before is not made up for, even if the scheduler
was not called while the job was off.

A job with enabled="false" in the schedule file stays off, and that is an error: what the file turns off is
turned on in the file.

As with Disable-CronJob, any account that can read and write in the stateDirectory can do it.

.PARAMETER Path
The schedule file.

.PARAMETER Id
The id of the job, or several; wildcards are accepted.

.EXAMPLE
Enable-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export

.EXAMPLE
Get-CronJob -Path D:\Jobs\schedule.xml | Where-Object DisabledSince | Format-Table Id, DisabledSince, DisabledBy

The jobs that were turned off with Disable-CronJob, since when and by whom.

.OUTPUTS
The jobs, as in Get-CronJob.
#>
function Enable-CronJob {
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
    $files = @(Read-CronControl $schedule disabled)

    foreach ($job in $jobs) {
        foreach ($file in $files | Where-Object Name -EQ $job.Id) {
            if (-not $PSCmdlet.ShouldProcess($job.Id, 'Enable the job')) { continue }
            # First since when, and then the job: the scheduler may be called in between
            Save-CronControl -Schedule $schedule -Name "enabled/$($job.Id)"
            $problem = Remove-CronFile $file.Path
            if ($problem) { throw "The job '$($job.Id)' is still disabled, because $(Get-CronAccount) cannot delete '$($file.Path)': $problem" }
        }
        if (-not $job.Enabled) {
            Write-Error "The job '$($job.Id)' is still disabled: it has enabled=`"false`" in '$($job.File)', and that is where it can be enabled."
        }
    }
    if (-not $WhatIfPreference) { Get-CronJob -Path $schedule.Path -Id $jobs.Id }
}
