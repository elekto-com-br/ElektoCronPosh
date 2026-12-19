# State on disk, in <stateDirectory>/<schedule name>:
#
#   scheduler.lock        held by a call of the scheduler, so that two never run together
#   state.json            what the scheduler knows: the last call and, per job, the last evaluated minute
#   locks/<job>.lock      held by the executor while the job runs (when allowOverlap is false)
#   running/<job>.*.json  one per run in progress: who runs it, since when and until when
#   history/<job>.jsonl   the last runs of the job, one JSON object per line
#   notices.json          when each failure notice last went out
#   outbox/*.json         failures found by the scheduler, on their way to the process that notifies them
#   disabled/, enabled/, requests/  what people ask of the scheduler; see Control.ps1
#
# These files are internal: read them through Get-CronStatus, Get-CronJob and Get-CronHistory.
#
# Locks are files opened without sharing: if the process dies, the operating system closes the file and
# the lock releases itself. Other programs (a backup, an antivirus) also open files now and then, so
# every access insists for a while before giving up.

function Get-CronStatePath {
    param([Parameter(Mandatory)]$Schedule, [string]$Child)

    $directory = Join-CronPath $Schedule.StateDirectory $Schedule.Name
    if ($Child) { Join-CronPath $directory $Child } else { $directory }
}

function Format-CronStateProblem {
    # Who could not do what, and where: the account that reads or asks is often not the one of the scheduler
    param([Parameter(Mandatory)][ValidateSet('read', 'write to')][string]$Verb, [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][Management.Automation.ErrorRecord]$ErrorRecord)

    $hint = if ($IsWindows -and $ErrorRecord.Exception.GetBaseException() -is [UnauthorizedAccessException]) { ' An administrator needs an elevated console.' }
    "$(Get-CronAccount) cannot $Verb the state in '$Path': $(Get-CronErrorMessage $ErrorRecord)$hint"
}

function Test-CronDiskGone {
    # The path is in a drive that this machine does not have now. By the list of the drives: whether the root exists
    # is another question, and the account may not be allowed to look at it
    param([Parameter(Mandatory)][string]$Path)

    $root = [IO.Path]::GetPathRoot($Path)
    $IsWindows -and $root -match '^[a-z]:\\$' -and $root -notin [IO.Directory]::GetLogicalDrives()
}

function Get-CronStateFile {
    # The files in a folder of the state. A folder that does not exist has none; one that this account cannot read, or
    # in a disk that is not there, is an error. [IO.Directory]::Exists says no to them all, and a job that is off would
    # pass for one that is on
    param([Parameter(Mandatory)]$Schedule, [string]$Folder)

    $path = Get-CronStatePath $Schedule $Folder
    try {
        [IO.Directory]::GetFiles($path, '*.json')
    }
    catch {
        if ($_.Exception.GetBaseException() -is [IO.DirectoryNotFoundException] -and -not (Test-CronDiskGone $path)) { return }
        throw (Format-CronStateProblem -Verb read -Path $path -ErrorRecord $_)
    }
}

function Assert-CronStateAccess {
    # For the commands that any account can call: better an error than an answer with something missing
    param([Parameter(Mandatory)]$Schedule)

    foreach ($folder in '', 'disabled', 'history', 'requests', 'running') { [void]@(Get-CronStateFile $Schedule $folder) }
}

function Test-CronSharingViolation {
    # Somebody else has the file open, as opposed to a full disk, a missing permission and so on.
    # The codes are those of Windows (32 and 33), of Linux (11) and of macOS (35)
    param([Parameter(Mandatory)][Exception]$Exception)

    while ($Exception -is [Management.Automation.MethodInvocationException] -and $Exception.InnerException) {
        $Exception = $Exception.InnerException
    }
    $Exception -is [IO.IOException] -and ($Exception.HResult -band 0xFFFF) -in 32, 33, 11, 35
}

function Initialize-CronDirectory {
    param([Parameter(Mandatory)][string]$FilePath)

    $directory = [IO.Path]::GetDirectoryName($FilePath)
    if (-not [IO.Directory]::Exists($directory)) { [void][IO.Directory]::CreateDirectory($directory) }
}

