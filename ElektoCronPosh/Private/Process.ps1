function Start-CronPwsh {
    <#
    .SYNOPSIS
    Starts, without waiting, a pwsh that loads this module and runs a command. Returns its PID.

    .DESCRIPTION
    The executors run in their own processes so that the scheduler ends within seconds, however long the
    jobs take.

    On Windows the process is started through ShellExecute, with a hidden window and without
    inheriting the scheduler's handles; if it did, whoever waited for the scheduler's output would be
    stuck until the job ended. On other systems it is started by a /bin/sh that leaves it in the
    background and answers with its PID.
    #>
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string]$Command)

    $pwsh = Get-CronPwshPath
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command',
        "Import-Module -Name $(ConvertTo-CronPwshLiteral $script:ModuleManifest); $Command")

    if ($IsWindows) {
        $startInfo = [Diagnostics.ProcessStartInfo]::new($pwsh)
        $startInfo.Arguments = ($arguments | ForEach-Object { ConvertTo-CronWindowsArgument $_ }) -join ' '
        $startInfo.UseShellExecute = $true
        $startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
        $startInfo.WorkingDirectory = $Schedule.Directory
    }
    else {
        $quoted = (@($pwsh) + $arguments | ForEach-Object { "'" + ($_ -replace "'", "'\''") + "'" }) -join ' '
        $startInfo = [Diagnostics.ProcessStartInfo]::new('/bin/sh')
        $startInfo.ArgumentList.Add('-c')
        $startInfo.ArgumentList.Add("$quoted </dev/null >/dev/null 2>&1 & echo `$!")
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardOutput = $true
        $startInfo.WorkingDirectory = $Schedule.Directory
    }

    $process = [Diagnostics.Process]::Start($startInfo)
    try {
        if ($IsWindows) { return $process.Id }

        # The shell's own PID is of no use: it ends right away. The output only has the PID of the
        # new process, whose own output goes elsewhere, so reading it does not wait for the job
        $answer = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        [int]$answer.Trim()
    }
    finally {
        $process.Dispose()
    }
}

function Start-CronJobProcess {
    # Starts the executor of a run. RunId is how the scheduler will know that it did run
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$ScheduledTime,
        [Parameter(Mandatory)][string]$RunId, [string]$RequestedBy)

    $command = 'Invoke-CronJob -Path {0} -Id {1} -ScheduledTime {2} -RunId {3}' -f
        (ConvertTo-CronPwshLiteral $Schedule.Path), (ConvertTo-CronPwshLiteral $Job.Id),
        (ConvertTo-CronPwshLiteral (Format-CronTime $ScheduledTime $script:CronStamp)), (ConvertTo-CronPwshLiteral $RunId)
    if ($RequestedBy) { $command += " -RequestedBy $(ConvertTo-CronPwshLiteral $RequestedBy)" }
    Start-CronPwsh -Schedule $Schedule -Command $command
}

function Resolve-CronExecutable {
    # Path of the program to run; a bare name is looked up in the PATH
    param([Parameter(Mandatory)]$Executable)

    if ($Executable.IsBareName) {
        $command = Get-Command -Name $Executable.Path -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if (-not $command) {
            throw "Executable '$($Executable.Name)': '$($Executable.Path)' was not found in the PATH."
        }
        return $command.Source
    }

    if (-not [IO.File]::Exists($Executable.Path)) {
        throw "Executable '$($Executable.Name)': the file '$($Executable.Path)' does not exist."
    }
    $Executable.Path
}

function Stop-CronProcessTree {
    <#
    .SYNOPSIS
    Kills a process and those it created. Returns an object with Gone (it did end) and Problem.

    .DESCRIPTION
    The tree is the one of now: a process whose parent already ended is not found. Problem can come with
    Gone, when the process ended but one under it could not be killed.
    #>
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)

    $problem = $null
    try { $Process.Kill($true) }
    catch {
        $exception = $_.Exception.GetBaseException()
        $problem = $exception.Message
    }
    $gone = try { $Process.WaitForExit(10000) } catch { $false }
    if (-not $gone -and -not $problem) { $problem = 'It did not end in ten seconds.' }
    [pscustomobject]@{ Gone = $gone; Problem = $problem }
}

