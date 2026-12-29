BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force
}

Describe 'ConvertFrom-CronExpression' {

    It 'accepts <Expression> in the field <Field>' -ForEach @(
        @{ Expression = '* * * * *'; Field = 'Minutes'; Expected = 0..59 }
        @{ Expression = '*/15 * * * *'; Field = 'Minutes'; Expected = 0, 15, 30, 45 }
        @{ Expression = '/20 * * * *'; Field = 'Minutes'; Expected = 0, 20, 40 }
        @{ Expression = '5/20 * * * *'; Field = 'Minutes'; Expected = 5, 25, 45 }
        @{ Expression = '0-30/10 * * * *'; Field = 'Minutes'; Expected = 0, 10, 20, 30 }
        @{ Expression = '3,23,43 * * * *'; Field = 'Minutes'; Expected = 3, 23, 43 }
        @{ Expression = '00 22 * * *'; Field = 'Hours'; Expected = @(22) }
        @{ Expression = '0 8-10,14 * * *'; Field = 'Hours'; Expected = 8, 9, 10, 14 }
        @{ Expression = '0 0 */10 * *'; Field = 'DaysOfMonth'; Expected = 1, 11, 21, 31 }
        @{ Expression = '0 0 28-31 * *'; Field = 'DaysOfMonth'; Expected = 28, 29, 30, 31 }
        @{ Expression = '0 0 1 */3 *'; Field = 'Months'; Expected = 1, 4, 7, 10 }
        @{ Expression = '0 0 1 JAN,jul *'; Field = 'Months'; Expected = 1, 7 }
        @{ Expression = '0 0 * * 1-5'; Field = 'DaysOfWeek'; Expected = 1, 2, 3, 4, 5 }
        @{ Expression = '0 0 * * 2-6'; Field = 'DaysOfWeek'; Expected = 2, 3, 4, 5, 6 }
        @{ Expression = '0 0 * * 7'; Field = 'DaysOfWeek'; Expected = @(0) }
        @{ Expression = '0 0 * * 1-7'; Field = 'DaysOfWeek'; Expected = 0..6 }
        @{ Expression = '0 0 * * 5-1'; Field = 'DaysOfWeek'; Expected = 0, 1, 5, 6 }
        @{ Expression = '0 0 * * MON-FRI'; Field = 'DaysOfWeek'; Expected = 1, 2, 3, 4, 5 }
        @{ Expression = '0 0 * * */2'; Field = 'DaysOfWeek'; Expected = 0, 2, 4, 6 }
        # The longest steps that still match twice
        @{ Expression = '*/59 * * * *'; Field = 'Minutes'; Expected = 0, 59 }
        @{ Expression = '5/54 * * * *'; Field = 'Minutes'; Expected = 5, 59 }
        @{ Expression = '0 */23 * * *'; Field = 'Hours'; Expected = 0, 23 }
        @{ Expression = '0 0 * * 5-1/3'; Field = 'DaysOfWeek'; Expected = 1, 5 }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Expression = $Expression; Field = $Field; Expected = $Expected } {
            $cron = ConvertFrom-CronExpression $Expression
            $values = [int[]]@(for ($i = 0; $i -lt $cron.$Field.Length; $i++) { if ($cron.$Field[$i]) { $i } })
            $values | Should -Be $Expected
        }
    }

    It 'expands the macro <Macro>' -ForEach @(
        @{ Macro = '@daily'; Minute = 0; Hour = 0 }
        @{ Macro = '@HOURLY'; Minute = 0; Hour = 13 }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Macro = $Macro; Minute = $Minute; Hour = $Hour } {
            $cron = ConvertFrom-CronExpression $Macro
            $cron.Minutes[$Minute] | Should -BeTrue
            $cron.Hours[$Hour] | Should -BeTrue
            $cron.Expression | Should -Be $Macro
        }
    }

    It '<Macro> is <Expression>' -ForEach @(
        @{ Macro = '@hourly'; Expression = '0 * * * *' }
        @{ Macro = '@daily'; Expression = '0 0 * * *' }
        @{ Macro = '@midnight'; Expression = '0 0 * * *' }
        @{ Macro = '@weekly'; Expression = '0 0 * * 0' }
        @{ Macro = '@monthly'; Expression = '0 0 1 * *' }
        @{ Macro = '@yearly'; Expression = '0 0 1 1 *' }
        @{ Macro = '@annually'; Expression = '0 0 1 1 *' }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Macro = $Macro; Expression = $Expression } {
            $cron = ConvertFrom-CronExpression $Macro | Select-Object * -ExcludeProperty Expression | ConvertTo-Json
            $cron | Should -Be (ConvertFrom-CronExpression $Expression | Select-Object * -ExcludeProperty Expression | ConvertTo-Json)
        }
    }

    It 'refuses <Expression>' -ForEach @(
        @{ Expression = '* * * *'; Message = '*5 fields*' }
        @{ Expression = '60 * * * *'; Message = '*minute*out of the range*' }
        @{ Expression = '* 24 * * *'; Message = '*hour*' }
        @{ Expression = '* * 0 * *'; Message = '*day of month*' }
        @{ Expression = '* * * 13 *'; Message = '*month*' }
        @{ Expression = '* * * * 8'; Message = '*day of week*' }
        @{ Expression = '*/0 * * * *'; Message = '*step*' }
        # Steps that only match once
        @{ Expression = '*/60 * * * *'; Message = "*minute field '*/60': the step 60 does not fit between 0 and 59, so only 0 would ever match. Write 0, which is the same." }
        @{ Expression = '/90 * * * *'; Message = '*only 0 would ever match. For a run every 90 minutes, use every="01:30:00" and startingAt instead of cron.' }
        @{ Expression = '0,*/90 * * * *'; Message = '*the step 90 does not fit*' }
        @{ Expression = '0-30/45 * * * *'; Message = '*the step 45 does not fit between 0 and 30, so only 0 *every 45 minutes*' }
        @{ Expression = '45/20 * * * *'; Message = '*the step 20 does not fit between 45 and 59, so only 45 *' }
        @{ Expression = '0 */24 * * *'; Message = "*hour field*Write 0, which is the same." }
        @{ Expression = '0 */36 * * *'; Message = '*every 36 hours, use every="1.12:00:00"*' }
        @{ Expression = '0 0 */31 * *'; Message = '*day of month field*Write 1, which is the same.' }
        @{ Expression = '0 0 */45 * *'; Message = '*every 45 days, use every="45.00:00:00"*' }
        @{ Expression = '0 0 */9999 * *'; Message = '*only 1 would ever match.' }
        @{ Expression = '0 0 1 */12 *'; Message = '*month field*Write 1, which is the same.' }
        @{ Expression = '0 0 1 */18 *'; Message = '*month field*only 1 would ever match.' }
        @{ Expression = '0 0 * * */7'; Message = '*day of week field*between 0 and 6*Write 0, which is the same.' }
        @{ Expression = '0 0 * * */14'; Message = '*every 14 days, use every="14.00:00:00"*' }
        @{ Expression = '30-10 * * * *'; Message = '*reversed*' }
        @{ Expression = '1,,2 * * * *'; Message = '*empty*' }
        @{ Expression = '* * * FOO *'; Message = "*'FOO' not recognized*" }
        @{ Expression = '@reboot'; Message = '*macro*' }
        @{ Expression = '0 9 * * 3#2'; Message = "*'3#2' needs the name of the day, such as WED#2*" }
        @{ Expression = '0 9 * * 5L'; Message = "*'5L' needs the name of the day*" }
        @{ Expression = '0 9 * * WED#6'; Message = "*'WED#6'*from 1 to 5*" }
        @{ Expression = '0 9 * * WED#'; Message = "*'WED#'*from 1 to 5*" }
        @{ Expression = '0 9 * * MON#1-WED#1'; Message = '*from 1 to 5*' }
        @{ Expression = '0 9 * * FOO#1'; Message = "*'FOO' not recognized*" }
        @{ Expression = '0 9 * * FOOL'; Message = "*'FOO' not recognized*" }
        @{ Expression = '0 9 * * L'; Message = "*'L' not recognized*" }
        @{ Expression = '0 9 MON#1 * *'; Message = "*day of month*'MON#1' not recognized*" }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Expression = $Expression; Message = $Message } {
            { ConvertFrom-CronExpression $Expression } | Should -Throw -ExpectedMessage $Message
        }
    }
}

