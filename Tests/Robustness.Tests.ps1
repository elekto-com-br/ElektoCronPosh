BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:daily = '<Job id="daily" cron="0 10 * * *" executable="shell" />'
}

# What the machine does to an unattended scheduler: damaged files, processes that do not die, odd names

Describe 'Programs' {

    It 'kills at the timeout a program that writes without a pause, and logs what it wrote' {
        $path = New-TestSchedule -Jobs (New-ShellJob -Id noisy -Windows 'for /l %i in (1,0,2) do @echo noise' -Unix 'yes noise' -Attributes 'timeout="00:00:02"')
        $result = Invoke-CronJob $path noisy
        $result.TimedOut | Should -BeTrue
        $result.Duration.TotalSeconds | Should -BeLessThan 12
        $log = Get-TestLog $path
        ($log -like '*> noise').Count | Should -BeGreaterThan 100
        $log[-1] | Should -BeLike '*`[noisy`] Ended, failed*'
    }

    It 'says that the program could not be killed, does not try again over it, and keeps its place' {
        Mock -ModuleName ElektoCronPosh Stop-CronProcessTree { [pscustomobject]@{ Gone = $false; Problem = 'Not permitted.' } }
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { $NobodyId }
        $path = New-TestSchedule -Jobs (New-ShellJob -Id tough -Windows (Get-SleepCommand 60) -Unix "exec $(Get-SleepCommand 60)" -Attributes 'timeout="00:00:01" retries="2" retryInterval="00:00:01"')
        $record = $null
        try {
            $result = Invoke-CronJob $path tough
            $record = Get-Content (Get-ChildItem (Get-TestStatePath $path 'running')).FullName -Raw | ConvertFrom-Json -DateKind String
            $result.Attempts | Should -Be 1
            $result.Message | Should -BeLike '*could not be killed: it is still going (PID *). Not permitted.'
            (Get-CronJob $path).ProgramId | Should -Be $record.ProgramId

            # As if its executor had ended
            $record.ExecutorId = $NobodyId
            $record | ConvertTo-Json | Set-Content (Get-ChildItem (Get-TestStatePath $path 'running')).FullName
            @(Invoke-CronScheduler $path).Count | Should -Be 0
            (Get-TestLog $path) -join "`n" | Should -BeLike '*could not be killed; no other run starts until it ends*'
        }
        finally {
            if ($record) {
                $program = [Diagnostics.Process]::GetProcessById($record.ProgramId)
                $program.Kill($true)
                [void]$program.WaitForExit(10000)
            }
        }
        @(Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(1)).Count | Should -Be 1
        @(Get-CronHistory $path).Count | Should -Be 1     # told once, as a timeout
    }

    It 'does not take for its own a process that it is not allowed to look at' {
        InModuleScope ElektoCronPosh {
            Mock Get-CronProcessStart { 'unknown' }
            Test-CronProcess 1 '2026-10-06T10:00:00.000' | Should -BeFalse
            Test-CronProcess 1 '2026-10-06T10:00:00.000' -Outside | Should -BeTrue
        }
    }

    It 'gives Windows PowerShell an environment in which its own modules load' -Skip:(-not $IsWindows) {
        $path = New-TestSchedule -Executables '<Executable name="powershell" path="powershell.exe" arguments="-NoProfile -NonInteractive -Command" />' `
            -Jobs '<Job id="old" cron="* * * * *" executable="powershell" arguments="(Get-FileHash $env:ComSpec).Algorithm; Get-ExecutionPolicy" />'
        (Invoke-CronJob $path old).Succeeded | Should -BeTrue
        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike '*> SHA256*'
        $log | Should -Not -BeLike '* ERR *'
    }
}

Describe 'Damaged files' {

    BeforeAll {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId; $NobodyId }
    }

    It 'takes a damaged record for an interrupted run, and goes on (<Case>)' -ForEach @(
        @{ Case = 'zeros'; Content = "`0" * 300 }
        @{ Case = 'nothing'; Content = '' }
        @{ Case = 'cut short'; Content = '{ "RunId": "0123456789ab", "Job": "da' }
    ) {
        $path = New-TestSchedule -Jobs '<Job id="my.job" cron="* * * * *" executable="shell" />'
        $record = Add-TestRunRecord $path my.job @{ RunId = '0123456789ab' }
        [IO.File]::WriteAllText($record, $Content)
        (Invoke-CronScheduler $path).Id | Should -Be 'my.job'
        Test-Path $record | Should -BeFalse
        $interrupted = Get-CronHistory $path | Where-Object Reason -EQ Interrupted
        $interrupted.Id | Should -Be 'my.job'
        $interrupted.RunId | Should -Be '0123456789ab'
        (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*`[my.job`] A run that began at * or before was interrupted, and its record is damaged*'
    }

    It 'starts nothing over a record that it cannot read' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        $record = Add-TestRunRecord $path a
        $holder = [IO.File]::Open($record, 'Open', 'ReadWrite', 'None')
        try { @(Invoke-CronScheduler $path).Count | Should -Be 0 } finally { $holder.Dispose() }
        Test-Path $record | Should -BeTrue
        (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*could not be read, and no other run starts until it can: *'
    }

    It 'goes on when somebody holds the record of a run that ended, and removes it later' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" /><Job id="b" cron="* * * * *" executable="shell" />'
        $record = Add-TestRunRecord $path a @{ RunId = '0123456789ab' }
        Add-TestHistory $path a '2026-10-06 10:00' -RunId '0123456789ab'
        $holder = [IO.File]::Open($record, 'Open', 'Read', 'Read')
        try { @(Invoke-CronScheduler $path).Count | Should -Be 2 } finally { $holder.Dispose() }
        Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(1) | Out-Null
        Test-Path $record | Should -BeFalse
        @(Get-CronHistory $path | Where-Object Status -NE Succeeded).Count | Should -Be 0
    }

    It 'says so when the state was lost (<Case>)' -ForEach @(
        @{ Case = 'zeros'; Content = "`0" * 300 }
        @{ Case = 'nothing'; Content = '' }
    ) {
        $path = New-TestSchedule -Jobs $daily
        Invoke-CronScheduler $path -Now '2026-10-06 09:55' | Out-Null
        [IO.File]::WriteAllText((Get-TestStatePath $path 'state.json'), $Content)
        Invoke-CronScheduler $path -Now '2026-10-06 10:05' | Out-Null
        (Get-TestLog $path) -join "`n" | Should -BeLike '*WARN*state.json'' is unreadable and was discarded*'
    }

    It 'does not repeat a run whose line in the history came after one cut short' {
        $path = New-TestSchedule -Jobs $daily
        $history = Get-TestStatePath $path 'history/daily.jsonl'
        New-Item -ItemType Directory (Split-Path $history) | Out-Null
        [IO.File]::WriteAllText($history, '{"RunId":"aaaaaaaaaaaa","Job":"daily","Due":"2026-10-0')
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            InModuleScope ElektoCronPosh -Parameters @{ Schedule = $Schedule; RunId = $RunId } {
                param($Schedule, $RunId)
                Add-CronHistory -Schedule $Schedule -Entry ([ordered]@{ RunId = $RunId; Job = 'daily'; Due = '2026-10-06T10:00:00'; Status = 'Succeeded' })
            }
            $NobodyId
        }
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:00').Count | Should -Be 1
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
        (Get-CronHistory $path).Status | Should -Be 'Succeeded'
    }

    It 'does not repeat a run that others pushed out of a short history' {
        $path = New-TestSchedule -Settings '<Settings historyRuns="1" />' -Jobs $daily
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:00').Count | Should -Be 1
        Invoke-CronJob $path daily | Out-Null
        @(Get-CronHistory $path).Count | Should -Be 1
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 0
    }

    It 'keeps the history from growing without end' {
        $path = New-TestSchedule -Settings '<Settings historyRuns="2" />' -Jobs $daily
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } {
            param($Path)
            $schedule = Import-CronSchedule $Path
            foreach ($number in 1..130) { Add-CronHistory -Schedule $schedule -Entry ([ordered]@{ RunId = "run-$number"; Job = 'daily'; Status = 'Succeeded' }) }
        }
        (Get-CronHistory $path).RunId | Should -Be @('run-129', 'run-130')
        @(Get-Content (Get-TestStatePath $path 'history/daily.jsonl')).Count | Should -BeLessOrEqual 100
    }
}

