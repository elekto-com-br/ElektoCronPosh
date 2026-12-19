BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:schedulePath = New-TestSchedule -Calendars @'
<Calendar name="br" holidays="holidays/br.txt" />
<Calendar name="us" holidays="holidays/us.txt" />
<Calendar name="friday-saturday" weekend="Friday Saturday" />
<Calendar name="every-day" weekend="" />
'@ -Files @{
        'holidays/br.txt' = $TestHolidays
        'holidays/us.txt' = "2026-01-01 New Year`n2026-11-26 Thanksgiving`n2026-12-25 Christmas`n2027-01-01 New Year"
    }
}

Describe 'Test-CronBusinessDay' {

    It '<Date> in <Calendar> is a business day: <Expected>' -ForEach @(
        @{ Calendar = 'br'; Date = '2026-11-19'; Expected = $true }   # Thursday
        @{ Calendar = 'br'; Date = '2026-11-20'; Expected = $false }  # holiday
        @{ Calendar = 'br'; Date = '2026-11-21'; Expected = $false }  # Saturday
        @{ Calendar = 'br'; Date = '2026-11-22'; Expected = $false }  # Sunday
        @{ Calendar = 'br'; Date = '2026-11-26'; Expected = $true }   # holiday in the US only
        @{ Calendar = 'friday-saturday'; Date = '2026-11-20'; Expected = $false } # Friday
        @{ Calendar = 'friday-saturday'; Date = '2026-11-22'; Expected = $true }  # Sunday
        @{ Calendar = 'every-day'; Date = '2026-11-21'; Expected = $true }        # Saturday
    ) {
        Test-CronBusinessDay -Path $schedulePath -Calendar $Calendar -Date $Date | Should -Be $Expected
    }

    It 'with two calendars, the day is a business day only if it is one in both' {
        Test-CronBusinessDay $schedulePath br, us 2026-11-19 | Should -BeTrue
        Test-CronBusinessDay $schedulePath br, us 2026-11-20 | Should -BeFalse  # holiday in Brazil
        Test-CronBusinessDay $schedulePath br, us 2026-11-26 | Should -BeFalse  # holiday in the US
    }

    It 'takes dates from the pipeline' {
        $result = [datetime[]]@('2026-11-19', '2026-11-20') | Test-CronBusinessDay $schedulePath br
        $result | Should -Be @($true, $false)
    }

    It 'refuses dates outside the period of the holiday file' {
        { Test-CronBusinessDay $schedulePath br 2027-01-04 } | Should -Throw -ExpectedMessage "*'br' covers 2026-01-01 to 2027-01-01*2027-01-04*"
        { Test-CronBusinessDay $schedulePath br 2025-12-31 } | Should -Throw -ExpectedMessage "*'br' covers 2026-01-01*2025-12-31*"
    }

    It 'without a holiday file, there is no coverage limit' {
        Test-CronBusinessDay $schedulePath friday-saturday 2040-01-01 | Should -BeTrue
    }

    It 'refuses a calendar that is not declared' {
        { Test-CronBusinessDay $schedulePath xx } | Should -Throw -ExpectedMessage "*'xx' is not declared*"
    }
}

Describe 'Holiday file' {

    It 'refuses a line that does not start with a date' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = "2026-11-20`n20/11/2026 wrong" } -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeFalse
        $warnings | Should -BeLike "*Calendar 'br'*Line 2*yyyy-MM-dd*"
    }

    It 'refuses a file that does not exist' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="missing.txt" />' -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeFalse
        $warnings | Should -BeLike "*Calendar 'br'*missing.txt*not found*"
    }
}

