BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    function New-IntervalSchedule([string]$Attributes, [hashtable]$Files = @{ 'br.txt' = $NationalHolidays }) {
        New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files $Files -Jobs "<Job id=`"a`" $Attributes executable=`"shell`" />"
    }
}

Describe 'The runs of an interval' {

    It 'are counted from startingAt: every <Every>' -ForEach @(
        @{ Every = '00:01:00'; Minutes = 1 }
        @{ Every = '00:07:00'; Minutes = 7 }
        @{ Every = '01:30:00'; Minutes = 90 }
        @{ Every = '07:31:00'; Minutes = 451 }
        @{ Every = '23:59:00'; Minutes = 1439 }
        @{ Every = '1.00:00:00'; Minutes = 1440 }
        @{ Every = '1.00:01:00'; Minutes = 1441 }
        @{ Every = '1.06:00:00'; Minutes = 1800 }
        @{ Every = '14.00:00:00'; Minutes = 20160 }
        @{ Every = '366.00:00:00'; Minutes = 527040 }
    ) {
        $path = New-IntervalSchedule "every=`"$Every`" startingAt=`"2026-12-30T13:42`""
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path; Minutes = $Minutes } {
            param($Path, $Minutes)
            $job = (Import-CronSchedule $Path).Jobs[0]
            $start = [datetime]'2026-12-30 13:42'
            $random = [Random]::new($Minutes)
            foreach ($i in 1..12) {
                # From a while before the start on, so that some windows begin before it, and some end before it
                $from = $start.AddMinutes($random.Next(-3000, 60000))
                $to = $from.AddMinutes($random.Next(0, 6000))
                $firstIndex = [Math]::Max(0, [Math]::Ceiling(($from - $start).TotalMinutes / $Minutes))
                $lastIndex = [Math]::Floor(($to - $start).TotalMinutes / $Minutes)
                $count = [Math]::Max(0, $lastIndex - $firstIndex + 1)

                $found = Find-CronRun -Job $job -From $from -To $to
                "$from to ${to}: $($found.Count)" | Should -Be "$from to ${to}: $count"
                $found.Latest | Should -Be $(if ($count) { $start.AddMinutes($lastIndex * $Minutes) })

                $next = [Math]::Max(0, [Math]::Floor(($from - $start).TotalMinutes / $Minutes) + 1)
                Get-CronNextRun -Job $job -After $from | Should -Be $start.AddMinutes($next * $Minutes)
            }
        }
    }

    It 'take startingAt with the seconds, as many people write it' {
        $job = Get-CronJob (New-IntervalSchedule 'every="07:31:00" startingAt="2025-08-15T12:42:00"')
        $job.Every | Should -Be ([timespan]'07:31:00')
        $job.StartingAt | Should -Be ([datetime]'2025-08-15 12:42')
        $job.Cron | Should -BeNullOrEmpty
    }

    It 'are in Get-CronOccurrence' {
        $path = New-IntervalSchedule 'every="07:31:00" startingAt="2027-01-04T20:00"'
        (Get-CronOccurrence $path -Start '2027-01-01' -End '2027-01-06').Time | Should -Be @(
            [datetime]'2027-01-04 20:00', [datetime]'2027-01-05 03:31', [datetime]'2027-01-05 11:02', [datetime]'2027-01-05 18:33')
    }

    It 'show in the table of Get-CronJob' {
        $path = New-TestSchedule -Jobs '<Job id="a" every="14.00:00:00" startingAt="2027-01-04T09:00" executable="shell" /><Job id="b" cron="5 4 * * *" executable="shell" />'
        $table = Get-CronJob $path | Out-String -Width 200
        $table | Should -BeLike '*Schedule*'
        $table | Should -BeLike '*every 14.00:00:00*'
        $table | Should -BeLike '*5 4 `* `* `**'
    }

    # Every other Monday from 2027-01-25 on. Of the days that follow, 2027-02-08 is a Carnival Monday, and a holiday here
    It 'go through the calendar: <Attributes>' -ForEach @(
        @{ Attributes = ''; Days = '01-25 02-08 02-22 03-08' }
        @{ Attributes = 'calendar="br"'; Days = '01-25 02-22 03-08' }
        @{ Attributes = 'calendar="br" when="NonBusinessDay"'; Days = '02-08' }
        @{ Attributes = 'calendar="br" when="NextOrSameBusinessDay"'; Days = '01-25 02-10 02-22 03-08' }
        @{ Attributes = 'calendar="br" when="PreviousOrSameBusinessDay"'; Days = '01-25 02-05 02-22 03-08' }
        @{ Attributes = 'calendar="br" when="NextOrSameBusinessDay" addBusinessDays="2"'; Days = '01-27 02-12 02-24 03-10' }
        @{ Attributes = 'addDays="-1"'; Days = '01-24 02-07 02-21 03-07' }
    ) {
        $path = New-IntervalSchedule "every=`"14.00:00:00`" startingAt=`"2027-01-25T09:15`" $Attributes" -Files @{ 'br.txt' = "2027-01-01`n2027-02-08`n2027-02-09`n2027-12-25" }
        $result = Get-CronOccurrence $path -Start '2027-01-20' -End '2027-03-15'
        $result.Time | ForEach-Object { $_.ToString('MM-dd') } | Join-String -Separator ' ' | Should -Be $Days
        $result.Time.TimeOfDay | Select-Object -Unique | Should -Be ([timespan]'09:15:00')
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path; Times = $result.Time } {
            param($Path, $Times)
            $job = (Import-CronSchedule $Path).Jobs[0]
            $time = [datetime]'2027-01-20'
            foreach ($expected in $Times) { $time = Get-CronNextRun $job $time; $time | Should -Be $expected }
        }
    }

    It 'can be only those of the business days' {
        # The 19th, a Tuesday, has the runs that the interval gives it, and not those that the 18th would have
        $path = New-IntervalSchedule 'every="05:00:00" startingAt="2027-01-15T00:00" calendar="br"' -Files @{ 'br.txt' = "2027-01-01`n2027-01-18`n2027-12-25" }
        (Get-CronOccurrence $path -Start '2027-01-15 12:00' -End '2027-01-19 23:59').Time | ForEach-Object { $_.ToString('dd HH:mm') } |
            Should -Be @('15 15:00', '15 20:00', '19 04:00', '19 09:00', '19 14:00', '19 19:00')
    }
}

Describe 'Invoke-CronScheduler, with an interval' {

    BeforeEach {
        # No real process: the history says that the executor ran the job
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId
            2147483000
        }
    }

    It 'does not start before startingAt' {
        $path = New-IntervalSchedule 'every="00:10:00" startingAt="2027-01-04T09:00"'
        foreach ($time in '08:50', '08:55') { @(Invoke-CronScheduler $path -Now "2027-01-04 $time").Count | Should -Be 0 }
        (Invoke-CronScheduler $path -Now '2027-01-04 09:00').ScheduledTime | Should -Be ([datetime]'2027-01-04 09:00')
        (Get-TestLog $path) -join "`n" | Should -Not -BeLike '*missed*'
    }

    It 'neither delays nor missed runs push the next ones' {
        $path = New-IntervalSchedule 'every="07:31:00" startingAt="2025-08-15T12:42" maxDelay="01:00:00"'
        # The series, by the Task Scheduler of Windows: 2026-12-29 15:22, 22:53, 2026-12-30 06:24, 13:55 and 21:26
        $started = foreach ($call in '12-29 15:20', '12-29 15:25', '12-29 22:50', '12-29 23:40', '12-30 13:50', '12-30 13:55', '12-30 21:25', '12-30 21:30') {
            Invoke-CronScheduler $path -Now "2026-$call" | ForEach-Object { $_.ScheduledTime }
        }
        $started | Should -Be @([datetime]'2026-12-29 15:22', [datetime]'2026-12-29 22:53', [datetime]'2026-12-30 13:55', [datetime]'2026-12-30 21:26')
        @((Get-TestLog $path) -like '*missed*').Count | Should -Be 1
        (Get-TestLog $path) -join "`n" | Should -BeLike '*The run due 2026-12-30 06:24 was missed*'
    }

    It 'merges the late runs into one' {
        $path = New-IntervalSchedule 'every="00:07:00" startingAt="2027-01-04T00:00"'
        Invoke-CronScheduler $path -Now '2027-01-04 10:00' | Out-Null
        $result = Invoke-CronScheduler $path -Now '2027-01-04 10:30'
        $result.ScheduledTime | Should -Be ([datetime]'2027-01-04 10:30')
        $result.Coalesced | Should -Be 4   # 10:02, 10:09, 10:16 and 10:23
    }

    It 'runs once what the clock repeats at the end of daylight saving time' {
        # On 2026-11-01, in New York, 02:00 became 01:00
        $path = New-IntervalSchedule 'every="00:30:00" startingAt="2026-10-31T00:00"'
        $calls = '00:55', '01:00', '01:30', '01:55', '01:00', '01:30', '01:55', '02:00', '02:30'
        $started = foreach ($call in $calls) { Invoke-CronScheduler $path -Now "2026-11-01 $call" | ForEach-Object { $_.ScheduledTime } }
        $started | ForEach-Object { $_.ToString('HH:mm') } | Should -Be @('01:00', '01:30', '02:00', '02:30')
    }

    It 'runs after the jump what the clock skips at the start of daylight saving time: <_>' -Skip:$IsWindows -ForEach 'every="1.00:00:00" startingAt="2026-03-01T02:30"', 'cron="30 2 * * *"' {
        # The time zone of the process only follows TZ out of Windows. On 2026-03-08, 02:00 became 03:00
        $zone = $env:TZ
        try {
            $env:TZ = 'America/New_York'
            [TimeZoneInfo]::ClearCachedData()
            [TimeZoneInfo]::Local.IsInvalidTime([datetime]'2026-03-08 02:30') | Should -BeTrue
            $path = New-IntervalSchedule "$_ maxDelay=`"00:10:00`""
            Invoke-CronScheduler $path -Now '2026-03-08 01:55' | Out-Null
            (Invoke-CronScheduler $path -Now '2026-03-08 03:05').ScheduledTime | Should -Be ([datetime]'2026-03-08 02:30')
            (Get-CronJob $path).Count | Should -Be 1
        }
        finally {
            $env:TZ = $zone
            [TimeZoneInfo]::ClearCachedData()
        }
    }

    It 'when the interval changes, owes nothing from the past' {
        $path = New-IntervalSchedule 'every="01:00:00" startingAt="2027-01-04T00:00"'
        Invoke-CronScheduler $path -Now '2027-01-04 10:00' | Out-Null
        (Get-Content $path -Raw).Replace('every="01:00:00"', 'every="00:59:00"') | Set-Content $path
        # 09:50 belongs to the new series; the first one after the call is 10:49
        @(Invoke-CronScheduler $path -Now '2027-01-04 10:05').Count | Should -Be 0
        (Invoke-CronScheduler $path -Now '2027-01-04 10:50').ScheduledTime | Should -Be ([datetime]'2027-01-04 10:49')
    }
}