Describe 'Test-CronTime' {

    # What the cron of Debian did with each expression on 2026-12-19, a Saturday
    It 'combines day of month and day of week as cron does: <Expression>' -ForEach @(
        @{ Expression = '* * 1 * 6'; Runs = $true }
        @{ Expression = '* * 19 * 1'; Runs = $true }
        @{ Expression = '* * 1-31 * 1'; Runs = $true }
        @{ Expression = '* * 19 * 0-6'; Runs = $true }
        @{ Expression = '* * 1,*/2 * 1'; Runs = $true }
        @{ Expression = '* * 1 * *'; Runs = $false }
        # A field that starts with an asterisk is not restricted
        @{ Expression = '* * */2 * 6'; Runs = $true }
        @{ Expression = '* * */2 * 1'; Runs = $false }
        @{ Expression = '* * */2,1 * 1'; Runs = $false }
        @{ Expression = '* * 1 * */6'; Runs = $false }
        # Not in cron: short for */2
        @{ Expression = '* * /2 * 1'; Runs = $false }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Expression = $Expression; Runs = $Runs } {
            Test-CronTime (ConvertFrom-CronExpression $Expression) ([datetime]'2026-12-19 13:24') | Should -Be $Runs
        }
    }

    It '<Expression> in 2027: <Days>' -ForEach @(
        @{ Expression = '0 9 * * WED#2'; Days = '01-13 02-10 03-10 04-14 05-12 06-09 07-14 08-11 09-08 10-13 11-10 12-08' }
        @{ Expression = '0 9 * * fril'; Days = '01-29 02-26 03-26 04-30 05-28 06-25 07-30 08-27 09-24 10-29 11-26 12-31' }
        @{ Expression = '0 9 * * SUN#1'; Days = '01-03 02-07 03-07 04-04 05-02 06-06 07-04 08-01 09-05 10-03 11-07 12-05' }
        @{ Expression = '0 9 * * FRI#5'; Days = '01-29 04-30 07-30 10-29 12-31' }
        @{ Expression = '0 9 * 1 MON#1,SATL'; Days = '01-04 01-30' }
        @{ Expression = '0 9 * 1 MON#1,WED'; Days = '01-04 01-06 01-13 01-20 01-27' }
        # With the day of month as well, one of them is enough, unless one of them starts with an asterisk
        @{ Expression = '0 9 15 1 MON#1'; Days = '01-04 01-15' }
        @{ Expression = '0 9 */2 1-3 MON#1'; Days = '02-01 03-01' }
    ) {
        InModuleScope ElektoCronPosh -Parameters @{ Expression = $Expression; Days = $Days } {
            $cron = ConvertFrom-CronExpression $Expression
            $found = for ($day = [datetime]'2027-01-01'; $day.Year -eq 2027; $day = $day.AddDays(1)) { if (Test-CronDate $cron $day) { $day.ToString('MM-dd') } }
            $found -join ' ' | Should -Be $Days
            Test-CronEver $cron | Should -BeTrue
        }
    }

    It 'knows that <_> never comes' -ForEach '0 9 */30 * MON#2', '0 9 31 2 *' {
        InModuleScope ElektoCronPosh -Parameters @{ Expression = $_ } { Test-CronEver (ConvertFrom-CronExpression $Expression) | Should -BeFalse }
    }

    It 'knows that the fifth Monday of February comes, in 2044' {
        InModuleScope ElektoCronPosh { Test-CronEver (ConvertFrom-CronExpression '0 9 * 2 MON#5') | Should -BeTrue }
    }

    It 'still looks at the month when one of the days is enough' {
        InModuleScope ElektoCronPosh {
            $cron = ConvertFrom-CronExpression '0 2 1 JAN MON'
            Test-CronTime $cron ([datetime]'2027-01-04 02:00') | Should -BeTrue   # a Monday
            Test-CronTime $cron ([datetime]'2027-01-01 02:00') | Should -BeTrue   # the 1st, a Friday
            Test-CronTime $cron ([datetime]'2027-02-01 02:00') | Should -BeFalse  # the 1st and a Monday, in February
        }
    }

    It 'checks minute, hour and month' {
        InModuleScope ElektoCronPosh {
            $cron = ConvertFrom-CronExpression '15 22 * 10 *'
            Test-CronTime $cron ([datetime]'2026-10-06 22:15') | Should -BeTrue
            Test-CronTime $cron ([datetime]'2026-10-06 22:16') | Should -BeFalse
            Test-CronTime $cron ([datetime]'2026-10-06 21:15') | Should -BeFalse
            Test-CronTime $cron ([datetime]'2026-11-06 22:15') | Should -BeFalse
        }
    }
}
