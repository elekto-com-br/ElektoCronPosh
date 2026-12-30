# One call of the scheduler.
#
# The order matters: first it decides what to start, then saves that decision, and only then starts. A
# call that dies in between leaves in the state what it meant to start, and the next one finishes it; a
# call that cannot save starts nothing, instead of starting the same job again at every call.
#
# While the machine has not been up for the waitAfterBoot of the schedule, a call does none of that, and writes
# nothing: the disk of the log and of the state may be what is not ready.

# How far the clock can go back before it counts as having been wrong
$script:CronClockSlack = [timespan]::FromHours(2)

# Executors started, at most, for the same run
$script:CronMaxTries = 3

# How long a job can be absent from the schedule and still be taken as the same one when it comes back
$script:CronAbsence = [timespan]::FromHours(1)

function Invoke-CronSchedulerTick {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][datetime]$Now,
        # For how long the machine has been up; $null in a simulation, where there is no boot to wait after
        [AllowNull()][Nullable[timespan]]$Uptime)

    try {
        $schedule = Import-CronSchedule -Path $Path
    }
    catch {
        $fallback = Get-CronFallbackSchedule -Path $Path
        $fallback.DryRun = [bool]$WhatIfPreference
        Write-CronLog -Schedule $fallback -Level ERROR -Message "The schedule cannot be used, nothing was started. $(Get-CronErrorMessage $_)"
        throw
    }
    $schedule.DryRun = [bool]$WhatIfPreference

    if ($null -ne $Uptime -and $Uptime -lt $schedule.WaitAfterBoot) {
        # Not a warning: cron would send it by email, at every call
        Write-Verbose "The machine has been up for $([Math]::Floor($Uptime.TotalMinutes)) minute(s): nothing starts before $($schedule.WaitAfterBoot) (waitAfterBoot)."
        return
    }

    $notices = [Collections.Generic.List[object]]::new()
    $failure = $null
    $lock = $null
    try {
        if (-not $schedule.DryRun) {
            $lock = Open-CronExclusive -Path (Get-CronStatePath $schedule 'scheduler.lock')
            if (-not $lock) {
                Write-CronLog -Schedule $schedule -Level WARN -Message 'The previous call of the scheduler is still in progress; this one exited without doing anything.'
                return
            }
        }
        Invoke-CronDispatch -Schedule $schedule -Now $Now -Uptime $Uptime -Notices $notices
    }
    catch {
        Write-CronLog -Schedule $schedule -Level ERROR -Message "The call of the scheduler failed. $(Get-CronErrorMessage $_)"
        $failure = $_
    }
    finally {
        if ($lock) { $lock.Dispose() }
    }

    Start-CronNotice -Schedule $schedule -Notices $notices.ToArray()
    # Not ThrowTerminatingError: after it the caller goes on, and pwsh -Command would end with exit code 0
    if ($failure) { throw $failure }
}

