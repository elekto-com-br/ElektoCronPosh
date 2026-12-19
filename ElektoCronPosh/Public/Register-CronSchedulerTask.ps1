<#
.SYNOPSIS
Registers the task that calls the scheduler in the Windows Task Scheduler.

.DESCRIPTION
The task runs pwsh (the same that runs this command) with Invoke-CronScheduler on the schedule file,
every five minutes, unless IntervalMinutes says otherwise, with no end date. A new instance does not
start while the previous one runs, and each one has ten minutes to end, which is plenty: the scheduler
only starts the executors and exits. The jobs outlive the call, the time limit of the task and a stop of
the task.

A job starts at the first call after its time, so at most IntervalMinutes late. The calls fall on round
minutes (0, 5, 10...), and jobs due at those minutes start on time.

If the module is installed in a PSModulePath directory, the task imports it by name, and an update of
the module takes effect without registering the task again. If it is being used straight from a folder,
the task imports that manifest.

Without Credential, the task runs as the current user and only while they are logged on, in a hidden
window that may flash at every call. On a server, give the service account in Credential: the task then
runs whether or not the user is logged on, without any window. That is the account that needs the
permissions the jobs use.

Windows only. On other systems, call Invoke-CronScheduler from cron or a systemd timer.

.PARAMETER Path
The schedule file.

.PARAMETER IntervalMinutes
Minutes between the calls, from 1 to 60. Five, when omitted. With one, the jobs start in the minute they
are due, at the cost of a pwsh process every minute.

.PARAMETER TaskName
The name of the task. "ElektoCron <schedule name>", when omitted.

.PARAMETER TaskPath
The folder of the task in the Task Scheduler. \ElektoCron\, when omitted.

.PARAMETER Credential
The account that runs the task. The password goes to the Task Scheduler and does not stay in the
console history.

.PARAMETER Force
Replaces a task of the same name.

.EXAMPLE
Register-CronSchedulerTask -Path D:\Jobs\schedule.xml -Credential (Get-Credential DOMAIN\svc-jobs)

.EXAMPLE
Register-CronSchedulerTask -Path D:\Jobs\schedule.xml -WhatIf

Shows the task that would be registered.
#>
function Register-CronSchedulerTask {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [ValidateRange(1, 60)]
        [int]$IntervalMinutes = 5,

        [string]$TaskName,

        [string]$TaskPath = '\ElektoCron\',

        [pscredential]$Credential,

        [switch]$Force
    )

    if (-not $IsWindows) {
        throw 'Register-CronSchedulerTask only exists on Windows. On other systems, call Invoke-CronScheduler from cron or a systemd timer, or run Invoke-CronScheduler -Continuous as a service.'
    }

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    Write-CronIncludeWarning $schedule
    $tight = @($schedule.Jobs | Where-Object { $_.Enabled -and $_.MaxDelay.TotalMinutes -lt 2 * $IntervalMinutes } | ForEach-Object { $_.Id })
    if ($tight) {
        Write-Warning "One missed call is enough for these jobs to lose a run, because their maxDelay is shorter than twice the interval of $IntervalMinutes minute(s): $($tight -join ', ')."
    }
    if (-not $TaskName) { $TaskName = "ElektoCron $($schedule.Name)" }

    $command = 'Import-Module {0}; Invoke-CronScheduler -Path {1}' -f
    (ConvertTo-CronPwshLiteral (Get-CronModuleReference)), (ConvertTo-CronPwshLiteral $schedule.Path)
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -Command ' + (ConvertTo-CronWindowsArgument $command)

    $action = New-ScheduledTaskAction -Execute (Get-CronPwshPath) -Argument $arguments -WorkingDirectory $schedule.Directory
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $task = New-ScheduledTask -Action $action -Trigger $trigger -Settings $settings `
        -Description "Starts the jobs of '$($schedule.Path)' (ElektoCronPosh)."

    if (-not $PSCmdlet.ShouldProcess("$TaskPath$TaskName", "Register the task: $(Get-CronPwshPath) $arguments")) { return }

    $register = @{ TaskName = $TaskName; TaskPath = $TaskPath; InputObject = $task; Force = $Force }
    if ($Credential) {
        $register.User = $Credential.UserName
        $register.Password = $Credential.GetNetworkCredential().Password
    }
    Register-ScheduledTask @register
}
