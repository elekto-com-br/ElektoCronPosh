# The runs: who is running what, and what became of the last ones.
#
# Each run in progress has a record, with the executor and the program identified by PID and start time
# (a PID alone is reused). If the executor dies in the middle (killed, or the machine restarted), the
# record stays behind, and the next call of the scheduler finds it.

function Get-CronProcessStart {
    # What tells a process from a later one with the same PID: when it started. $null if it is gone
    param([Parameter(Mandatory)][int]$Id)

    if ($IsLinux) {
        # In clock ticks since the machine started: the date .NET works out from it moves when the clock
        # is set. A dead process that its parent has not collected yet (state Z) still has an entry
        try { $stat = [IO.File]::ReadAllText("/proc/$Id/stat") } catch { return $null }
        $fields = $stat.Substring($stat.LastIndexOf(')') + 2) -split ' '
        if ($fields[0] -eq 'Z') { return $null }
        return $fields[19]
    }
    try { $process = [Diagnostics.Process]::GetProcessById($Id) } catch { return $null }
    try {
        if ($process.HasExited) { return $null }
        Format-CronTime $process.StartTime.ToUniversalTime() 'yyyy-MM-ddTHH:mm:ss.fff'
    }
    catch {
        # It belongs to another account that does not let us look
        'unknown'
    }
    finally {
        $process.Dispose()
    }
}

function Test-CronProcess {
    # The process is still that one, and alive. A process of this account can always be looked at, so one
    # that cannot is another, with a reused PID. Seen from another account, as Get-CronStatus may be, it is
    # taken for the same (Outside)
    param($Id, [string]$Start, [switch]$Outside)

    if (-not $Id) { return $false }
    $current = Get-CronProcessStart $Id
    if (-not $current) { return $false }
    -not $Start -or $current -eq $Start -or ($Outside -and $current -eq 'unknown')
}

function Enter-CronJobLock {
    <#
    .SYNOPSIS
    Takes the lock of the job. Returns an object with the Lock, or with the Refusal when the job is
    already running.

    .DESCRIPTION
    A lock that stays busy means a run in progress only if there is a record of one. Without it, some
    other program has the file open, and that is no reason to lose the run.
    #>
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)]$Job)

    $lock = Open-CronExclusive -Path (Get-CronStatePath $Schedule "locks/$($Job.Id).lock")
    foreach ($run in Get-CronRunRecord -Schedule $Schedule -JobId $Job.Id) {
        $refusal = if (Test-CronProcess $run.ExecutorId $run.ExecutorStart) {
            "the previous run, due $(Format-CronStamp $run.Due), has not ended yet (executor PID $($run.ExecutorId))"
        }
        elseif (Test-CronProcess $run.ProgramId $run.ProgramStart) {
            "the program of an interrupted run is still going (PID $($run.ProgramId))"
        }
        if ($refusal) {
            if ($lock) { $lock.Dispose() }
            return [pscustomobject]@{ Lock = $null; Refusal = $refusal }
        }
    }
    if (-not $lock) {
        Write-CronLog -Schedule $Schedule -JobId $Job.Id -Level WARN -Message 'The lock of the job is held by a program that is not a run of it; going on without the lock.'
    }
    [pscustomobject]@{ Lock = $lock; Refusal = $null }
}

function Get-CronRunRecord {
    # The records of the runs in progress, or that were so when their executor died. A damaged one, as a power
    # cut can leave, is still a run that began: the name of the file tells which. Unreadable is one that could
    # not even be opened now
    param([Parameter(Mandatory)]$Schedule, [string]$JobId)

    foreach ($path in Get-CronStateFile $Schedule 'running') {
        $name = [IO.Path]::GetFileNameWithoutExtension($path)
        $dot = $name.LastIndexOf('.')
        if ($dot -lt 1) { continue }
        $job = $name.Substring(0, $dot)
        if ($JobId -and $job -ne $JobId) { continue }

        $unreadable = $null
        $record = $null
        try {
            $text = Read-CronText $path
            if ($null -eq $text) { continue }
            try { $record = $text | ConvertFrom-Json -AsHashtable -DateKind String } catch { Write-Verbose "Damaged: '$path'." }
        }
        catch {
            $unreadable = Get-CronErrorMessage $_
        }
        if ($record -isnot [Collections.IDictionary] -or -not $record.RunId) {
            $written = Format-CronTime ([IO.File]::GetLastWriteTime($path)) $script:CronStamp
            $record = @{ RunId = $name.Substring($dot + 1); Job = $job; Due = $written; Started = $written; Manual = $false; Damaged = $true }
        }
        $record.Unreadable = $unreadable
        $record.Path = $path
        $record
    }
}

function Save-CronRunRecord {
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)]$Record)

    if (-not $Record.Path) { $Record.Path = Get-CronStatePath $Schedule "running/$($Record.Job).$($Record.RunId).json" }
    $data = [ordered]@{}
    foreach ($key in $Record.Keys) { if ($key -notin 'Path', 'Unreadable') { $data[$key] = $Record[$key] } }
    Write-CronJson -Path $Record.Path -Data $data
}

