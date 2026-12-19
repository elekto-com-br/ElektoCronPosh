BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force
}

Describe 'Invoke-CronJob' {

    It 'runs the program, sends its output to the log and saves the result' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id echo -Windows 'echo line one& echo line two 1>&2' -Unix 'echo line one; echo line two 1>&2')
        $result = Invoke-CronJob $path echo

        $result.Succeeded | Should -BeTrue
        $result.ExitCode | Should -Be 0
        $result.Attempts | Should -Be 1

        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike '*OUT *`[echo`]*> line one*'
        $log | Should -BeLike '*ERR *`[echo`]*> line two*'
        $log | Should -BeLike '*Manual run*'
        $log | Should -BeLike '*Ended, succeeded*'

        $job = Get-CronJob $path echo
        $job.LastSucceeded | Should -BeTrue
        $job.LastExitCode | Should -Be 0
        $job.LastRun | Should -Not -BeNullOrEmpty
        $job.LastResult | Should -Be 'Succeeded'
        $job.RunningSince | Should -BeNullOrEmpty
        (Get-ChildItem (Get-TestStatePath $path 'running')).Count | Should -Be 0
    }

    It 'keeps the last runs in the history' {
        $path = New-TestSchedule -Settings '<Settings historyRuns="2" />' -Jobs (New-ShellJob -Id a -Windows 'exit 4' -Unix 'exit 4')
        foreach ($i in 1..5) { Invoke-CronJob $path a -ScheduledTime "2026-10-06 10:0$i" | Out-Null }
        $history = @(Get-CronHistory $path)
        $history.Due.Minute | Should -Be @(4, 5)
        $history[1].Status | Should -Be 'Failed'
        $history[1].Reason | Should -Be 'ExitCode'
        $history[1].ExitCode | Should -Be 4
        $history[1].Manual | Should -BeTrue
        @(Get-CronHistory $path -Last 1).Due.Minute | Should -Be 5
    }

    It 'passes the job, the time and the attempt to the program' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id environment `
                -Windows 'echo %ELEKTOCRON_JOB_ID%^|%ELEKTOCRON_SCHEDULED_TIME%^|%ELEKTOCRON_ATTEMPT%^|%ELEKTOCRON_SCHEDULE%' `
                -Unix 'echo "$ELEKTOCRON_JOB_ID|$ELEKTOCRON_SCHEDULED_TIME|$ELEKTOCRON_ATTEMPT|$ELEKTOCRON_SCHEDULE"')
        Invoke-CronJob $path environment -ScheduledTime '2026-10-06 22:00' | Out-Null
        (Get-TestLog $path) -join "`n" | Should -BeLike "*> environment|2026-10-06T22:00:00|1|$path*"
    }

    It 'tells the program when it will be killed' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id deadline -Windows 'echo %ELEKTOCRON_DEADLINE%' -Unix 'echo $ELEKTOCRON_DEADLINE' -Attributes 'timeout="01:00:00"')
        $before = Get-Date
        Invoke-CronJob $path deadline | Out-Null
        ((Get-TestLog $path) -join "`n") -match '> (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)' | Should -BeTrue
        $minutes = ([datetime]$Matches[1] - $before).TotalMinutes
        $minutes | Should -BeGreaterThan 59.9
        $minutes | Should -BeLessThan 61
    }

    It 'runs in the directory of the schedule when nothing says otherwise' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id where -Windows 'cd' -Unix 'pwd')
        Invoke-CronJob $path where | Out-Null
        (Get-TestLog $path) -join "`n" | Should -BeLike "*> $(Split-Path $path)*"
    }

    It 'repeats the failed attempt, up to retries times' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3' -Attributes 'retries="2" retryInterval="00:00:01"')
        $result = Invoke-CronJob $path failing

        $result.Succeeded | Should -BeFalse
        $result.Attempts | Should -Be 3
        $result.ExitCode | Should -Be 3
        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike '*Attempt 3 of 3*'
        $log | Should -BeLike '*All 3 attempts failed*'
        (Get-CronJob $path failing).LastSucceeded | Should -BeFalse
    }

    It 'stops trying when an attempt succeeds' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id second -Windows 'if %ELEKTOCRON_ATTEMPT%==2 (exit 0) else (exit 1)' `
                -Unix '[ $ELEKTOCRON_ATTEMPT = 2 ]' -Attributes 'retries="5" retryInterval="00:00:01"')
        $result = Invoke-CronJob $path second
        $result.Succeeded | Should -BeTrue
        $result.Attempts | Should -Be 2
    }

    It 'takes the codes in successExitCodes as success' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id one -Windows 'exit 1' -Unix 'exit 1' -Attributes 'successExitCodes="0 1" retries="3"')
        $result = Invoke-CronJob $path one
        $result.Succeeded | Should -BeTrue
        $result.Attempts | Should -Be 1
    }

    It 'kills the process, and those it created, on timeout' {
        # On Unix, the second command keeps the shell from replacing itself with sleep
        $path = New-TestSchedule -Jobs (New-ShellJob -Id slow -Windows (Get-SleepCommand 29) -Unix "$(Get-SleepCommand 29); true" -Attributes 'timeout="00:00:02"')
        $before = @(Get-Process $SleeperName -ErrorAction SilentlyContinue).Id

        $elapsed = Measure-Command { $script:result = Invoke-CronJob $path slow }

        $result.TimedOut | Should -BeTrue
        $result.Succeeded | Should -BeFalse
        $elapsed.TotalSeconds | Should -BeLessThan 10
        (Get-TestLog $path) -join "`n" | Should -BeLike '*exceeded the timeout of 00:00:02.0*'
        @(Get-Process $SleeperName -ErrorAction SilentlyContinue | Where-Object Id -NotIn $before).Count | Should -Be 0
    }

    It 'does not get stuck when a grandchild process holds the output after the program ends' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id grandchild -Windows "start /b $(Get-SleepCommand 11)" -Unix "$(Get-SleepCommand 11) &" -Attributes 'timeout="00:01:00"')
        $before = @(Get-Process $SleeperName -ErrorAction SilentlyContinue).Id
        try {
            $elapsed = Measure-Command { $script:result = Invoke-CronJob $path grandchild }
            $result.Succeeded | Should -BeTrue
            $elapsed.TotalSeconds | Should -BeLessThan 10
            (Get-TestLog $path) -join "`n" | Should -BeLike '*output is still open*'
        }
        finally {
            # The grandchild is still alive, with the directory of the test as its working directory
            Get-Process $SleeperName -ErrorAction SilentlyContinue | Where-Object Id -NotIn $before | Stop-Process -Force
        }
    }

    It 'skips the run while the previous one of the same job has not ended' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id single -Windows 'exit 0' -Unix 'exit 0')
        Add-TestRunRecord $path single @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID } | Out-Null

        $result = Invoke-CronJob $path single

        $result.Skipped | Should -BeTrue
        $result.Attempts | Should -Be 0
        (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*was skipped: the previous run, due 2026-10-06 10:00, has not ended yet*'
        (Get-CronHistory $path).Status | Should -Be 'Skipped'
        $job = Get-CronJob $path
        $job.LastResult | Should -BeNullOrEmpty        # being skipped is not a result
        $job.ExecutorId | Should -Be $PID
        $job.RunningSince | Should -Be ([datetime]'2026-10-06 10:00:01')
    }

    It 'with allowOverlap, runs even with the previous run in progress' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id parallel -Windows 'exit 0' -Unix 'exit 0' -Attributes 'allowOverlap="true"')
        Add-TestRunRecord $path parallel @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID } | Out-Null
        (Invoke-CronJob $path parallel).Succeeded | Should -BeTrue
    }

    It 'does not lose the run because another program has the lock file open' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id single -Windows 'exit 0' -Unix 'exit 0')
        $lockPath = Get-TestStatePath $path 'locks/single.lock'
        New-Item -ItemType Directory (Split-Path $lockPath) -Force | Out-Null
        $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            (Invoke-CronJob $path single).Succeeded | Should -BeTrue
        }
        finally {
            $lock.Dispose()
        }
        (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*held by a program that is not a run of it*'
    }

    It 'does not run, and says why, when the state cannot be written' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id a -Windows 'echo ran' -Unix 'echo ran')
        # A directory where the lock should be: opening it is refused, as it would be without permission
        New-Item -ItemType Directory (Get-TestStatePath $path 'locks/a.lock') -Force | Out-Null
        { Invoke-CronJob $path a } | Should -Throw
        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike '*ERROR*`[a`] The run due * did not begin*denied*'
        $log | Should -Not -BeLike '*> ran*'
    }

    It 'logs the failure when the executable does not exist' {
        $path = New-TestSchedule -Executables '<Executable name="gone" path="no/such/program.exe" />' -Jobs '<Job id="a" cron="* * * * *" executable="gone" />'
        $result = Invoke-CronJob $path a
        $result.Succeeded | Should -BeFalse
        (Get-TestLog $path) -join "`n" | Should -BeLike "*ERROR*did not start*program.exe*"
        (Get-CronHistory $path).Reason | Should -Be 'NotStarted'
    }

    It 'decodes the output with outputEncoding' {
        $path = New-TestSchedule -Executables '<Executable name="pwsh" path="pwsh" arguments="-NoProfile -NonInteractive -Command" outputEncoding="utf-8" />' `
            -Jobs '<Job id="accent" cron="* * * * *" executable="pwsh" arguments="[Console]::OutputEncoding = [Text.UTF8Encoding]::new(); ''ação'' " />'
        Invoke-CronJob $path accent | Out-Null
        (Get-TestLog $path) -join "`n" | Should -BeLike '*> ação*'
    }

    It 'refuses a job that does not exist' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        { Invoke-CronJob $path b } | Should -Throw -ExpectedMessage "*'b' does not exist*"
    }

    It 'points at an included file that cannot be used when the job is not found' {
        $path = New-TestSchedule -Jobs '<Include path="gone.xml" />'
        { Invoke-CronJob $path b } | Should -Throw -ExpectedMessage "*'b' does not exist*gone.xml*"
    }

    It 'runs a job of an included file' {
        $path = New-TestSchedule -Jobs '<Include path="sub/jobs.xml" />' -Files @{ 'sub/jobs.xml' = "<Schedule><Jobs>$(New-ShellJob -Id where -Windows 'cd' -Unix 'pwd')</Jobs></Schedule>" }
        (Invoke-CronJob $path where).Succeeded | Should -BeTrue
        (Get-TestLog $path) -join "`n" | Should -BeLike "*> $(Join-Path (Split-Path $path) 'sub')*"
    }
}

Describe 'Log' {

    It 'loses no line when several write at once' {
        $path = New-TestSchedule
        1..4 | ForEach-Object -ThrottleLimit 4 -Parallel {
            $module = Import-Module $using:ModuleManifestPath -PassThru
            & $module {
                param($Path, $Writer)
                $schedule = Import-CronSchedule $Path
                foreach ($number in 1..100) { Write-CronLog -Schedule $schedule -JobId "w$Writer" -Message "line $number" }
            } $using:path $_
        }
        $lines = [IO.File]::ReadAllLines((Get-ChildItem (Join-Path (Split-Path $path) 'logs')).FullName)
        $lines.Count | Should -Be 400
        @($lines -notmatch '^\d{4}-\d\d-\d\d .*\[w[1-4]\] line \d+$').Count | Should -Be 0
    }
}