function Open-CronExclusive {
    # Opens, creating it if needed, a file that nobody else may have open. Returns the FileStream, or
    # $null if somebody still has it after Wait; any other problem is thrown
    param([Parameter(Mandatory)][string]$Path, [timespan]$Wait = [timespan]::FromSeconds(3))

    Initialize-CronDirectory $Path
    $limit = [Environment]::TickCount64 + [long]$Wait.TotalMilliseconds
    while ($true) {
        try {
            return [IO.File]::Open($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        }
        catch {
            if (-not (Test-CronSharingViolation $_.Exception)) { throw }
            if ([Environment]::TickCount64 -ge $limit) { return $null }
            Start-Sleep -Milliseconds (Get-Random -Minimum 20 -Maximum 80)
        }
    }
}

function Read-CronText {
    # Reads a file without getting in the way of whoever writes it; $null if it does not exist
    param([Parameter(Mandatory)][string]$Path)

    $limit = [Environment]::TickCount64 + 3000
    while ($true) {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
            $reader = [IO.StreamReader]::new($stream)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
        catch {
            if ($_.Exception.InnerException -is [IO.FileNotFoundException] -or
                $_.Exception.InnerException -is [IO.DirectoryNotFoundException]) { return $null }
            if (-not (Test-CronSharingViolation $_.Exception) -or [Environment]::TickCount64 -ge $limit) { throw }
            Start-Sleep -Milliseconds 30
        }
    }
}

function Write-CronJson {
    # Writes to a temporary file and swaps it in, so that a reader never sees a half-written file. On
    # Windows the swap is refused while somebody reads the old one; insists for a while, then throws
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Data)

    Initialize-CronDirectory $Path
    $temp = "$Path.$PID.tmp"
    try {
        # All the way to the disk before the swap, or a power cut could leave the new name with nothing in it
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($Data | ConvertTo-Json -Depth 6))
        $stream = [IO.File]::Create($temp)
        try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        $limit = [Environment]::TickCount64 + 5000
        while ($true) {
            try {
                [IO.File]::Move($temp, $Path, $true)
                return
            }
            catch {
                $busy = $_.Exception.InnerException -is [UnauthorizedAccessException] -or (Test-CronSharingViolation $_.Exception)
                if (-not $busy -or [Environment]::TickCount64 -ge $limit) { throw }
                Start-Sleep -Milliseconds 50
            }
        }
    }
    finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Remove-CronFile {
    # Insists while some other program has the file open. Returns what prevented it, or nothing
    param([Parameter(Mandatory)][string]$Path, [timespan]$Wait = [timespan]::FromSeconds(3))

    $limit = [Environment]::TickCount64 + [long]$Wait.TotalMilliseconds
    while ($true) {
        try {
            [IO.File]::Delete($Path)
            return
        }
        catch {
            if ($_.Exception.GetBaseException() -is [IO.DirectoryNotFoundException]) { return }
            if ([Environment]::TickCount64 -ge $limit) { return Get-CronErrorMessage $_ }
            Start-Sleep -Milliseconds 50
        }
    }
}

function Read-CronState {
    param([Parameter(Mandatory)]$Schedule)

    $state = @{ Account = $null; Path = $null; LastCall = $null; LastLogCleanup = $null; LogProblem = $null; Jobs = @{}; Includes = @{} }
    $path = Get-CronStatePath $Schedule 'state.json'
    $text = Read-CronText $path
    if ($null -eq $text) { return $state }

    try {
        $data = $text | ConvertFrom-Json -AsHashtable -DateKind String
        if ($data -isnot [Collections.IDictionary]) { throw 'There is nothing in it.' }
        $state.Account = $data.Account
        $state.Path = $data.Path
        $state.LastCall = ConvertTo-CronDateTime $data.LastCall
        $state.LastLogCleanup = ConvertTo-CronDateTime $data.LastLogCleanup
        $state.LogProblem = $data.LogProblem
        # psbase: a job can be called 'keys'
        foreach ($key in $data.Jobs.psbase.Keys) { $state.Jobs[$key] = $data.Jobs[$key] }
        foreach ($key in $data.Includes.psbase.Keys) { $state.Includes[$key] = $data.Includes[$key] }
    }
    catch {
        Write-CronLog -Schedule $Schedule -Level WARN -Message "The state in '$path' is unreadable and was discarded: $(Get-CronErrorMessage $_)"
        $state.Jobs = @{}
        $state.Includes = @{}
    }
    $state
}

function Save-CronState {
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][hashtable]$State)

    Write-CronJson -Path (Get-CronStatePath $Schedule 'state.json') -Data ([ordered]@{
            Path           = $State.Path
            Account        = $State.Account
            LastCall       = if ($State.LastCall) { Format-CronTime $State.LastCall $script:CronStamp } else { $null }
            LastLogCleanup = if ($State.LastLogCleanup) { Format-CronTime $State.LastLogCleanup 'yyyy-MM-dd' } else { $null }
            LogProblem     = $State.LogProblem
            Includes       = $State.Includes
            Jobs           = $State.Jobs
        })
}

function Assert-CronAccount {
    # The state belongs to the account that created it. Two accounts taking turns on the same state would
    # run each job now as one, now as the other, and leave files the other cannot write
    param([Parameter(Mandatory)]$Schedule, [string]$Account)

    $current = Get-CronAccount
    if (-not $Account -or $Account -eq $current) { return }
    throw ("The state in '$(Get-CronStatePath $Schedule)' belongs to $Account, and this is $current. All the jobs of a schedule run as " +
        'one account: run this as that account, or give the other one a schedule file of its own, with its own stateDirectory. ' +
        'To have a job run now, from any account, use Request-CronJob. ' +
        'To hand the schedule over to this account, delete that directory.')
}