function Remove-CronRunRecord {
    # Never throws: the end of the run is in the history by now, and a record that stays, because some other
    # program has it open, is removed by the next call of the scheduler
    param([Parameter(Mandatory)]$Record)

    if (-not $Record.Path) { return }
    $problem = Remove-CronFile $Record.Path
    if ($problem) { Write-Verbose "The record '$($Record.Path)' stays for now: $problem" }
}

# The history is also how the scheduler knows that a run did happen, so the file keeps some more than shown
$script:CronHistoryFloor = 50

function Add-CronHistory {
    # Adds a run to the history of the job, which shows the last historyRuns
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][Collections.IDictionary]$Entry)

    $path = Get-CronStatePath $Schedule "history/$($Entry.Job).jsonl"
    $stream = Open-CronExclusive -Path $path -Wait ([timespan]::FromSeconds(5))
    if (-not $stream) { throw "'$path' is in use by another program." }
    try {
        $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false), $false, 4096, $true)
        $lines = [Collections.Generic.List[string]]::new()
        while ($null -ne ($line = $reader.ReadLine())) { if ($line) { $lines.Add($line) } }
        $lines.Add(($Entry | ConvertTo-Json -Compress))

        # Only appends, most of the time; a rewrite cut short would lose more than one line
        $keep = [Math]::Max($Schedule.HistoryRuns, $script:CronHistoryFloor)
        if ($lines.Count -gt 2 * $keep) {
            $lines = $lines.GetRange($lines.Count - $keep, $keep)
            $stream.SetLength(0)
            $text = ($lines -join "`n") + "`n"
        }
        else {
            $text = $lines[$lines.Count - 1] + "`n"
            if ($stream.Length -gt 0) {
                # The last line may have been cut short, by a full disk or a power cut
                [void]$stream.Seek(-1, [IO.SeekOrigin]::End)
                if ($stream.ReadByte() -ne 10) { $text = "`n$text" }
            }
        }
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($text)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    finally {
        $stream.Dispose()
    }
}

function Read-CronHistory {
    # The last runs of the job, oldest first
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$JobId, [int]$Last = [int]::MaxValue)

    $text = Read-CronText (Get-CronStatePath $Schedule "history/$JobId.jsonl")
    if (-not $text) { return }
    $lines = @($text -split "`n" | Where-Object { $_ })
    foreach ($line in $lines | Select-Object -Last ([Math]::Min($Last, $Schedule.HistoryRuns))) {
        try { $entry = $line | ConvertFrom-Json -AsHashtable -DateKind String } catch { continue }
        if ($entry -isnot [Collections.IDictionary]) { continue }
        [pscustomobject]@{
            PSTypeName  = 'ElektoCron.Run'
            Id          = $entry.Job
            Due         = ConvertTo-CronDateTime $entry.Due
            Started     = ConvertTo-CronDateTime $entry.Started
            Ended       = ConvertTo-CronDateTime $entry.Ended
            Duration    = if ($null -ne $entry.Seconds) { [timespan]::FromSeconds([double]$entry.Seconds) } else { $null }
            # Succeeded, Failed or Skipped
            Status      = $entry.Status
            # Why it failed (the reasons of OnFailure), or why it was skipped: StillRunning or Expired
            Reason      = $entry.Reason
            ExitCode    = $entry.ExitCode
            Attempts    = $entry.Attempts
            # By hand, with Invoke-CronJob
            Manual      = [bool]$entry.Manual
            # Who asked for it, with Request-CronJob
            RequestedBy = $entry.RequestedBy
            Message     = $entry.Message
            RunId       = $entry.RunId
        }
    }
}

function New-CronRunId {
    [guid]::NewGuid().ToString('n').Substring(0, 12)
}