function Invoke-CronDispatch {
    # What the call does while it has the lock
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][datetime]$Now, [AllowNull()][Nullable[timespan]]$Uptime,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Notices)

    $state = Read-CronState $Schedule
    Assert-CronAccount -Schedule $Schedule -Account $state.Account
    if ($state.Path -and $state.Path -ne $Schedule.Path -and [IO.File]::Exists($state.Path)) {
        throw ("The state in '$(Get-CronStatePath $Schedule)' is in use by another schedule, '$($state.Path)'. Two files with the same name " +
            'cannot share a stateDirectory: rename one of them, or give it another directory.')
    }
    $state.Account = Get-CronAccount
    $state.Path = $Schedule.Path

    if (-not $Schedule.DryRun) { Initialize-CronControl $Schedule }
    Merge-CronDisabled $Schedule
    $requests = @(Get-CronRequest $Schedule)
    $enabled = @{}
    foreach ($file in Read-CronControl $Schedule enabled) { $enabled[$file.Name] = $file }

    $current = Get-CronMinute $Now
    $lastCall = $state.LastCall
    $state.LastCall = $current
    if ($lastCall -and $lastCall -gt $current) {
        $consequence = if ($lastCall - $current -gt $script:CronClockSlack) { 'The clock is taken as having been wrong, and the evaluation goes on from now.' }
        else { "The minutes up to $(Format-CronTime $lastCall) were already evaluated, and nothing starts until then." }
        Write-CronLog -Schedule $Schedule -Level WARN -Message "The clock went back: the previous call was at $(Format-CronTime $lastCall), and now it is $(Format-CronTime $current). $consequence"
        $lastCall = $null
    }
    $wait = $Schedule.WaitAfterBoot
    if ($wait -gt [timespan]::Zero -and $null -ne $Uptime -and $lastCall -and $lastCall -lt (Get-CronMinute ($Now - $Uptime + $wait))) {
        Write-CronLog -Schedule $Schedule -Message ("First call after the machine started, $([Math]::Floor($Uptime.TotalMinutes)) minutes ago: " +
            "waitAfterBoot is $wait. The previous one was at $(Format-CronTime $lastCall).")
    }

    if ($Schedule.DryRun) {
        $busy = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($run in Get-CronRunRecord -Schedule $Schedule) {
            if ((Test-CronProcess $run.ExecutorId $run.ExecutorStart) -or (Test-CronProcess $run.ProgramId $run.ProgramStart)) { [void]$busy.Add($run.Job) }
        }
    }
    else {
        $busy = Update-CronRunRecord -Schedule $Schedule -Notices $Notices
    }
    Update-CronIncludeState -Schedule $Schedule -State $state -Current $current -Notices $Notices

    # Decides

    $dispatches = foreach ($job in $Schedule.Jobs) {
        $jobState = $state.Jobs[$job.Id]
        if ($jobState -isnot [Collections.IDictionary]) { $jobState = @{}; $state.Jobs[$job.Id] = $jobState }
        $jobState.File = $job.File
        Select-CronDispatch -Schedule $Schedule -Job $job -JobState $jobState -Current $current -LastCall $lastCall -Busy $busy.Contains($job.Id) `
            -Requests @($requests | Where-Object Id -EQ $job.Id) -Enabled $enabled[$job.Id] -Notices $Notices
    }
    $dispatches = @(foreach ($dispatch in $dispatches) {
            $target = "$($dispatch.Id) ($($dispatch.Job.Command))"
            if ($PSCmdlet.ShouldProcess($target, "Start the run due $(Format-CronTime $dispatch.ScheduledTime)")) { $dispatch }
            elseif ($Schedule.DryRun) { $dispatch | Select-Object -ExcludeProperty Job, JobState, RunId | Add-Member -TypeName ElektoCron.Dispatch -PassThru }
        })
    if ($Schedule.DryRun) { return $dispatches }

    foreach ($dispatch in $dispatches) {
        $dispatch.JobState.Pending = @{
            RunId = $dispatch.RunId ?? (New-CronRunId); Due = Format-CronTime $dispatch.ScheduledTime $script:CronStamp
            Tries = $dispatch.Try; ExecutorId = $null; ExecutorStart = $null; RequestedBy = $dispatch.RequestedBy
        }
    }

    # Forgets the jobs that left the schedule, and the log tells which. One taken out of a file that is still
    # there owes nothing if it comes back. One whose file went away, or that may be in a file that cannot be
    # read now, is kept for a while: in a deployment, the file comes back and the job catches up
    $known = [Collections.Generic.HashSet[string]]::new([string[]]@($Schedule.Jobs | ForEach-Object { $_.Id }), [StringComparer]::OrdinalIgnoreCase)
    $unreadable = [bool]($Schedule.Includes | Where-Object { $_.Problems })
    $patience = if ($unreadable) { $script:CronMaxDelayLimit } else { $script:CronAbsence }
    $files = @($Schedule.Path; $Schedule.Includes | ForEach-Object { $_.Path })
    $left = [Collections.Generic.List[string]]::new()
    $back = [Collections.Generic.List[string]]::new()
    foreach ($id in @($state.Jobs.psbase.Keys) | Sort-Object) {
        if ($known.Contains($id)) {
            if ($state.Jobs[$id].Absent -eq 'told') { $back.Add($id) }
            $state.Jobs[$id].Remove('Absent')
            continue
        }
        if ($unreadable) { $state.Jobs[$id].Absent ??= 'file' }
        elseif ($state.Jobs[$id].Absent -ne 'told') {
            $left.Add($id)
            $state.Jobs[$id].Absent = 'told'
        }
        $evaluated = ConvertTo-CronDateTime $state.Jobs[$id].LastEvaluated
        if (-not $unreadable -and $state.Jobs[$id].File -in $files) { $state.Jobs.Remove($id) }
        elseif (-not $evaluated -or $current - $evaluated -gt $patience) { $state.Jobs.Remove($id) }
    }
    if ($left.Count) { Write-CronLog -Schedule $Schedule -Level WARN -Message "No longer in the schedule: $($left -join ', ')." }
    if ($back.Count) { Write-CronLog -Schedule $Schedule -Message "Back in the schedule: $($back -join ', ')." }

    # A request for a job that is not in the schedule waits for it to come back, as long as any other
    foreach ($request in $requests | Where-Object { -not $known.Contains($_.Id) }) {
        if ((Get-CronLateness -Due $request.Requested -Now $current) -le $script:CronRequestLife) { continue }
        $request.Settled = $true
        Write-CronLog -Schedule $Schedule -JobId $request.Id -Level WARN -Message "The run requested by $($request.RequestedBy) at $(Format-CronTime $request.Requested) was dropped: the job is not in the schedule."
    }

    # Saves

    $cleanLogs = $Schedule.LogRetentionDays -gt 0 -and $state.LastLogCleanup -ne $current.Date
    if ($cleanLogs) { $state.LastLogCleanup = $current.Date }
    Save-CronState -Schedule $Schedule -State $state

    # What was taken into account can go. If it cannot be deleted, the state tells that it was. When a job was
    # enabled still matters if its file is away now
    $done = @(
        $requests | Where-Object Settled
        $enabled.Values | Where-Object { $known.Contains($_.Name) -or $current - $_.Time -gt $script:CronMaxDelayLimit }
    )
    foreach ($file in $done) {
        $problem = Remove-CronFile $file.Path -Wait ([timespan]::Zero)
        if ($problem) { Write-Verbose "'$($file.Path)' stays for now: $problem" }
    }

    # Starts

    foreach ($dispatch in $dispatches) {
        $log = @{ Schedule = $Schedule; JobId = $dispatch.Id }
        try {
            $dispatch.ExecutorId = Start-CronJobProcess -Schedule $Schedule -Job $dispatch.Job -ScheduledTime $dispatch.ScheduledTime `
                -RunId $dispatch.JobState.Pending.RunId -RequestedBy $dispatch.RequestedBy
            $dispatch.JobState.Pending.ExecutorId = $dispatch.ExecutorId
            $dispatch.JobState.Pending.ExecutorStart = Get-CronProcessStart $dispatch.ExecutorId
            $note = if ($dispatch.Coalesced) { "; $($dispatch.Coalesced) earlier late run(s) were merged into this one" } else { '' }
            if ($dispatch.RequestedBy) { $note += "; requested by $($dispatch.RequestedBy)" }
            if ($dispatch.Try -gt 1) { $note += "; try $($dispatch.Try) of $script:CronMaxTries" }
            Write-CronLog @log -Message "Started the run due $(Format-CronTime $dispatch.ScheduledTime), executor PID $($dispatch.ExecutorId)$note."
        }
        catch {
            Write-CronLog @log -Level ERROR -Message "The executor could not be started: $(Get-CronErrorMessage $_)"
        }
        $dispatch | Select-Object -ExcludeProperty Job, JobState, RunId | Add-Member -TypeName ElektoCron.Dispatch -PassThru
    }
    if ($dispatches) {
        $state.LogProblem = $script:CronLogProblem
        try { Save-CronState -Schedule $Schedule -State $state }
        catch { Write-CronLog -Schedule $Schedule -Level WARN -Message "The PIDs of the executors could not be saved: $(Get-CronErrorMessage $_)" }
    }

    if ($cleanLogs) { Remove-CronOldLog -Schedule $Schedule -Today $current }
}