Describe 'Log that cannot be written' {

    It 'does not hold the job, and the status tells' {
        $path = New-TestSchedule -Settings '<Settings logDirectory="file.txt/logs" />' -Files @{ 'file.txt' = 'in the way' } -Jobs (New-ShellJob -Id a -Windows 'echo one& echo two' -Unix 'echo one; echo two')
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId; $NobodyId }
        try {
            $elapsed = Measure-Command { $script:result = Invoke-CronJob $path a -WarningAction SilentlyContinue }
            $result.Succeeded | Should -BeTrue
            $elapsed.TotalSeconds | Should -BeLessThan 5
            InModuleScope ElektoCronPosh { $script:CronLogRetryAt = 0 }
            @(Invoke-CronScheduler $path -WarningAction SilentlyContinue).Count | Should -Be 1
            $status = Get-CronStatus $path
            $status.Healthy | Should -BeFalse
            $status.Problems.Reason | Should -Be 'Log'
            $status.Problems.Message | Should -BeLike '*could not be written*'
        }
        finally {
            InModuleScope ElektoCronPosh { $script:CronLogRetryAt = 0; $script:CronLogProblem = $null }
        }
    }
}

Describe 'Outbox' {

    BeforeEach {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { $NobodyId }
        Mock -ModuleName ElektoCronPosh Start-CronPwsh { }     # the process that notifies does not get to run
        $script:path = New-TestSchedule -OnFailure '<OnFailure><Run executable="shell" arguments="exit" /></OnFailure>' -Jobs $daily
        Invoke-CronScheduler $path -Now '2026-10-06 09:00' | Out-Null
        Invoke-CronScheduler $path -Now '2026-10-06 12:00' | Out-Null      # the run was missed
        $script:outbox = Get-TestStatePath $path 'outbox'
    }

    It 'a notice that was not dealt with gets another process at the next call' {
        @(Get-ChildItem $outbox).Count | Should -Be 1
        Mock -ModuleName ElektoCronPosh Start-CronPwsh { InModuleScope ElektoCronPosh ([scriptblock]::Create($Command)) }
        Invoke-CronScheduler $path -Now '2026-10-06 12:05' | Out-Null
        @(Get-ChildItem $outbox).Count | Should -Be 0
        (Get-TestLog $path) -join "`n" | Should -BeLike '*`[OnFailure`] Attempt 1 ended with code 0*'
    }

    It 'stays, with a line in the log, while the schedule cannot be read' {
        $good = Get-Content $path -Raw
        Set-Content $path $good.Replace('0 10 * * *', '99 10 * * *') -Encoding utf8
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { param($Path) Send-CronOutbox -Path $Path }
        @(Get-ChildItem $outbox).Count | Should -Be 1
        (Get-TestLog $path) -join "`n" | Should -BeLike '*ERROR*could not be notified now; the next call tries again*99*'
        Set-Content $path $good -Encoding utf8
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { param($Path) Send-CronOutbox -Path $Path }
        @(Get-ChildItem $outbox).Count | Should -Be 0
    }

    It 'does not get stuck on a damaged file' {
        Set-Content (Join-Path $outbox '0.json') '{ "JobId": ' -NoNewline
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { param($Path) Send-CronOutbox -Path $Path }
        @(Get-ChildItem $outbox).Count | Should -Be 0
        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike '*WARN*was damaged, and they were not told*'
        $log | Should -BeLike '*`[OnFailure`] Attempt 1 ended with code 0*'
    }

    It 'tells of an included file once for each time it goes away, with a repeatInterval of <Interval>' -ForEach @(
        @{ Interval = '00:00:00' }
        @{ Interval = '1.00:00:00' }
    ) {
        Mock -ModuleName ElektoCronPosh Start-CronPwsh { InModuleScope ElektoCronPosh ([scriptblock]::Create($Command)) }
        $path = New-TestSchedule -OnFailure "<OnFailure repeatInterval=`"$Interval`"><Run executable=`"shell`" arguments=`"exit`" /></OnFailure>" `
            -Defaults '<Defaults maxDelay="00:20:00" />' -Jobs '<Include path="sub/jobs.xml" />'
        $sub = Join-Path (Split-Path $path) 'sub'
        $told = { @(@(Get-TestLog $path) -like '*`[OnFailure`] Attempt 1 ended with code 0*').Count }
        $start = [datetime]'2026-10-06 14:00'

        # Away from 14:00 to 14:30, back at 14:35, away again from 18:05 to 18:35
        foreach ($minute in 0, 5, 10, 15) { Invoke-CronScheduler $path -Now $start.AddMinutes($minute) | Out-Null }
        & $told | Should -Be 0
        foreach ($minute in 20, 25, 30) { Invoke-CronScheduler $path -Now $start.AddMinutes($minute) | Out-Null }
        & $told | Should -Be 1
        New-Item -ItemType Directory $sub | Out-Null
        Set-Content (Join-Path $sub 'jobs.xml') '<Schedule><Jobs><Job id="x" cron="0 0 1 1 *" executable="shell" /></Jobs></Schedule>'
        foreach ($minute in 35, 240) { Invoke-CronScheduler $path -Now $start.AddMinutes($minute) | Out-Null }
        Remove-Item -LiteralPath $sub -Recurse
        foreach ($minute in 245, 250, 255, 260, 265, 270, 275) { Invoke-CronScheduler $path -Now $start.AddMinutes($minute) | Out-Null }
        & $told | Should -Be 2
    }
}

Describe 'Names' {

    It 'takes names that are also properties of a table' {
        $path = New-TestSchedule -Calendars '<Calendar name="count" holidays="br.txt" /><Calendar name="values" />' -Files @{
            'br.txt'  = $TestHolidays
            'sub.xml' = '<Schedule><Jobs><Job id="values" cron="* * * * *" executable="keys" /><Job id="count" cron="* * * * *" executable="shell" calendar="count" /></Jobs></Schedule>'
        } -Executables "$ShellExecutable $($ShellExecutable.Replace('"shell"', '"keys"'))" -Jobs '<Include path="sub.xml" /><Job id="keys" cron="* * * * *" executable="keys" />'
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId; $NobodyId }
        Test-CronSchedule $path -WarningAction SilentlyContinue | Should -BeTrue
        foreach ($minute in 0, 5) {
            (Invoke-CronScheduler $path -Now ([datetime]'2026-10-06 10:00').AddMinutes($minute)).Id | Sort-Object | Should -Be @('count', 'keys', 'values')
        }
        (Get-CronJob $path).Id.Count | Should -Be 3
    }

    It 'refuses an id that Windows would not take as the name of a file' {
        $path = New-TestSchedule -Jobs '<Job id="nul" cron="* * * * *" executable="shell" /><Job id="Com1.x" cron="* * * * *" executable="shell" /><Job id="console" cron="* * * * *" executable="shell" />'
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeFalse
        @($warnings -like '*reserved name in Windows*').Count | Should -Be 2
    }

    It 'runs a schedule in a folder with quotes of every kind in its name' {
        $source = New-TestSchedule -Jobs (New-ShellJob -Id a -Windows 'echo done' -Unix 'echo done')
        $directory = Join-Path $TestDrive "Anna$([char]0x2019)s & Bob's jobs"
        New-Item -ItemType Directory $directory | Out-Null
        $path = Join-Path $directory 'test.xml'
        Copy-Item $source $path
        $dispatch = Invoke-CronScheduler $path
        Wait-Process -Id $dispatch.ExecutorId -Timeout 30 -ErrorAction SilentlyContinue
        (Get-CronHistory $path).Status | Should -Be 'Succeeded'
    }
}

Describe 'Daylight saving time' {

    It 'does not count the hour that the clock skips, nor the one that it repeats, as delay' {
        InModuleScope ElektoCronPosh {
            $zone = [TimeZoneInfo]::FindSystemTimeZoneById('America/New_York')
            # 2027-03-14: 02:00 becomes 03:00
            Get-CronLateness -Due '2027-03-14 01:57' -Now '2027-03-14 03:00' -Zone $zone | Should -Be ([timespan]'00:03:00')
            Get-CronLateness -Due '2027-03-14 02:30' -Now '2027-03-14 03:00' -Zone $zone | Should -Be ([timespan]::Zero)
            # 2026-11-01: 02:00 becomes 01:00
            Get-CronLateness -Due '2026-11-01 00:58' -Now '2026-11-01 01:05' -Zone $zone | Should -Be ([timespan]'00:07:00')
            Get-CronLateness -Due '2026-11-01 01:30' -Now '2026-11-01 01:35' -Zone $zone | Should -Be ([timespan]'00:05:00')
            # And an ordinary day
            Get-CronLateness -Due '2026-10-06 23:58' -Now '2026-10-07 00:03' -Zone $zone | Should -Be ([timespan]'00:05:00')
        }
    }
}
