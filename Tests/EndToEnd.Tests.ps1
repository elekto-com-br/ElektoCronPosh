BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force
}

Describe 'Real scheduler and executor' {

    It 'the scheduler starts a pwsh executor that runs the job and logs its end' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id e2e -Windows 'echo end to end' -Unix 'echo end to end')

        $dispatch = Invoke-CronScheduler $path -Now (Get-Date)
        $dispatch.ExecutorId | Should -BeGreaterThan 0

        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 300
            $log = (Get-TestLog $path) -join "`n"
        } until ($log -like '*Ended, succeeded*' -or (Get-Date) -gt $deadline)

        # The executor still saves the result and releases the lock after the last line of the log
        Wait-Process -Id $dispatch.ExecutorId -Timeout 30 -ErrorAction SilentlyContinue

        $log | Should -BeLike "*[[]e2e[]] Started the run due*executor PID $($dispatch.ExecutorId)*"
        $log | Should -BeLike "*[[]$($dispatch.ExecutorId.ToString().PadLeft(6))[]] [[]e2e[]] Starting the run due*"
        $log | Should -BeLike '*> end to end*'
        $log | Should -BeLike '*Ended, succeeded*'
    }

    It 'runs a job with an interval, for the time it was due' {
        $now = Get-Date
        $start = $now.Date.AddHours($now.Hour).AddMinutes($now.Minute - 3 * 451)
        $path = New-TestSchedule -Jobs (New-ShellJob -Id speed -Windows 'echo due %ELEKTOCRON_SCHEDULED_TIME%' -Unix 'echo due $ELEKTOCRON_SCHEDULED_TIME' `
                -Attributes "every=`"07:31:00`" startingAt=`"$($start.ToString('yyyy-MM-ddTHH:mm'))`"")

        $dispatch = Invoke-CronScheduler $path -Now $now
        Wait-Process -Id $dispatch.ExecutorId -Timeout 60 -ErrorAction SilentlyContinue

        (Get-TestLog $path) -join "`n" | Should -BeLike "*> due $($start.AddMinutes(3 * 451).ToString('s'))*"
        $job = Get-CronJob $path
        $job.LastResult | Should -Be 'Succeeded'
        $job.NextRun | Should -Be $start.AddMinutes(4 * 451)
    }

    It 'the demo jobs of New-CronSchedule run, the download at the second attempt' {
        $path = (New-CronSchedule (Join-Path $TestDrive 'demo')).FullName
        # Each one in its own executor, all at the same time
        $dispatches = foreach ($id in (Get-CronJob $path).Id) { Request-CronJob $path $id -WarningAction SilentlyContinue }
        $dispatches.Count | Should -Be 4
        $started = @(Invoke-CronScheduler $path)
        $started.Count | Should -Be 4
        Wait-Process -Id $started.ExecutorId -Timeout 60 -ErrorAction SilentlyContinue
        (Get-CronJob $path).LastResult | Should -Be @('Succeeded', 'Succeeded', 'Succeeded', 'Succeeded')
        (Get-CronHistory $path morning-download).Attempts | Should -Be 2
        (Get-TestLog $path) -join "`n" | Should -BeLike "*Backing up 'Main database'.*"
    }

    It 'a run killed halfway is found by the next call, which starts the job again' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id killed -Windows (Get-SleepCommand 60) -Unix "$(Get-SleepCommand 60); true")
        $now = Get-Date
        $dispatch = Invoke-CronScheduler $path -Now $now

        $deadline = (Get-Date).AddSeconds(30)
        do { Start-Sleep -Milliseconds 200; $job = Get-CronJob $path } until ($job.ProgramId -or (Get-Date) -gt $deadline)
        $job.ExecutorId | Should -Be $dispatch.ExecutorId
        $job.RunningSince | Should -Not -BeNullOrEmpty

        # The executor first: its program is left behind, and keeps the job from starting again
        Stop-Process -Id $job.ExecutorId -Force
        Wait-Process -Id $job.ExecutorId -Timeout 10 -ErrorAction SilentlyContinue
        @(Invoke-CronScheduler $path -Now $now.AddMinutes(1)).Count | Should -Be 0

        $program = [Diagnostics.Process]::GetProcessById($job.ProgramId)
        $program.Kill($true)
        $program.WaitForExit(10000) | Should -BeTrue
        $again = @(Invoke-CronScheduler $path -Now $now.AddMinutes(2))
        try {
            $again.Count | Should -Be 1
            (Get-CronHistory $path).Reason | Should -Be 'Interrupted'
        }
        finally {
            Stop-Process -Id $again[0].ExecutorId -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
            $left = (Get-CronJob $path).ProgramId
            if ($left) { [Diagnostics.Process]::GetProcessById($left).Kill($true) }
        }
    }

    It 'ends the process with code 1 when the call fails, as the Task Scheduler and cron see it' {
        $pwsh = (Get-Process -Id $PID).Path
        $call = { param($Path) & $pwsh -NoProfile -NonInteractive -Command "Import-Module '$ModuleManifestPath'; Invoke-CronScheduler -Path '$Path'" *> $null; $LASTEXITCODE }
        $path = New-TestSchedule -Jobs '<Job id="daily" cron="0 22 * * *" executable="shell" enabled="false" />'
        & $call $path | Should -Be 0

        # The lock cannot be opened: a directory is in its place
        $lock = Get-TestStatePath $path 'scheduler.lock'
        Remove-Item -LiteralPath $lock
        New-Item -ItemType Directory $lock | Out-Null
        & $call $path | Should -Be 1
        (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*The call of the scheduler failed*'
        Remove-Item -LiteralPath $lock

        (Get-Content $path -Raw).Replace('22', '99') | Set-Content $path -Encoding utf8
        & $call $path | Should -Be 1
        Remove-Item -LiteralPath $path
        & $call $path | Should -Be 1
    }

    It 'stops at the first error, and ends with code 1, when <Case>' -ForEach @(
        @{ Case = 'the disk of the schedule is not there'; Command = "Invoke-CronScheduler -Path '<disk>jobs/s.xml'"; Message = "*The schedule file '*s.xml' does not exist*" }
        @{ Case = 'the disk of the state is not there'; Command = "Invoke-CronScheduler -Path '<state>'"; Message = '*state*' }
        @{ Case = 'the stylesheet is not one'; Command = "Convert-CronSchedule '<state>' '<file>' '<folder>/out.xml'"; Message = '*could not be generated from*Data at the root level is invalid*' }
        @{ Case = 'the new schedule goes where there is a file'; Command = "New-CronSchedule '<file>'"; Message = '*could not be created in*' }
        @{ Case = 'the new schedule cannot be written'; Command = "New-CronSchedule '<folder>'"; Message = '*Nothing was written*Get-DailyFile.ps1*' }
    ) {
        # A disk that is not there, or what comes closest to it on Linux, even for root
        $disk = if ($IsWindows) { 'QWXYZ'.ToCharArray() | ForEach-Object { "${_}:/" } | Where-Object { -not [IO.Directory]::Exists($_) } | Select-Object -First 1 } else { '/proc/none/' }
        $state = New-TestSchedule -Settings "<Settings stateDirectory=`"${disk}state`" />" -Jobs '<Job id="a" cron="0 22 * * *" executable="shell" />'
        $folder = Split-Path $state
        $file = Join-Path $folder 'file.txt'
        Set-Content $file 'not XML'
        New-Item -ItemType Directory (Join-Path $folder 'scripts' 'Get-DailyFile.ps1') -Force | Out-Null
        $line = $Command.Replace('<disk>', $disk).Replace('<state>', $state).Replace('<file>', $file).Replace('<folder>', $folder)
        $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command "`$PSStyle.OutputRendering = 'PlainText'; Import-Module '$ModuleManifestPath'; $line; 'it went on'" 2>&1
        $LASTEXITCODE | Should -Be 1
        $text = ($output -join ' ') -replace '[\s|]+', ' '
        $text | Should -BeLike $Message
        $text | Should -Not -BeLike '*it went on*'
        Test-Path (Join-Path $folder 'schedule.xml') | Should -BeFalse
    }

    It 'reports, from another process, what the scheduler finds' {
        $path = New-TestSchedule -OnFailure '<OnFailure><Run executable="shell" arguments="exit" /></OnFailure>' -Jobs '<Job id="daily" cron="0 22 * * *" executable="shell" />'
        Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
        Invoke-CronScheduler $path -Now '2026-10-07 10:00' | Out-Null
        $deadline = (Get-Date).AddSeconds(30)
        # The file leaves the outbox after the notice goes out
        do {
            Start-Sleep -Milliseconds 300
            $log = (Get-TestLog $path) -join "`n"
            $left = @(Get-ChildItem (Get-TestStatePath $path 'outbox')).Count
        } until (($log -like '*`[OnFailure`] Attempt 1 ended*' -and $left -eq 0) -or (Get-Date) -gt $deadline)
        $log | Should -BeLike '*`[daily`] The run due 2026-10-06 22:00 was missed*`[OnFailure`] Attempt 1 ended*'
        $left | Should -Be 0
    }

    It 'reports the failure from the executor' {
        $path = New-TestSchedule -OnFailure '<OnFailure><Run executable="shell" arguments="exit" /></OnFailure>' -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        $dispatch = Invoke-CronScheduler $path -Now (Get-Date)
        Wait-Process -Id $dispatch.ExecutorId -Timeout 60 -ErrorAction SilentlyContinue
        (Get-TestLog $path) -join "`n" | Should -BeLike '*`[OnFailure`] Attempt 1 ended*'
        (Get-CronStatus $path).Problems.Reason | Should -Be 'ExitCode'
    }
}