function Get-CronChildModulePath {
    # The PSModulePath for a program, on Windows. pwsh puts its own folders in it, and a Windows PowerShell
    # (powershell.exe) that inherited them would load modules made for pwsh, which fail there. Another pwsh
    # puts them back by itself
    $own = @(
        Join-Path $PSHOME 'Modules'
        Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PowerShell' 'Modules'
        $documents = [Environment]::GetFolderPath('MyDocuments')
        if ($documents) { Join-Path $documents 'PowerShell' 'Modules' }
    )
    ($env:PSModulePath -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -notin $own }) -join ';'
}

function Invoke-CronJobAttempt {
    <#
    .SYNOPSIS
    Runs one attempt of the job, sending its output to the log as it happens.

    .DESCRIPTION
    OnStarted is called with the process as soon as it starts.

    On timeout, the process is killed along with the processes under it. StillAlive tells that it could not
    be. If the program ends but its output stays open (a grandchild process that inherited the output and is
    still alive), reading stops five seconds later.
    #>
    param(
        [Parameter(Mandatory)]$Schedule,
        [Parameter(Mandatory)]$Job,
        [hashtable]$Environment = @{},
        [int]$Attempt = 1,
        [int]$Attempts = 1,
        [scriptblock]$OnStarted
    )

    $result = [ordered]@{ Attempt = $Attempt; Reason = 'NotStarted'; Message = $null; ExitCode = $null; TimedOut = $false; StillAlive = $false; Succeeded = $false; Duration = [timespan]::Zero }
    $log = @{ Schedule = $Schedule; JobId = $Job.Id }

    try {
        $file = Resolve-CronExecutable -Executable $Job.Executable
    }
    catch {
        $result.Message = "The program did not start: $(Get-CronErrorMessage $_)"
        Write-CronLog @log -Level ERROR -Message "Attempt $Attempt of ${Attempts}: $($result.Message)"
        return [pscustomobject]$result
    }

    $startInfo = [Diagnostics.ProcessStartInfo]::new($file, $Job.AllArguments)
    $startInfo.WorkingDirectory = $Job.WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    if ($Job.Executable.OutputEncoding) {
        $startInfo.StandardOutputEncoding = $Job.Executable.OutputEncoding
        $startInfo.StandardErrorEncoding = $Job.Executable.OutputEncoding
    }
    if ($IsWindows) { $startInfo.Environment['PSModulePath'] = Get-CronChildModulePath }
    foreach ($name in $Environment.Keys) { $startInfo.Environment[$name] = [string]$Environment[$name] }

    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $process = [Diagnostics.Process]::Start($startInfo)
    }
    catch {
        $result.Message = "The program did not start: $(Get-CronErrorMessage $_)"
        Write-CronLog @log -Level ERROR -Message "Attempt $Attempt of ${Attempts}: $($result.Message)"
        return [pscustomobject]$result
    }

    try {
        $childId = $process.Id
        if ($OnStarted) { & $OnStarted $childId }
        # A program that ended already may have closed its end
        try { $process.StandardInput.Close() } catch { Write-Verbose "Standard input: $($_.Exception.Message)" }
        $commandLine = (@((ConvertTo-CronWindowsArgument $file), $Job.AllArguments) | Where-Object { $_ }) -join ' '
        Write-CronLog @log -Message "Attempt $Attempt of $Attempts started (PID $childId): $commandLine"

        $streams = @(
            @{ Reader = $process.StandardOutput; Level = 'OUT'; Open = $true; Task = $null }
            @{ Reader = $process.StandardError; Level = 'ERR'; Open = $true; Task = $null }
        )
        foreach ($stream in $streams) { $stream.Task = $stream.Reader.ReadLineAsync() }

        # Takes the lines that are ready, up to a limit: a program that writes without a pause always has one
        # more, and the timeout has to be looked at
        $buffer = [System.Collections.Generic.List[string]]::new()
        $drain = {
            foreach ($stream in $streams) {
                for ($taken = 0; $taken -lt 2000 -and $stream.Open -and $stream.Task.IsCompleted; $taken++) {
                    $line = $null
                    try { $line = $stream.Task.GetAwaiter().GetResult() } catch { $line = $null }
                    if ($null -eq $line) {
                        $stream.Open = $false
                    }
                    else {
                        $buffer.Add((Format-CronLogLine -Level $stream.Level -JobId $Job.Id -Message "$childId> $line"))
                        $stream.Task = $stream.Reader.ReadLineAsync()
                    }
                }
            }
            $more = $buffer.Count -gt 0
            if ($more) {
                Add-CronLogLine -Schedule $Schedule -Line $buffer.ToArray()
                foreach ($line in $buffer) { Write-Verbose $line }
                $buffer.Clear()
            }
        }

        # What is left to read after the end
        $finish = {
            $limit = $stopwatch.Elapsed.TotalSeconds + 5
            do { . $drain } while ($more -and $stopwatch.Elapsed.TotalSeconds -lt $limit)
        }

        $exitSeenAt = $null
        while ($true) {
            . $drain

            $open = @($streams | Where-Object { $_.Open })
            if ($process.HasExited) {
                if ($open.Count -eq 0) { break }
                if ($null -eq $exitSeenAt) {
                    $exitSeenAt = $stopwatch.Elapsed
                }
                elseif (($stopwatch.Elapsed - $exitSeenAt).TotalSeconds -ge 5) {
                    Write-CronLog @log -Level WARN -Message "Process $childId ended but its output is still open, probably held by a process it created. Reading stopped."
                    break
                }
            }

            $remaining = $Job.Timeout - $stopwatch.Elapsed
            if ($remaining -le [timespan]::Zero) {
                $result.TimedOut = $true
                break
            }

            $wait = [int][Math]::Min(500, [Math]::Max(1, $remaining.TotalMilliseconds))
            if ($open.Count -gt 0) {
                [void][Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($open | ForEach-Object { $_.Task }), $wait)
            }
            else {
                [void]$process.WaitForExit($wait)
            }
        }

        if ($result.TimedOut) {
            $kill = Stop-CronProcessTree $process
            . $finish
            $result.Duration = $stopwatch.Elapsed
            $result.Reason = 'Timeout'
            $result.StillAlive = -not $kill.Gone
            $past = "went past its timeout of $(Format-CronDuration $Job.Timeout)"
            $result.Message = if ($kill.Gone) { "The program $past and was killed." }
            else { "The program $past and could not be killed: it is still going (PID $childId). $($kill.Problem)" }
            $how = if (-not $kill.Gone) { "could not be killed: it is still going (PID $childId). $($kill.Problem)" }
            elseif ($kill.Problem) { "was killed (PID $childId), but not everything under it: $($kill.Problem)" }
            else { "was killed (PID $childId and the processes under it)." }
            Write-CronLog @log -Level ERROR -Message "Attempt $Attempt exceeded the timeout of $(Format-CronDuration $Job.Timeout) and $how"
        }
        else {
            [void]$process.WaitForExit(10000)
            . $finish
            $result.Duration = $stopwatch.Elapsed
            $result.ExitCode = $process.ExitCode
            $result.Succeeded = $Job.SuccessExitCodes -contains $process.ExitCode
            $result.Reason = if ($result.Succeeded) { $null } else { 'ExitCode' }
            $result.Message = "The program ended with code $($process.ExitCode)."
            $level = if ($result.Succeeded) { 'INFO' } else { 'ERROR' }
            Write-CronLog @log -Level $level -Message "Attempt $Attempt ended with code $($process.ExitCode) in $(Format-CronDuration $result.Duration)."
        }
    }
    finally {
        $process.Dispose()
    }

    [pscustomobject]$result
}
