# What people ask of the scheduler, with Disable-CronJob, Enable-CronJob and Request-CronJob.
#
#   disabled/<job>.json          the job does not start until the file goes away
#   enabled/<job>.json           when the job was enabled again: it owes nothing from before that
#   requests/<job>.<runid>.json  a run to start at the next call of the scheduler
#
# Who asks is usually another account, an administrator, and what one account writes the other may not be able
# to change, or even to read. So each thing asked is a file of its own, only the scheduler writes state.json and
# the log, and what matters is in the name of the file, in case its content cannot be read.

# For how long a request waits for the scheduler to be called, or for the previous run to end. Past that, a run
# that nobody is waiting for any more would be a surprise
$script:CronRequestLife = [timespan]::FromHours(1)

function Initialize-CronControl {
    # The folders belong to the account of the scheduler, which has to be able to delete what others put there
    param([Parameter(Mandatory)]$Schedule)

    foreach ($kind in 'disabled', 'enabled', 'requests') {
        $directory = Get-CronStatePath $Schedule $kind
        if (-not [IO.Directory]::Exists($directory)) { [void][IO.Directory]::CreateDirectory($directory) }
    }
}

function Save-CronControl {
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$Name)

    $directory = Get-CronStatePath $Schedule
    $new = -not [IO.Directory]::Exists($directory)
    try {
        Write-CronJson -Path (Join-CronPath $directory "$Name.json") -Data ([ordered]@{
                Time    = Format-CronTime (Get-Date) $script:CronStamp
                Account = Get-CronAccount
            })
    }
    catch {
        throw (Format-CronStateProblem -Verb 'write to' -Path $directory -ErrorRecord $_)
    }
    if ($new) {
        Write-Warning ("The scheduler was never called for this schedule on this machine, and its state, in '$directory', was created now, by " +
            "$(Get-CronAccount). The account that will call the scheduler has to be able to write there.")
    }
}

function Read-CronControl {
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$Kind)

    foreach ($path in Get-CronStateFile $Schedule $Kind) {
        $data = $null
        try {
            $text = Read-CronText $path
            if ($null -eq $text) { continue }
            $data = $text | ConvertFrom-Json -AsHashtable -DateKind String
        }
        catch {
            Write-Verbose "Only the name of '$path' can be used: $(Get-CronErrorMessage $_)"
        }
        if ($data -isnot [Collections.IDictionary]) { $data = @{} }
        [pscustomobject]@{
            Name    = [IO.Path]::GetFileNameWithoutExtension($path)
            Time    = (ConvertTo-CronDateTime $data.Time) ?? [IO.File]::GetLastWriteTime($path)
            Account = if ($data.Account) { [string]$data.Account -replace '\p{C}', ' ' } else { '(unknown)' }
            Path    = $path
        }
    }
}

function Merge-CronDisabled {
    # Applies to the jobs of the schedule what Disable-CronJob turned off
    param([Parameter(Mandatory)]$Schedule)

    $disabled = @{}
    foreach ($file in Read-CronControl $Schedule disabled) { $disabled[$file.Name] = $file }
    foreach ($job in $Schedule.Jobs) {
        if (-not ($file = $disabled[$job.Id])) { continue }
        $job.Enabled = $false
        $job.DisabledSince = $file.Time
        $job.DisabledBy = $file.Account
    }
}

function Get-CronRequest {
    # The runs asked for with Request-CronJob, oldest first
    param([Parameter(Mandatory)]$Schedule)

    foreach ($file in Read-CronControl $Schedule requests | Sort-Object Time) {
        if ($file.Name -notmatch '^(?<job>.+)\.(?<run>[0-9a-f]{12})$') { continue }
        [pscustomobject]@{
            PSTypeName  = 'ElektoCron.Request'
            Id          = $Matches.job
            Requested   = $file.Time
            RequestedBy = $file.Account
            RunId       = $Matches.run
            Path        = $file.Path
            # It was started, or dropped: the file can go
            Settled     = $false
        }
    }
}

function Get-CronWaitingRequest {
    # For whoever asks from outside: those that the next call of the scheduler will take
    param([Parameter(Mandatory)]$Schedule)

    $now = Get-Date
    Get-CronRequest $Schedule | Where-Object {
        (Get-CronLateness -Due $_.Requested -Now $now) -le $script:CronRequestLife -and
        -not (Test-CronRunKnown -Schedule $Schedule -JobId $_.Id -RunId $_.RunId)
    }
}