function Test-CronRunEnded {
    # The end of that run is in the history, be it shown or not, and even if its line is damaged
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$JobId, [Parameter(Mandatory)][string]$RunId)

    $text = Read-CronText (Get-CronStatePath $Schedule "history/$JobId.jsonl")
    [bool]$text -and $text.Contains("`"$RunId`"")
}

function Test-CronRunKnown {
    # The executor started for that run did get to it. The record goes away after the end is in the history,
    # hence the order
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$JobId, [Parameter(Mandatory)][string]$RunId)

    if (Get-CronRunRecord -Schedule $Schedule -JobId $JobId | Where-Object { $_.RunId -eq $RunId }) { return $true }
    Test-CronRunEnded -Schedule $Schedule -JobId $JobId -RunId $RunId
}

function Update-CronRunRecord {
    <#
    .SYNOPSIS
    Looks at the runs in progress and settles the interrupted ones.

    .DESCRIPTION
    When the executor is gone, the run counts as failed. If its program is still alive, it keeps its place
    (no other run of the job starts over it) until it ends or its timeout is up, when it is killed.

    Returns the ids of the jobs that are running, and adds to Notices the failures found.
    #>
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[object]]$Notices)

    $busy = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($run in @(Get-CronRunRecord -Schedule $Schedule)) {
        $log = @{ Schedule = $Schedule; JobId = $run.Job }
        if ($run.Unreadable) {
            # It cannot be told whether the job is running: better late than twice
            Write-CronLog @log -Level WARN -Message "The record of a run could not be read, and no other run starts until it can: $($run.Unreadable)"
            [void]$busy.Add($run.Job)
            continue
        }
        if (Test-CronProcess $run.ExecutorId $run.ExecutorStart) {
            [void]$busy.Add($run.Job)
            continue
        }

        # The end may be recorded already: the executor died before removing the record, or left it because
        # it could not kill the program
        $ended = Test-CronRunEnded -Schedule $Schedule -JobId $run.Job -RunId $run.RunId
        $alive = Test-CronProcess $run.ProgramId $run.ProgramStart
        if ($ended -and -not $alive) {
            Remove-CronRunRecord $run
            continue
        }

        $message = if ($run.Damaged) { "A run that began at $(Format-CronStamp $run.Started) or before was interrupted, and its record is damaged: the machine may have lost power." }
        else { "The run due $(Format-CronStamp $run.Due) was interrupted: its executor (PID $($run.ExecutorId)) is gone." }
        $told = $run.Interrupted -or $ended
        if (-not $told) {
            $note = if ($alive) { " Its program (PID $($run.ProgramId)) is still going, and no other run starts until it ends." } else { '' }
            Write-CronLog @log -Level ERROR -Message "$message$note"
            if (-not $run.Manual) { $Notices.Add(@{ JobId = $run.Job; Reason = 'Interrupted'; Message = "$message$note"; Due = $run.Due }) }
        }

        if ($alive) {
            $deadline = ConvertTo-CronDateTime $run.Deadline
            if (-not $deadline -or (Get-Date) -lt $deadline) {
                [void]$busy.Add($run.Job)
                if (-not $told) {
                    $run.Interrupted = $true
                    Save-CronRunRecord -Schedule $Schedule -Record $run
                }
                continue
            }
            $kill = try {
                $process = [Diagnostics.Process]::GetProcessById([int]$run.ProgramId)
                try { Stop-CronProcessTree $process } finally { $process.Dispose() }
            }
            catch {
                # It ended in the meantime
                [pscustomobject]@{ Gone = $true; Problem = $null }
            }
            if (-not $kill.Gone) {
                Write-CronLog @log -Level ERROR -Message "The program of the interrupted run (PID $($run.ProgramId)) went past its timeout and could not be killed; no other run starts until it ends. $($kill.Problem)"
                [void]$busy.Add($run.Job)
                if (-not $told) {
                    $run.Interrupted = $true
                    Save-CronRunRecord -Schedule $Schedule -Record $run
                }
                continue
            }
            Write-CronLog @log -Level ERROR -Message "The program of the interrupted run (PID $($run.ProgramId)) went past its timeout and was killed, along with the processes under it."
            if ($ended) {
                Remove-CronRunRecord $run
                continue
            }
        }

        try {
            Add-CronHistory -Schedule $Schedule -Entry ([ordered]@{
                    RunId = $run.RunId; Job = $run.Job; Due = $run.Due; Started = $run.Started; Ended = $null; Seconds = $null
                    Status = 'Failed'; Reason = 'Interrupted'; ExitCode = $null; Attempts = $run.Attempt; Manual = $run.Manual
                    RequestedBy = $run.RequestedBy; Message = $message
                })
            Remove-CronRunRecord $run
        }
        catch {
            # The record stays, and the next call tries again
            Write-CronLog @log -Level WARN -Message "The interrupted run could not go to the history: $(Get-CronErrorMessage $_)"
        }
    }
    , $busy
}

function Get-CronActiveRun {
    # The runs in progress, for whoever asks from outside
    param([Parameter(Mandatory)]$Schedule)

    foreach ($run in Get-CronRunRecord -Schedule $Schedule | Sort-Object { $_.Started }, { $_.Job }) {
        $supervised = Test-CronProcess $run.ExecutorId $run.ExecutorStart -Outside
        $programAlive = Test-CronProcess $run.ProgramId $run.ProgramStart -Outside
        if (-not $supervised -and -not $programAlive) { continue }
        [pscustomobject]@{
            PSTypeName = 'ElektoCron.ActiveRun'
            Id         = $run.Job
            Due        = ConvertTo-CronDateTime $run.Due
            Started    = ConvertTo-CronDateTime $run.Started
            Attempt    = $run.Attempt
            Deadline   = ConvertTo-CronDateTime $run.Deadline
            ExecutorId = if ($supervised) { $run.ExecutorId } else { $null }
            ProgramId  = if ($programAlive) { $run.ProgramId } else { $null }
            Manual     = [bool]$run.Manual
            # Whether the executor is alive, to enforce the timeout and record the end
            Supervised = $supervised
        }
    }
}

function Get-CronLastRun {
    # The last run that counts as one: skipping it is not a result
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$JobId)

    Read-CronHistory -Schedule $Schedule -JobId $JobId | Where-Object Status -NE Skipped | Select-Object -Last 1
}
