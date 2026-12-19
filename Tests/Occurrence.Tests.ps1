BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = $TestHolidays } -Jobs @'
<Job id="night" cron="0 22 * * *" executable="shell" calendar="br" />
<Job id="morning" cron="0 7 * * *" executable="shell" calendar="br" when="DayAfterBusinessDay" />
<Job id="month-end" cron="0 20 * * *" executable="shell" calendar="br" businessDayOfMonth="-1" />
<Job id="quarterly" cron="*/15 9-10 * * *" executable="shell" />
<Job id="disabled" cron="0 12 * * *" executable="shell" enabled="false" />
'@
}

Describe 'Get-CronOccurrence' {

    It 'applies the calendar on the week of the holiday' {
        $result = Get-CronOccurrence $path night, morning -Start '2026-11-16' -End '2026-11-24 23:59'
        ($result | Where-Object Id -EQ night).Time.Day | Should -Be @(16, 17, 18, 19, 23, 24)
        ($result | Where-Object Id -EQ morning).Time.Day | Should -Be @(17, 18, 19, 20, 24)
    }

    It 'finds the last business day of each month' {
        $result = Get-CronOccurrence $path month-end -Start '2026-10-01' -End '2026-12-31 23:59'
        $result.Time | Should -Be @([datetime]'2026-10-30 20:00', [datetime]'2026-11-30 20:00', [datetime]'2026-12-31 20:00')
    }

    # The Brazilian national holidays that matter: 2026-12-25 and 2027-03-26 are last Fridays; 2027-11-15, a third
    # Monday; 2027-09-07, the 7th of September, a Tuesday
    It '<Job>: <Days>' -ForEach @(
        @{ Job = 'cron="0 9 * * WED#2" calendar="br" when="NextOrSameBusinessDay"'; Days = '2026-12-09 2027-01-13 2027-02-10 2027-03-10' }
        @{ Job = 'cron="0 9 * * FRIL" calendar="br"'; Days = '2027-01-29 2027-02-26' }
        @{ Job = 'cron="0 9 * * FRIL" calendar="br" when="NextOrSameBusinessDay"'; Days = '2026-12-28 2027-01-29 2027-02-26 2027-03-29' }
        @{ Job = 'cron="0 9 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay"'; Days = '2026-12-24 2027-01-29 2027-02-26 2027-03-25' }
        @{ Job = 'cron="0 7 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay" addDays="1"'; Days = '2026-12-25 2027-01-30 2027-02-27 2027-03-26' }
        @{ Job = 'cron="0 7 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay" addBusinessDays="1"'; Days = '2026-12-28 2027-02-01 2027-03-01 2027-03-29' }
        @{ Job = 'cron="0 7 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay" addBusinessDays="-1"'; Days = '2026-12-23 2027-01-28 2027-02-25 2027-03-24' }
        @{ Job = 'cron="0 7 * * FRIL" addDays="+1"'; Days = '2026-12-26 2027-01-30 2027-02-27 2027-03-27' }
        @{ Job = 'cron="0 7 * * *" calendar="br" businessDayOfMonth="-1" addDays="1"'; Days = '2026-12-01 2027-01-01 2027-01-30 2027-02-27' }
        @{ Job = 'cron="0 7 * * *" calendar="br" businessDayOfMonth="1" addBusinessDays="-1"'; Days = '2026-12-31 2027-01-29 2027-02-26 2027-03-31' }
        # Two days of the expression on the same one: once. Saturday the 30th and Sunday the 31st go to February
        @{ Job = 'cron="0 9 30,31 1 *" calendar="br" when="NextOrSameBusinessDay"'; Days = '2027-02-01' }
        @{ Job = 'cron="0 9 1-3 1 *" calendar="br" when="PreviousOrSameBusinessDay"'; Days = '2026-12-31' }
    ) {
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = $NationalHolidays } -Jobs "<Job id=`"a`" $Job executable=`"shell`" />"
        $result = Get-CronOccurrence $path -Start '2026-12-01' -End '2027-03-31 23:59'
        $result.Time | ForEach-Object { $_.ToString('yyyy-MM-dd') } | Join-String -Separator ' ' | Should -Be $Days
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path; Times = $result.Time } {
            param($Path, $Times)
            $job = (Import-CronSchedule $Path).Jobs[0]
            $time = [datetime]'2026-11-30 23:59'
            foreach ($expected in $Times) { $time = Get-CronNextRun $job $time; $time | Should -Be $expected }
        }
    }

    It 'does what the README says about the week of Christmas: <When>' -ForEach @(
        @{ When = 'BusinessDay'; Days = '' }
        @{ When = 'NextOrSameBusinessDay'; Days = '12-28' }
        @{ When = 'PreviousOrSameBusinessDay'; Days = '12-24' }
        @{ When = 'NonBusinessDay'; Days = '12-25' }
        @{ When = 'DayBeforeBusinessDay'; Days = '' }
        @{ When = 'DayAfterBusinessDay'; Days = '12-25' }
    ) {
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = $NationalHolidays } `
            -Jobs "<Job id=`"a`" cron=`"0 9 * * FRI`" calendar=`"br`" when=`"$When`" executable=`"shell`" />"
        # Not the Fridays before and after: the 18th is a business day, and January 1st is a holiday
        $result = Get-CronOccurrence $path -Start '2026-12-21' -End '2026-12-30'
        $result | ForEach-Object { $_.Time.ToString('MM-dd') } | Join-String -Separator ' ' | Should -Be $Days
    }

    It 'does not miss the dates that the calendar does not cover when it can do without them' {
        # The calendar starts after the second Wednesday of November, and ends on Christmas, the last Friday of December
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = "2026-11-20`n2026-12-25" } -Jobs @'
<Job id="previous" cron="0 9 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay" executable="shell" />
<Job id="second" cron="0 9 * * WED#2" calendar="br" when="NextOrSameBusinessDay" executable="shell" />
'@
        $warnings = $null
        $result = Get-CronOccurrence $path -Start '2026-12-01' -End '2026-12-31' -WarningVariable warnings -WarningAction SilentlyContinue
        $result.Time | ForEach-Object { $_.ToString('MM-dd') } | Should -Be @('12-09', '12-24')
        # From the 26th on, nobody knows whether the day is the business day before the last Friday of January
        @($warnings).Count | Should -Be 1
        "$warnings" | Should -BeLike "*Job 'previous'*covers 2026-11-20 to 2026-12-25*"
    }

    It 'respects the start and the end of the period, and sorts by time' {
        $result = Get-CronOccurrence $path quarterly -Start '2026-10-06 09:20' -End '2026-10-06 10:15'
        ($result.Time | ForEach-Object { $_.ToString('HH:mm') }) | Should -Be @('09:30', '09:45', '10:00', '10:15')
    }

    It 'only includes disabled jobs when asked to' {
        @(Get-CronOccurrence $path disabled -Start '2026-10-06' -Days 1).Count | Should -Be 0
        @(Get-CronOccurrence $path disabled -Start '2026-10-06' -Days 1 -IncludeDisabled).Count | Should -Be 1
    }

    It 'warns once, and leaves the dates out, when the calendar does not cover the period' {
        $warnings = $null
        $result = Get-CronOccurrence $path night -Start '2026-12-28' -End '2027-01-08' -WarningVariable warnings -WarningAction SilentlyContinue
        ($result.Time.Day) | Should -Be @(28, 29, 30, 31)  # 2027-01-01 is a holiday, and the last day covered
        @($warnings).Count | Should -Be 1
        "$warnings" | Should -BeLike "*Job 'night'*covers 2026-01-01 to 2027-01-01*"
    }
}