function Select-CronDispatch {
    # Decides whether the job has a run to start now. Returns it, or nothing; updates the state of the job
    param(
        [Parameter(Mandatory)]$Schedule,
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][Collections.IDictionary]$JobState,
        [Parameter(Mandatory)][datetime]$Current,
        [AllowNull()]$LastCall,
        [Parameter(Mandatory)][bool]$Busy,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Requests,
        # When the job was enabled again, and by whom, if it was
        [AllowNull()]$Enabled,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Notices
    )

    $log = @{ Schedule = $Schedule; JobId = $Job.Id }
    $oldest = $Current.Add(-$Job.MaxDelay)

    # Since when. A job that is new to the state owes nothing from before the previous call
    $evaluated = ConvertTo-CronDateTime $JobState.LastEvaluated
    if ($evaluated -and $evaluated - $Current -gt $script:CronClockSlack) { $evaluated = $null }
    $from = if ($evaluated) { $evaluated.AddMinutes(1) }
    elseif ($LastCall -and $LastCall -lt $Current) { ($LastCall.AddMinutes(1), $oldest | Measure-Object -Maximum).Maximum }
    else { $Current }
    if ($from -lt $Current - $script:CronMaxDelayLimit) { $from = $Current - $script:CronMaxDelayLimit }

    # What Disable-CronJob and Enable-CronJob did since the previous call

    $stamp = if ($Enabled) { Format-CronTime $Enabled.Time $script:CronStamp }
    if ($Job.DisabledSince) {
        if (-not $JobState.Disabled) {
            $JobState.Disabled = $true
            Write-CronLog @log -Message "Disabled by $($Job.DisabledBy) at $(Format-CronTime $Job.DisabledSince), until Enable-CronJob."
        }
    }
    elseif ($Enabled -and $JobState.Enabled -ne $stamp) {
        $JobState.Remove('Disabled')
        $JobState.Enabled = $stamp
        Write-CronLog @log -Message "Enabled again by $($Enabled.Account) at $(Format-CronTime $Enabled.Time). What came due before that is not made up for."
        $since = Get-CronMinute $(if ($Enabled.Time -lt $Current) { $Enabled.Time } else { $Current })
        if ($from -le $since) {
            $from = $since.AddMinutes(1)
            $JobState.LastEvaluated = Format-CronTime $since $script:CronStamp
        }
        if (-not $JobState.Pending.RequestedBy) { $JobState.Remove('Pending') }
    }
    elseif ($JobState.Disabled) {
        $JobState.Remove('Disabled')
        Write-CronLog @log -Message 'Enabled again.'
    }
    if (-not $Enabled) { $JobState.Remove('Enabled') }

    if ($from -le $Current) { $JobState.LastEvaluated = Format-CronTime $Current $script:CronStamp }

    # What the schedule started stops here; what a person asked for goes on
    if (-not $Job.Enabled -and -not $JobState.Pending.RequestedBy) { $JobState.Remove('Pending') }

    $runs = if ($Job.Enabled -and $from -le $Current) { Find-CronRun -Job $Job -From $from -To $Current }
    $due = $null
    $coalesced = 0
    $try = 1
    $requestedBy = $null
    $runId = $null

    # What the calendar refused, or could not tell

    if ($runs.Refused -and -not $runs.Latest) {
        $day = Format-CronTime $runs.Refused 'yyyy-MM-dd'
        if ($runs.Failure) {
            Write-CronLog @log -Level ERROR -Message "Not started: $($runs.Failure)"
            if ($JobState.CalendarProblem -ne $day) {
                $JobState.CalendarProblem = $day
                Add-CronFailure -Schedule $Schedule -Job $Job -Due $runs.Refused -Reason Calendar -Message "It was not started: $($runs.Failure)" -Notices $Notices
            }
        }
        elseif ($JobState.ConditionSkip -ne $day) {
            $JobState.ConditionSkip = $day
            $why = $Job.When -like '*OrSameBusinessDay' ? "with $($Job.Condition), the run goes to another day" : "the condition $($Job.Condition) is not met"
            Write-CronLog @log -Message "Does not run on $day ($($runs.Refused.DayOfWeek)): $why."
        }
    }

    # The new run, if it is not too late for it

    if ($runs.Latest) {
        if ((Get-CronLateness -Due $runs.Latest -Now $Current) -le $Job.MaxDelay) {
            $due = $runs.Latest
            $coalesced = $runs.Count - 1
        }
        else {
            $which = if ($runs.Count -eq 1) { "The run due $(Format-CronTime $runs.Latest) was missed" }
            else { "$($runs.Count) runs were missed, the last one due $(Format-CronTime $runs.Latest)" }
            $cause = if ($JobState.Absent) { "the file '$($Job.File)' was missing or had problems" } else { 'the scheduler was not called in time' }
            $message = "${which}: $cause, and the job can be at most $($Job.MaxDelay) late (maxDelay)."
            Write-CronLog @log -Level ERROR -Message $message
            Add-CronFailure -Schedule $Schedule -Job $Job -Due $runs.Latest -Reason Missed -Message $message -Notices $Notices
        }
    }

    # The run started by an earlier call, which the executor should have taken up

    if ($pending = $JobState.Pending) {
        $pendingDue = ConvertTo-CronDateTime $pending.Due
        # In this order: an executor that ends between the two questions did leave its mark before ending
        $loading = Test-CronProcess $pending.ExecutorId $pending.ExecutorStart
        if (-not $pendingDue -or -not $pending.RunId -or (Test-CronRunKnown -Schedule $Schedule -JobId $Job.Id -RunId $pending.RunId)) {
            $JobState.Remove('Pending')
        }
        elseif ($loading) {
            # Still loading, on a slow machine
            $Busy = $true
        }
        elseif ($pending.RequestedBy -and $Busy -and -not $Job.AllowOverlap) {
            # Like any request, it waits for the previous run to end
            Write-Verbose "The requested run $($pending.RunId) did not begin, and waits."
        }
        else {
            $JobState.Remove('Pending')
            $patience = $Job.MaxDelay
            if ($pending.RequestedBy) {
                # Whoever asked knows the run by its id
                $requestedBy = $pending.RequestedBy
                $runId = $pending.RunId
                if ($patience -lt $script:CronRequestLife) { $patience = $script:CronRequestLife }
            }
            $message = "The run due $(Format-CronTime $pendingDue) did not begin: the executor ended, or never started, without running the job"
            if ($due) {
                Write-CronLog @log -Level WARN -Message "$message. It gives way to the one due $(Format-CronTime $due)."
                $coalesced++
            }
            elseif ($pending.Tries -lt $script:CronMaxTries -and (Get-CronLateness -Due $pendingDue -Now $Current) -le $patience) {
                Write-CronLog @log -Level WARN -Message "$message. Trying again."
                $due = $pendingDue
                $try = 1 + $pending.Tries
            }
            else {
                $message = "$message. Executors started for it: $($pending.Tries)."
                Write-CronLog @log -Level ERROR -Message $message
                Add-CronFailure -Schedule $Schedule -Job $Job -Due $pendingDue -Reason NotStarted -Message $message -RunId $runId -RequestedBy $requestedBy -Notices $Notices
                $requestedBy = $null
                $runId = $null
            }
        }
    }

    # The runs that people asked for. One run serves for all that is due or asked for

    $blocked = $Busy -and -not $Job.AllowOverlap
    $waiting = @(foreach ($request in $Requests) {
            if ($request.RunId -in $JobState.Settled -or (Test-CronRunKnown -Schedule $Schedule -JobId $Job.Id -RunId $request.RunId)) {
                $request.Settled = $true
            }
            elseif ((Get-CronLateness -Due $request.Requested -Now $Current) -gt $script:CronRequestLife) {
                $request.Settled = $true
                $cause = if ($blocked -or $JobState.Waiting -eq $request.RunId) { 'the previous run did not end' } else { 'the scheduler was not called' }
                $message = "The run requested by $($request.RequestedBy) at $(Format-CronTime $request.Requested) was dropped: $cause within an hour of the request."
                Write-CronLog @log -Level WARN -Message $message
                Add-CronUnstarted -Schedule $Schedule -Job $Job -Due $request.Requested -Status Skipped -Reason Expired -Message $message `
                    -RunId $request.RunId -RequestedBy $request.RequestedBy
            }
            else { $request }
        })
    if ($waiting -and $blocked) {
        if ($JobState.Waiting -ne $waiting[0].RunId) {
            $JobState.Waiting = $waiting[0].RunId
            Write-CronLog @log -Message "The run requested by $($waiting[0].RequestedBy) at $(Format-CronTime $waiting[0].Requested) waits for the previous one to end."
        }
    }
    else {
        $JobState.Remove('Waiting')
        foreach ($request in $waiting) {
            $due ??= $request.Requested
            $requestedBy ??= $request.RequestedBy
            $runId ??= $request.RunId
            $request.Settled = $true
        }
    }
    $JobState.Settled = @($Requests | Where-Object Settled | ForEach-Object { $_.RunId })
    if (-not $JobState.Settled) { $JobState.Remove('Settled') }

    if (-not $due) { return }
    if ($blocked) {
        Write-CronLog @log -Level WARN -Message "The run due $(Format-CronTime $due) was skipped: the previous one has not ended yet, and allowOverlap is false."
        return
    }
    [pscustomobject]@{
        Id            = $Job.Id
        ScheduledTime = $due
        ExecutorId    = $null
        Coalesced     = $coalesced
        Try           = $try
        RequestedBy   = $requestedBy
        RunId         = $runId
        Job           = $Job
        JobState      = $JobState
    }
}

function Add-CronFailure {
    # Records a run that failed without getting to an executor
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Due,
        [Parameter(Mandatory)][string]$Reason, [Parameter(Mandatory)][string]$Message, [string]$RunId, [string]$RequestedBy,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Notices)

    $Notices.Add(@{ JobId = $Job.Id; Reason = $Reason; Message = $Message; Due = Format-CronTime $Due $script:CronStamp })
    Add-CronUnstarted -Schedule $Schedule -Job $Job -Due $Due -Status Failed -Reason $Reason -Message $Message -RunId $RunId -RequestedBy $RequestedBy
}

function Add-CronUnstarted {
    # Puts in the history a run that had no executor to do it
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Due, [Parameter(Mandatory)][string]$Status,
        [Parameter(Mandatory)][string]$Reason, [Parameter(Mandatory)][string]$Message, [string]$RunId, [string]$RequestedBy)

    if ($Schedule.DryRun) { return }
    try {
        Add-CronHistory -Schedule $Schedule -Entry ([ordered]@{
                RunId = if ($RunId) { $RunId } else { New-CronRunId }
                Job = $Job.Id; Due = Format-CronTime $Due $script:CronStamp; Started = $null; Ended = $null; Seconds = $null
                Status = $Status; Reason = $Reason; ExitCode = $null; Attempts = 0; Manual = $false
                RequestedBy = if ($RequestedBy) { $RequestedBy } else { $null }
                Message = $Message
            })
    }
    catch {
        Write-CronLog -Schedule $Schedule -JobId $Job.Id -Level WARN -Message "It could not go to the history: $(Get-CronErrorMessage $_)"
    }
}

function Update-CronIncludeState {
    # Follows the included files that cannot be used. A file that is missing for a moment, while it is
    # being replaced, is normal: it only becomes a failure after as long as the jobs can wait for it
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][datetime]$Current,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Notices)

    $broken = @{}
    foreach ($include in $Schedule.Includes) {
        if (-not $include.Problems) { continue }
        $problem = $include.Problems -join ' '
        $entry = $State.Includes[$include.Path]
        $since = ConvertTo-CronDateTime $entry.Since
        if (-not $since -or $since -gt $Current) { $since = $Current }
        if ($entry.Problem -ne $problem) {
            Write-CronLog -Schedule $Schedule -Level ERROR -Message "The jobs of '$($include.Path)' are stopped: $problem"
        }
        $broken[$include.Path] = @{ Since = Format-CronTime $since $script:CronStamp; Problem = $problem; Told = [bool]$entry.Told }
        # With a repeatInterval of zero, every failure is told; but this is the same one at every call
        $again = $Schedule.OnFailure.RepeatInterval -gt [timespan]::Zero
        if ($Current - $since -ge $Schedule.Defaults.MaxDelay -and ($again -or -not $entry.Told)) {
            $broken[$include.Path].Told = $true
            $Notices.Add(@{ JobId = ''; Reason = 'Include'; Key = "/Include/$($include.Path)"; Due = ''
                    Message = "The jobs of '$($include.Path)' have been stopped since $(Format-CronTime $since): $problem"
                })
        }
    }
    foreach ($path in $State.Includes.psbase.Keys) {
        if ($broken.ContainsKey($path)) { continue }
        Write-CronLog -Schedule $Schedule -Message "'$path' no longer has problems."
        try { Clear-CronNotice -Schedule $Schedule -About "/Include/$path" }
        catch { Write-CronLog -Schedule $Schedule -Level WARN -Message "The notices about '$path' could not be updated: $(Get-CronErrorMessage $_)" }
    }
    $State.Includes = $broken
}
