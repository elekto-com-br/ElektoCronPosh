BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:everyMinute = '<Job id="every-minute" cron="* * * * *" executable="shell" />'
}

Describe 'Invoke-CronScheduler' {

    BeforeEach {
        # No real process: the history says that the executor ran the job
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId
            2147483000
        }
    }

    It 'on the first call evaluates only the current minute' {
        $path = New-TestSchedule -Jobs $everyMinute
        $result = @(Invoke-CronScheduler $path -Now '2026-10-06 10:05:30')
        $result.Count | Should -Be 1
        $result[0].ScheduledTime | Should -Be ([datetime]'2026-10-06 10:05')
        $result[0].ExecutorId | Should -Be 2147483000
        $result[0].Coalesced | Should -Be 0
    }

    It 'does not repeat in the same minute and goes on in the next one' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-CronScheduler $path -Now '2026-10-06 10:05:00' | Out-Null
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05:59').Count | Should -Be 0
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:06:01').Count | Should -Be 1
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 2 -Exactly
    }

    It 'called every five minutes, starts what came due in between and merges the late runs into one' {
        $path = New-TestSchedule -Jobs "$everyMinute <Job id=`"at-1003`" cron=`"3 10 * * *`" executable=`"shell`" />"
        Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
        $result = Invoke-CronScheduler $path -Now '2026-10-06 10:05'

        $every = $result | Where-Object Id -EQ 'every-minute'
        $every.ScheduledTime | Should -Be ([datetime]'2026-10-06 10:05')
        $every.Coalesced | Should -Be 4

        ($result | Where-Object Id -EQ 'at-1003').ScheduledTime | Should -Be ([datetime]'2026-10-06 10:03')
        (Get-TestLog $path) -join "`n" | Should -BeLike '*4 earlier late run(s)*'
    }

    It 'does not start a disabled job, nor what it owes from when it was disabled' {
        $path = New-TestSchedule -Jobs '<Job id="off" cron="3 10 * * *" executable="shell" enabled="false" />'
        Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
        (Get-Content $path -Raw).Replace('enabled="false"', '') | Set-Content $path -Encoding utf8
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:06').Count | Should -Be 0
    }

    It 'a new job owes nothing from before the previous call' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
        (Get-Content $path -Raw).Replace($everyMinute, '<Job id="before" cron="4 10 * * *" executable="shell" /><Job id="after" cron="7 10 * * *" executable="shell" />') |
            Set-Content $path -Encoding utf8
        (Invoke-CronScheduler $path -Now '2026-10-06 10:10').Id | Should -Be 'after'
    }

    It 'with an invalid schedule, logs the error and fails' {
        $path = New-TestSchedule -Settings '<Settings logDirectory="my-logs" />' -Jobs '<Job id="a" cron="61 * * * *" executable="shell" />'
        { Invoke-CronScheduler $path -Now '2026-10-06 10:05' } | Should -Throw
        $log = Get-TestLog $path -LogDirectory (Join-Path (Split-Path $path) 'my-logs')
        $log -join "`n" | Should -BeLike '*ERROR*The schedule cannot be used, nothing was started*61*'
    }

    It 'with the schedule file missing, fails without creating a log directory in its place' {
        $path = New-TestSchedule
        Remove-Item -LiteralPath $path
        { Invoke-CronScheduler $path -Now '2026-10-06 10:05' } | Should -Throw '*does not exist*'
        @(Get-ChildItem (Split-Path $path) -Force).Count | Should -Be 0
    }

    It 'with -WhatIf neither starts nor writes anything' {
        $path = New-TestSchedule -Jobs $everyMinute
        $result = @(Invoke-CronScheduler $path -Now '2026-10-06 10:05' -WhatIf)
        $result.Count | Should -Be 1
        $result[0].ExecutorId | Should -BeNullOrEmpty
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 0 -Exactly
        (Get-ChildItem (Split-Path $path) -Force).Name | Should -Be 'test.xml'
    }

    It 'deletes the logs older than logRetentionDays, once a day' {
        $path = New-TestSchedule -Settings '<Settings logRetentionDays="10" />' -Jobs ''
        $logs = Join-Path (Split-Path $path) 'logs'
        New-Item -ItemType Directory $logs | Out-Null
        foreach ($name in 'test-20260901.log', 'test-20260930.log', 'other-20260901.log', 'test-x-20260901.log') {
            Set-Content (Join-Path $logs $name) 'x'
        }

        Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null

        $remaining = (Get-ChildItem $logs -Filter '*.log').Name
        $remaining | Should -Not -Contain 'test-20260901.log'
        $remaining | Should -Contain 'test-20260930.log'
        $remaining | Should -Contain 'other-20260901.log'
        $remaining | Should -Contain 'test-x-20260901.log'

        Set-Content (Join-Path $logs 'test-20260902.log') 'x'
        Invoke-CronScheduler $path -Now '2026-10-06 10:06' | Out-Null
        Test-Path (Join-Path $logs 'test-20260902.log') | Should -BeTrue
    }

    Context 'calendar' {

        BeforeAll {
            $script:business = @{
                Calendars = '<Calendar name="br" holidays="br.txt" />'
                Files     = @{ 'br.txt' = $TestHolidays }
                Jobs      = '<Job id="business" cron="* * * * *" executable="shell" calendar="br" />'
            }
        }

        It 'does not start on a day that does not meet the condition, and logs it once a day' {
            $path = New-TestSchedule @business
            @(Invoke-CronScheduler $path -Now '2026-11-20 10:00').Count | Should -Be 0
            @(Invoke-CronScheduler $path -Now '2026-11-20 10:01').Count | Should -Be 0
            @((Get-TestLog $path) | Where-Object { $_ -like '*Does not run on 2026-11-20 (Friday)*BusinessDay(br)*' }).Count | Should -Be 1
        }

        It 'at midnight, starts the run of the previous day, which meets the condition' {
            $path = New-TestSchedule @business
            Invoke-CronScheduler $path -Now '2026-11-19 23:55' | Out-Null
            $result = Invoke-CronScheduler $path -Now '2026-11-20 00:00'
            $result.ScheduledTime | Should -Be ([datetime]'2026-11-19 23:59')
        }

        It 'logs an error and does not start when the calendar does not cover the date' {
            $path = New-TestSchedule @business
            @(Invoke-CronScheduler $path -Now '2027-01-04 10:00').Count | Should -Be 0
            @(Invoke-CronScheduler $path -Now '2027-01-04 10:01').Count | Should -Be 0
            (Get-TestLog $path) -join "`n" | Should -BeLike "*ERROR*[[]business[]] Not started: Calendar 'br' covers 2026-01-01 to 2027-01-01*"
            @(Get-CronHistory $path).Count | Should -Be 1     # once a day, or it would push the runs out of the history
            (Get-CronJob $path -WarningAction SilentlyContinue).LastResult | Should -Be 'Calendar'
        }
    }

    Context 'delay' {

        It 'after missed calls, starts what is not later than maxDelay and reports the rest' {
            $path = New-TestSchedule -Defaults '<Defaults maxDelay="00:10:00" />' -Jobs @'
<Job id="hurried" cron="5 10 * * *" executable="shell" />
<Job id="patient" cron="5 10 * * *" executable="shell" maxDelay="02:00:00" />
<Job id="frequent" cron="*/5 * * * *" executable="shell" />
'@
            Invoke-CronScheduler $path -Now '2026-10-06 10:01' | Out-Null
            $result = Invoke-CronScheduler $path -Now '2026-10-06 11:02'

            ($result | Where-Object Id -EQ patient).ScheduledTime | Should -Be ([datetime]'2026-10-06 10:05')
            # The lost runs of a frequent job are merged into the one that starts now
            ($result | Where-Object Id -EQ frequent).ScheduledTime | Should -Be ([datetime]'2026-10-06 11:00')
            $result.Id | Should -Not -Contain 'hurried'

            (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*`[hurried`] The run due 2026-10-06 10:05 was missed*00:10:00*'
            (Get-CronHistory $path | Where-Object Reason -EQ Missed).Id | Should -Be 'hurried'
        }

        It 'starts a run that is exactly maxDelay late' {
            $path = New-TestSchedule -Jobs '<Job id="edge" cron="5 10 * * *" executable="shell" maxDelay="00:15:00" />'
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:20').Count | Should -Be 1
        }

        It 'counts the missed runs of several days' {
            $path = New-TestSchedule -Jobs '<Job id="daily" cron="0 22 * * *" executable="shell" />'
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            Invoke-CronScheduler $path -Now '2026-10-09 10:00' | Out-Null
            (Get-TestLog $path) -join "`n" | Should -BeLike '*3 runs were missed, the last one due 2026-10-08 22:00*'
        }

        It 'a time that the clock skips at the start of daylight saving time is not late' {
            InModuleScope ElektoCronPosh {
                $zone = [TimeZoneInfo]::FindSystemTimeZoneById('America/New_York')
                # On 2026-03-08, 02:00 became 03:00
                Get-CronLateness -Due '2026-03-08 02:30' -Now '2026-03-08 03:05' -Zone $zone | Should -Be ([timespan]'00:05:00')
                Get-CronLateness -Due '2026-03-08 01:30' -Now '2026-03-08 01:35' -Zone $zone | Should -Be ([timespan]'00:05:00')
            }
        }
    }

    Context 'clock' {

        It 'does not evaluate minutes again when the clock goes back a little, and says so once' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 11:05' | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:10').Count | Should -Be 0
            @(Invoke-CronScheduler $path -Now '2026-10-06 11:05').Count | Should -Be 0
            @(Invoke-CronScheduler $path -Now '2026-10-06 11:06').Count | Should -Be 1
            @((Get-TestLog $path) -like '*WARN*The clock went back*2026-10-06 11:05*already evaluated*').Count | Should -Be 1
        }

        It 'goes on from the new time when the clock had jumped far ahead' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
            Invoke-CronScheduler $path -Now '2027-10-06 10:05' | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:07').Count | Should -Be 1
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:08').Count | Should -Be 1
            (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*taken as having been wrong*'
        }
    }

    Context 'state' {

        It 'exits without doing anything if another call is in progress' {
            $path = New-TestSchedule -Jobs $everyMinute
            $lockPath = Get-TestStatePath $path 'scheduler.lock'
            New-Item -ItemType Directory (Split-Path $lockPath) | Out-Null
            $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
            try { @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0 } finally { $lock.Dispose() }
            (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*previous call of the scheduler is still in progress*'
        }

        It 'starts nothing, and fails, if the state cannot be saved; the next call starts it' {
            $path = New-TestSchedule -Jobs '<Job id="at-1005" cron="5 10 * * *" executable="shell" />'
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            # A directory in the place of the temporary file: writing it is refused, as it would be on a full disk
            $obstacle = Get-TestStatePath $path "state.json.$PID.tmp"
            New-Item -ItemType Directory $obstacle | Out-Null
            { Invoke-CronScheduler $path -Now '2026-10-06 10:05' } | Should -Throw
            Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 0 -Exactly
            (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*The call of the scheduler failed*'
            Remove-Item -LiteralPath $obstacle
            (Invoke-CronScheduler $path -Now '2026-10-06 10:10').ScheduledTime | Should -Be ([datetime]'2026-10-06 10:05')
        }

        It 'waits for a program that is reading the state' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
            $statePath = Get-TestStatePath $path 'state.json'
            $ready = Join-Path (Split-Path $path) 'ready'
            $reader = Start-ThreadJob {
                $file = [IO.File]::Open($using:statePath, 'Open', 'Read', 'Read')
                [IO.File]::WriteAllText($using:ready, 'x')
                Start-Sleep -Milliseconds 1500
                $file.Dispose()
            }
            while (-not (Test-Path $ready)) { Start-Sleep -Milliseconds 20 }
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:06').Count | Should -Be 1
            $reader | Wait-Job | Remove-Job
            (Get-TestState $path).LastCall | Should -Be '2026-10-06T10:06:00'
        }

        It 'starts over when the state is unreadable' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
            Set-Content (Get-TestStatePath $path 'state.json') '{ "Jobs": '
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:06').Count | Should -Be 1
            (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*unreadable and was discarded*'
        }

        It 'refuses the state of another account' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
            Mock -ModuleName ElektoCronPosh Get-CronAccount { 'DOMAIN\other' }
            { Invoke-CronScheduler $path -Now '2026-10-06 10:06' } | Should -Throw '*belongs to *and this is DOMAIN\other*'
            { Invoke-CronJob $path every-minute } | Should -Throw '*belongs to *and this is DOMAIN\other*'
        }

        It 'refuses the state of another schedule with the same name, but not its own after it moved' {
            $path = New-TestSchedule -Settings '<Settings stateDirectory="../shared" />' -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
            $other = New-TestSchedule -Settings '<Settings stateDirectory="../shared" />' -Jobs $everyMinute
            { Invoke-CronScheduler $other -Now '2026-10-06 10:06' } | Should -Throw "*in use by another schedule, '$path'*"
            Remove-Item -LiteralPath $path
            @(Invoke-CronScheduler $other -Now '2026-10-06 10:06').Count | Should -Be 1
            Remove-Item -LiteralPath (Join-Path $TestDrive 'shared') -Recurse
        }

        It 'forgets a job taken out of its file, which owes nothing if it comes back' {
            $path = New-TestSchedule -Jobs '<Job id="a" cron="5 10 * * *" executable="shell" /><Job id="b" cron="* * * * *" executable="shell" />'
            $complete = Get-Content $path -Raw
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            $complete.Replace('<Job id="a" cron="5 10 * * *" executable="shell" />', '') | Set-Content $path -Encoding utf8
            (Invoke-CronScheduler $path -Now '2026-10-06 10:05').Id | Should -Be 'b'
            (Get-TestState $path).Jobs.Keys | Should -Be 'b'
            Invoke-CronScheduler $path -Now '2026-10-06 10:06' | Out-Null
            Set-Content $path $complete -Encoding utf8
            (Invoke-CronScheduler $path -Now '2026-10-06 10:10').Id | Should -Be 'b'
            @((Get-TestLog $path) -like '*WARN*No longer in the schedule: a.').Count | Should -Be 1
        }

        It 'runs nothing from the past when the state is deleted or the expression changes' {
            $path = New-TestSchedule -Jobs '<Job id="a" cron="0 22 * * *" executable="shell" maxDelay="12:00:00" />'
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            (Get-Content $path -Raw).Replace('0 22 * * *', '0 9 * * *') | Set-Content $path -Encoding utf8
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
            Remove-Item -LiteralPath (Join-Path (Split-Path $path) 'state') -Recurse
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:10').Count | Should -Be 0
        }
    }

    Context 'executor that does not run the job' {

        BeforeEach {
            Mock -ModuleName ElektoCronPosh Start-CronJobProcess { 2147483000 }
        }

        It 'starts another one at the next call, up to three, and then reports the failure' {
            $path = New-TestSchedule -Jobs '<Job id="lost" cron="0 10 * * *" executable="shell" maxDelay="01:00:00" />'
            (Invoke-CronScheduler $path -Now '2026-10-06 10:00').Try | Should -Be 1
            (Invoke-CronScheduler $path -Now '2026-10-06 10:05').Try | Should -Be 2
            $third = Invoke-CronScheduler $path -Now '2026-10-06 10:10'
            $third.Try | Should -Be 3
            $third.ScheduledTime | Should -Be ([datetime]'2026-10-06 10:00')
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:15').Count | Should -Be 0
            (Get-CronJob $path).LastResult | Should -Be 'NotStarted'
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:20').Count | Should -Be 0
            @(Get-CronHistory $path).Count | Should -Be 1
        }

        It 'does not insist beyond maxDelay' {
            $path = New-TestSchedule -Jobs '<Job id="lost" cron="0 10 * * *" executable="shell" maxDelay="00:04:00" />'
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
            (Get-CronHistory $path).Reason | Should -Be 'NotStarted'
        }

        It 'gives way to a newer run' {
            $path = New-TestSchedule -Jobs $everyMinute
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            $next = Invoke-CronScheduler $path -Now '2026-10-06 10:01'
            $next.ScheduledTime | Should -Be ([datetime]'2026-10-06 10:01')
            $next.Try | Should -Be 1
            $next.Coalesced | Should -Be 1
        }

        It 'does not start another while the first is still loading' {
            $sleeper = Start-TestSleeper 30
            try {
                $script:sleeperId = $sleeper.Id
                Mock -ModuleName ElektoCronPosh Start-CronJobProcess { $script:sleeperId }
                $path = New-TestSchedule -Jobs '<Job id="slow" cron="0 10 * * *" executable="shell" />'
                Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
                (Get-TestState $path).Jobs.slow.Pending.ExecutorId | Should -Be $sleeper.Id
                @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
                (Get-TestState $path).Jobs.slow.Pending | Should -Not -BeNullOrEmpty
            }
            finally {
                $sleeper.Kill()
            }
        }
    }

    Context 'interrupted run' {

        It 'counts as failed, and lets the next one start' {
            $path = New-TestSchedule -Jobs $everyMinute
            $record = Add-TestRunRecord $path every-minute
            (Invoke-CronScheduler $path -Now '2026-10-06 10:05').Id | Should -Be 'every-minute'
            Test-Path $record | Should -BeFalse
            (Get-CronHistory $path | Where-Object Reason -EQ Interrupted).Due | Should -Be ([datetime]'2026-10-06 10:00')
            (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*The run due 2026-10-06 10:00 was interrupted*'
        }

        It 'keeps its place while its program is alive, and reports it only once' {
            $sleeper = Start-TestSleeper 30
            try {
                $path = New-TestSchedule -Jobs $everyMinute
                $record = Add-TestRunRecord $path every-minute @{ ProgramId = $sleeper.Id; ProgramStart = Get-TestProcessStart $sleeper.Id; Deadline = '2099-01-01T00:00:00' }
                @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
                @(Invoke-CronScheduler $path -Now '2026-10-06 10:06').Count | Should -Be 0
                Test-Path $record | Should -BeTrue
                @((Get-TestLog $path) -like '*was interrupted*is still going*').Count | Should -Be 1

                $sleeper.Kill()
                $sleeper.WaitForExit()
                @(Invoke-CronScheduler $path -Now '2026-10-06 10:07').Count | Should -Be 1
                @(Get-CronHistory $path | Where-Object Reason -EQ Interrupted).Count | Should -Be 1
            }
            finally {
                if (-not $sleeper.HasExited) { $sleeper.Kill() }
            }
        }

        It 'has its program killed when the timeout is up' {
            $sleeper = Start-TestSleeper 30
            $path = New-TestSchedule -Jobs $everyMinute
            Add-TestRunRecord $path every-minute @{ ProgramId = $sleeper.Id; ProgramStart = Get-TestProcessStart $sleeper.Id; Deadline = '2026-10-06T10:01:00' } | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 1
            $sleeper.WaitForExit(5000) | Should -BeTrue
            (Get-TestLog $path) -join "`n" | Should -BeLike '*went past its timeout and was killed*'
        }

        It 'does not take another process with the same PID for its program' {
            $path = New-TestSchedule -Jobs $everyMinute
            Add-TestRunRecord $path every-minute @{ ProgramId = $PID; ProgramStart = 'another'; Deadline = '2026-10-06T10:01:00' } | Out-Null
            @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 1
            (Get-TestLog $path) -join "`n" | Should -Not -BeLike '*killed*'
        }
    }

    Context 'included file that goes away' {

        BeforeEach {
            $script:sub = '<Schedule><Jobs><Job id="sub" cron="5 10 * * *" executable="shell" /></Jobs></Schedule>'
            $script:path = New-TestSchedule -Jobs "<Include path=`"sub.xml`" /> $everyMinute" -Files @{ 'sub.xml' = $sub }
            $script:subPath = Join-Path (Split-Path $path) 'sub.xml'
        }

        It 'the other jobs go on, and its own catch up when it comes back' {
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            Remove-Item -LiteralPath $subPath
            (Invoke-CronScheduler $path -Now '2026-10-06 10:05').Id | Should -Be 'every-minute'
            Invoke-CronScheduler $path -Now '2026-10-06 10:06' | Out-Null
            Set-Content $subPath $sub -Encoding utf8
            (Invoke-CronScheduler $path -Now '2026-10-06 10:10').Id | Sort-Object | Should -Be @('every-minute', 'sub')

            $log = Get-TestLog $path
            @($log -like '*ERROR*sub.xml*are stopped*does not exist*').Count | Should -Be 1
            @($log -like '*sub.xml*no longer has problems*').Count | Should -Be 1
        }

        It 'from a folder included with wildcards, the log says which jobs left' {
            (Get-Content $path -Raw).Replace('sub.xml', 's*.xml') | Set-Content $path -Encoding utf8
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            Remove-Item -LiteralPath $subPath
            Invoke-CronScheduler $path -Now '2026-10-06 10:01' | Out-Null
            (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*No longer in the schedule: sub.*'
            (Get-CronStatus $path).Problems | Where-Object Reason -EQ Include | Should -BeNullOrEmpty
            Invoke-CronScheduler $path -Now '2026-10-06 10:06' | Out-Null
            Set-Content $subPath $sub -Encoding utf8
            (Invoke-CronScheduler $path -Now '2026-10-06 10:10').Id | Sort-Object | Should -Be @('every-minute', 'sub')
            @((Get-TestLog $path) -like '*Back in the schedule: sub.').Count | Should -Be 1
        }

        It 'what was due while it was away for too long is missed' {
            Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
            Remove-Item -LiteralPath $subPath
            Invoke-CronScheduler $path -Now '2026-10-06 12:00' | Out-Null
            Set-Content $subPath $sub -Encoding utf8
            (Invoke-CronScheduler $path -Now '2026-10-06 14:00').Id | Should -Be 'every-minute'
            (Get-CronHistory $path sub).Reason | Should -Be 'Missed'
            # Who reads the message should look at the file, and not at the task
            (Get-CronHistory $path sub).Message | Should -BeLike "*the file '$subPath' was missing or had problems*"
        }
    }
}