Describe 'Get-CronJob' {

    It 'says when each job runs next' {
        $path = New-TestSchedule -Calendars '<Calendar name="week" />' -Jobs @'
<Job id="daily" cron="30 14 * * *" executable="shell" />
<Job id="business" cron="0 22 * * *" calendar="week" executable="shell" />
<Job id="leap" cron="0 0 29 2 *" executable="shell" />
<Job id="never" cron="0 22 31 2 *" executable="shell" />
<Job id="disabled" cron="* * * * *" executable="shell" enabled="false" />
'@
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } {
            param($Path)
            $jobs = @{}
            foreach ($job in (Import-CronSchedule $Path).Jobs) { $jobs[$job.Id] = $job }
            $saturday = [datetime]'2026-10-10 14:30:20'
            Get-CronNextRun $jobs.daily $saturday | Should -Be ([datetime]'2026-10-11 14:30')
            Get-CronNextRun $jobs.daily $saturday.AddMinutes(-1) | Should -Be ([datetime]'2026-10-10 14:30')
            Get-CronNextRun $jobs.business $saturday | Should -Be ([datetime]'2026-10-12 22:00')
            Get-CronNextRun $jobs.leap $saturday | Should -Be ([datetime]'2028-02-29')
            Get-CronNextRun $jobs.never $saturday | Should -BeNullOrEmpty
            Get-CronNextRun $jobs.disabled $saturday | Should -BeNullOrEmpty
        }
        @(Get-CronJob $path).Count | Should -Be 5
    }

    It 'finds the same next run as a search minute by minute: <_>' -ForEach '0 2 1,15 * MON', '0 2 */2 * MON', '30 9 31 1-4 SAT', '0 0 29 2 0' {
        $path = New-TestSchedule -Jobs "<Job id=`"a`" cron=`"$_`" executable=`"shell`" />"
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } {
            param($Path)
            $job = (Import-CronSchedule $Path).Jobs[0]
            $time = [datetime]'2026-12-19'
            for ($i = 0; $i -lt 8; $i++) {
                $next = Get-CronNextRun $job $time
                # Half an hour is the smallest unit of these expressions
                do { $time = $time.AddMinutes(30) } until (Test-CronTime $job.CronExpression $time)
                $next | Should -Be $time
            }
        }
    }

    It 'warns when the calendar does not reach the next run' {
        $path = New-TestSchedule -Calendars '<Calendar name="old" holidays="old.txt" />' -Files @{ 'old.txt' = "2020-01-01`n2020-12-31" } `
            -Jobs '<Job id="stuck" cron="* * * * *" calendar="old" executable="shell" />'
        $warnings = $null
        (Get-CronJob $path -WarningVariable warnings -WarningAction SilentlyContinue).NextRun | Should -BeNullOrEmpty
        "$warnings" | Should -BeLike "*Job 'stuck'*covers 2020-01-01 to 2020-12-31*"
    }
}