Describe 'Test-CronJobCondition' {

    BeforeAll {
        $script:conditionSchedule = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = $TestHolidays } -Jobs @'
<Job id="business" cron="0 22 * * *" calendar="br" executable="shell" />
<Job id="non-business" cron="0 3 * * *" calendar="br" when="NonBusinessDay" executable="shell" />
<Job id="eve" cron="0 18 * * *" calendar="br" when="DayBeforeBusinessDay" executable="shell" />
<Job id="day-after" cron="0 7 * * *" calendar="br" when="DayAfterBusinessDay" executable="shell" />
<Job id="first" cron="0 8 * * *" calendar="br" businessDayOfMonth="1" executable="shell" />
<Job id="second" cron="0 8 * * *" calendar="br" businessDayOfMonth="2" executable="shell" />
<Job id="last" cron="0 8 * * *" calendar="br" businessDayOfMonth="-1" executable="shell" />
<Job id="next-to-last" cron="0 8 * * *" calendar="br" businessDayOfMonth="-2" executable="shell" />
<Job id="twenty-third" cron="0 8 * * *" calendar="br" businessDayOfMonth="23" executable="shell" />
<Job id="always" cron="0 8 * * *" executable="shell" />
'@
    }

    It '<Job> on <Date>: <Expected>' -ForEach @(
        @{ Job = 'business'; Date = '2026-11-19'; Expected = $true }
        @{ Job = 'business'; Date = '2026-11-20'; Expected = $false }
        @{ Job = 'non-business'; Date = '2026-11-20'; Expected = $true }
        @{ Job = 'non-business'; Date = '2026-11-21'; Expected = $true }
        @{ Job = 'non-business'; Date = '2026-11-23'; Expected = $false }
        # Eve of a business day: the next day is a business day
        @{ Job = 'eve'; Date = '2026-11-19'; Expected = $false }  # Thursday; Friday is a holiday
        @{ Job = 'eve'; Date = '2026-11-22'; Expected = $true }   # Sunday; Monday is a business day
        @{ Job = 'eve'; Date = '2026-11-18'; Expected = $true }
        # Day after a business day: the previous day was a business day
        @{ Job = 'day-after'; Date = '2026-11-20'; Expected = $true }   # Friday, holiday; Thursday was a business day
        @{ Job = 'day-after'; Date = '2026-11-21'; Expected = $false }  # Saturday; Friday was a holiday
        @{ Job = 'day-after'; Date = '2026-11-24'; Expected = $true }
        @{ Job = 'day-after'; Date = '2026-11-23'; Expected = $false }  # Monday; Sunday is not a business day
        # December 2026: the 1st is a Tuesday; the 25th is a holiday; the 31st is a Thursday
        @{ Job = 'first'; Date = '2026-12-01'; Expected = $true }
        @{ Job = 'first'; Date = '2026-12-02'; Expected = $false }
        @{ Job = 'second'; Date = '2026-12-02'; Expected = $true }
        @{ Job = 'last'; Date = '2026-12-31'; Expected = $true }
        @{ Job = 'last'; Date = '2026-12-30'; Expected = $false }
        @{ Job = 'next-to-last'; Date = '2026-12-30'; Expected = $true }
        # November 2026: the 1st is a Sunday, so the first business day is the 2nd; the 30th is a Monday
        @{ Job = 'first'; Date = '2026-11-01'; Expected = $false }
        @{ Job = 'first'; Date = '2026-11-02'; Expected = $true }
        @{ Job = 'last'; Date = '2026-11-30'; Expected = $true }
        @{ Job = 'last'; Date = '2026-11-27'; Expected = $false }
        # A month with fewer business days: the last one stands for the 23rd
        @{ Job = 'twenty-third'; Date = '2026-11-30'; Expected = $true }
        @{ Job = 'twenty-third'; Date = '2026-11-27'; Expected = $false }
        @{ Job = 'always'; Date = '2026-11-20'; Expected = $true }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Path = $conditionSchedule; Id = $Job; Date = [datetime]$Date; Expected = $Expected } {
            $job = (Import-CronSchedule $Path).Jobs | Where-Object Id -EQ $Id
            Test-CronJobCondition -Job $job -Date $Date | Should -Be $Expected
        }
    }

    It 'DayBeforeBusinessDay on the last covered day looks at the next one and fails' {
        InModuleScope ElektoCronPosh -Parameters @{ Path = $conditionSchedule } {
            $job = (Import-CronSchedule $Path).Jobs | Where-Object Id -EQ 'eve'
            { Test-CronJobCondition -Job $job -Date ([datetime]'2027-01-01') } | Should -Throw -ExpectedMessage '*2027-01-02*'
        }
    }
}

Describe 'Without the ElektoCalendarPosh module' {

    BeforeAll {
        Mock -ModuleName ElektoCronPosh Import-CronCompanion { throw "$Purpose the $Name module." }
        $script:noModule = New-TestSchedule -Calendars '<Calendar name="week" />' -Jobs @'
<Job id="business" cron="* * * * *" calendar="week" executable="shell" />
<Job id="always" cron="* * * * *" executable="shell" />
'@
    }

    It 'the jobs without a calendar run, and the others fail and say why' {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { 2147483000 }
        (Invoke-CronScheduler $noModule -Now '2026-10-06 10:05').Id | Should -Be 'always'
        (Get-TestLog $noModule) -join "`n" | Should -BeLike '*ERROR*`[business`] Not started: *need the ElektoCalendarPosh module*'
        (Get-CronHistory $noModule business).Reason | Should -Be 'Calendar'
    }

    It 'the validation warns, without invalidating' {
        $warnings = $null
        Test-CronSchedule $noModule -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeTrue
        "$warnings" | Should -BeLike '*ElektoCalendarPosh*were not checked*'
    }
}
