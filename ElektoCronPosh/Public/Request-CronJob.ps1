<#
.SYNOPSIS
Asks the scheduler to run a job at its next call, whatever its cron expression or its interval says.

.DESCRIPTION
The job runs under the account of the scheduler, as any other run: with the same command, timeout, retries,
log, history and OnFailure. This command only leaves the request and returns at once. Any account that can
read and write in the stateDirectory can ask, such as an administrator.

Compare with Invoke-CronJob, which runs the job right here, waiting for it, and only for the account of the
scheduler.

- The calendar does not matter, and neither does the job being disabled: asking is a decision.
- If the job is due at that same call, one run serves for both.
- If the previous run has not ended, the request waits for it, unless the job has allowOverlap.
- If the machine has just started, and the schedule has a waitAfterBoot, the request waits for the end of it, and a
  warning says until when.
- A request that could not be served within an hour, because the scheduler was not called or the previous run
  took longer, is dropped: the log says so, and the history has it as Skipped, with the reason Expired.

Returns the request. Its RunId is that of the run, in Get-CronHistory.

.PARAMETER Path
The schedule file.

.PARAMETER Id
The id of the job, or several. Wildcards are not accepted.

.EXAMPLE
Request-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export

.EXAMPLE
$request = Request-CronJob -Path D:\Jobs\schedule.xml -Id nightly-export
while (-not ($run = Get-CronHistory D:\Jobs\schedule.xml nightly-export | Where-Object RunId -EQ $request.RunId)) { Start-Sleep 10 }
$run

Waits for the end of the run and shows it.
#>
function Request-CronJob {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ElektoCron.Request')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Mandatory, Position = 1)]
        [string[]]$Id
    )

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    # What is found while looking goes to the console, and not to the log of the schedule
    $schedule.DryRun = $true
    $jobs = @(Find-CronJob -Schedule $schedule -Id $Id -Exact)
    Assert-CronStateAccess $schedule
    $waiting = @(Get-CronWaitingRequest $schedule)

    $requests = foreach ($job in $jobs) {
        $request = $waiting | Where-Object Id -EQ $job.Id | Select-Object -First 1
        if ($request) {
            Write-Warning "A run of '$($job.Id)' was already requested, by $($request.RequestedBy) at $(Format-CronTime $request.Requested), and has not started yet."
        }
        elseif ($PSCmdlet.ShouldProcess($job.Id, 'Request a run at the next call of the scheduler')) {
            $runId = New-CronRunId
            Save-CronControl -Schedule $schedule -Name "requests/$($job.Id).$runId"
            $request = [pscustomobject]@{ Id = $job.Id; Requested = Get-Date; RequestedBy = Get-CronAccount; RunId = $runId }
        }
        $request
    }
    if (-not $requests) { return }

    $now = Get-Date
    $lastCall = try { (Read-CronState $schedule).LastCall } catch { $null }
    if ($waitEnd = Get-CronWaitEnd $schedule $now) {
        Write-Warning "The machine has just started, and nothing runs before $(Format-CronTime $waitEnd 'yyyy-MM-dd HH:mm:ss') (waitAfterBoot). The request waits for the first call after that."
    }
    elseif (-not $lastCall -or (Get-CronSilence $schedule $lastCall $now) -gt $script:CronUsualSilence) {
        $when = if ($lastCall) { "was last called at $(Format-CronTime $lastCall)" } else { 'does not seem to have been called yet' }
        Write-Warning "The scheduler $when. The request waits for its next call, for an hour at most."
    }
    $requests | Select-Object Id, Requested, RequestedBy, RunId | Add-Member -TypeName ElektoCron.Request -PassThru
}
