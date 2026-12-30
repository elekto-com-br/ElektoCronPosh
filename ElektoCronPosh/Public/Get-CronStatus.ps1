<#
.SYNOPSIS
Tells whether the schedule is healthy, and what is wrong when it is not.

.DESCRIPTION
Only reads: it can be called at any time, by a monitoring tool or by another account, as long as the
account can read the schedule file and its stateDirectory. It does not throw because of a bad schedule;
that is one of the problems it reports.

Healthy is $true when there are no Problems. Each problem has a Reason, the Id of the job, if it is about
one, Since when, and a Message. The reasons are:

- Schedule: the schedule file is missing or invalid.
- State: the state cannot be read.
- Log: the log could not be written the last time a job was started.
- Silent: the scheduler has not been called for longer than MaxSilence. The time the machine was off does not
  count, and neither does the waitAfterBoot of the schedule.
- Include: an included file has been missing or invalid for longer than the maxDelay of Defaults, and its
  jobs are stopped. Until then, as during a deployment, it is only a warning.
- ExitCode, Timeout, NotStarted, Interrupted, Missed and Calendar: the last run of the job failed, and
  why (see Get-CronHistory). It goes away when the job succeeds.

Disabled has the jobs that were turned off with Disable-CronJob, since when and by whom. They are not a
problem, but somebody may have forgotten them.

WaitingUntil tells when the waitAfterBoot of the schedule ends, if the machine has just started; until then,
nothing starts. The boot is that of the machine where this command runs.

.PARAMETER Path
The schedule file.

.PARAMETER MaxSilence
How long the scheduler can go without being called. 15 minutes, unless told otherwise.

.EXAMPLE
Get-CronStatus -Path D:\Jobs\schedule.xml

.EXAMPLE
(Get-CronStatus -Path D:\Jobs\schedule.xml).Problems | Format-Table -Wrap

.EXAMPLE
$status = Get-CronStatus -Path D:\Jobs\schedule.xml
$status.Problems | ForEach-Object { Write-Output "$($_.Reason) $($_.Id): $($_.Message)" }
exit ($status.Healthy ? 0 : 1)

The script of a watchdog: lists the problems and ends with code 1 if there are any.
#>
function Get-CronStatus {
    [CmdletBinding()]
    [OutputType('ElektoCron.Status')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [timespan]$MaxSilence = $script:CronUsualSilence
    )

    $now = Get-Date
    $problems = [Collections.Generic.List[object]]::new()
    $addProblem = {
        param([string]$Reason, [string]$Message, [string]$Id, $Since)
        $problems.Add([pscustomobject]@{ PSTypeName = 'ElektoCron.Problem'; Reason = $Reason; Id = $Id; Since = $Since; Message = $Message })
    }
    $status = [ordered]@{
        PSTypeName   = 'ElektoCron.Status'
        Path         = Get-CronFullPath $Path
        Healthy      = $false
        LastCall     = $null
        WaitingUntil = $null
        Account      = $null
        Jobs         = 0
        Running      = @()
        Disabled     = @()
        Problems     = $problems
    }

    try {
        $schedule = Import-CronSchedule -Path $status.Path
    }
    catch {
        & $addProblem Schedule (Get-CronErrorMessage $_)
        $status.Problems = $problems.ToArray()
        return [pscustomobject]$status
    }

    # A problem found while looking is in the answer, and not in the log of the schedule
    $schedule.DryRun = $true
    $status.WaitingUntil = Get-CronWaitEnd $schedule $now
    $status.Jobs = @($schedule.Jobs | Where-Object Enabled).Count
    $state = @{ Includes = @{} }
    try {
        Assert-CronStateAccess $schedule
        Merge-CronDisabled $schedule
        $status.Jobs = @($schedule.Jobs | Where-Object Enabled).Count
        $status.Disabled = @($schedule.Jobs | Where-Object DisabledSince | ForEach-Object {
                [pscustomobject]@{ Id = $_.Id; Since = $_.DisabledSince; By = $_.DisabledBy }
            })
        $state = Read-CronState $schedule
        $status.LastCall = $state.LastCall
        $status.Account = $state.Account
        if (-not $state.LastCall) {
            # A call during the wait leaves no trace
            if (-not $status.WaitingUntil) { & $addProblem Silent 'The scheduler was never called.' }
        }
        elseif ((Get-CronSilence $schedule $state.LastCall $now) -gt $MaxSilence) {
            & $addProblem Silent "The scheduler has not been called since $(Format-CronTime $state.LastCall)." '' $state.LastCall
        }

        if ($state.LogProblem) { & $addProblem Log $state.LogProblem '' $state.LastCall }

        $status.Running = @(Get-CronActiveRun -Schedule $schedule)
        foreach ($run in $status.Running | Where-Object { -not $_.Supervised }) {
            & $addProblem Interrupted "The executor of the run due $(Format-CronTime $run.Due) is gone, and the program is still going (PID $($run.ProgramId))." $run.Id $run.Started
        }
        foreach ($job in $schedule.Jobs) {
            if (-not $job.Enabled -or ($problems | Where-Object Id -EQ $job.Id)) { continue }
            $last = Get-CronLastRun -Schedule $schedule -JobId $job.Id
            if ($last.Status -eq 'Failed') { & $addProblem $last.Reason $last.Message $job.Id ($last.Ended ?? $last.Started ?? $last.Due) }
        }
    }
    catch {
        $message = Get-CronErrorMessage $_
        if ($message -notlike '*cannot read the state*') { $message = "The state in '$(Get-CronStatePath $schedule)' cannot be read: $message" }
        & $addProblem State $message
    }
    foreach ($include in $schedule.Includes) {
        if (-not $include.Problems) { continue }
        $message = "The jobs of '$($include.Path)' are stopped: $($include.Problems -join ' ')"
        $since = ConvertTo-CronDateTime $state.Includes[$include.Path].Since
        # The same patience as that of OnFailure
        if ($since -and $now - $since -ge $schedule.Defaults.MaxDelay) { & $addProblem Include $message '' $since }
        else { Write-Warning $message }
    }

    $status.Healthy = $problems.Count -eq 0
    $status.Problems = $problems.ToArray()
    [pscustomobject]$status
}
