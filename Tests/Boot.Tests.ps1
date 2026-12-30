BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:waiting = '<Settings waitAfterBoot="00:10:00" />'
    $script:everyMinute = '<Job id="every-minute" cron="* * * * *" executable="shell" />'
    # Not due around now, whatever the time of the test
    $script:far = (Get-Date).AddMonths(6)
    $script:idle = "<Job id=`"a`" cron=`"0 0 $($far.Day) $($far.Month) *`" executable=`"shell`" />"

    function Get-TestSnapshot([string]$Path) {
        # Every file and folder of the schedule, and when the files were written
        (Get-ChildItem (Split-Path $Path) -Recurse -Force | ForEach-Object { "$($_.FullName) $(if (-not $_.PSIsContainer) { $_.LastWriteTimeUtc.Ticks })" }) -join "`n"
    }

    function Invoke-TestTick([string]$Path, [datetime]$Now, [datetime]$Boot) {
        # A call at a time, on a machine that started at another
        InModuleScope ElektoCronPosh -Parameters @{ Path = $Path; Now = $Now; Uptime = $Now - $Boot } {
            param($Path, $Now, $Uptime)
            Invoke-CronSchedulerTick -Path $Path -Now $Now -Uptime $Uptime
        }
    }
}

Describe 'Uptime' {

    It 'is that of the machine' {
        $uptime = InModuleScope ElektoCronPosh { Get-CronUptime }
        [Math]::Abs(($uptime - (Get-Uptime)).TotalSeconds) | Should -BeLessThan 5
    }
}

Describe 'waitAfterBoot' {

    BeforeEach {
        # No real process: the history says that the executor ran the job
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId
            2147483000
        }
        $script:minutesUp = 0
        Mock -ModuleName ElektoCronPosh Get-CronUptime { [timespan]::FromMinutes($minutesUp) }
    }

    It 'nothing starts, and nothing is written, until the machine has been up for that long; then the scheduler catches up' {
        $due = (Get-Date).AddMinutes(-60)
        $cron = "$($due.Minute) $($due.Hour) * * *"
        $path = New-TestSchedule -Settings $waiting -Jobs @"
$everyMinute
<Job id="patient" cron="$cron" executable="shell" maxDelay="06:00:00" />
<Job id="lost" cron="$cron" executable="shell" />
"@
        Invoke-CronScheduler $path -Now (Get-Date).AddHours(-3) | Out-Null
        $before = Get-TestSnapshot $path

        foreach ($minutesUp in 0, 5, 9.9) {
            @(Invoke-CronScheduler $path).Count | Should -Be 0
            Get-TestSnapshot $path | Should -Be $before
        }

        $minutesUp = 10
        (Invoke-CronScheduler $path).Id | Should -Be 'every-minute', 'patient'
        (Get-CronHistory $path lost).Reason | Should -Be 'Missed'
        @(@(Get-TestLog $path) -like '*First call after the machine started, 10 minutes ago: waitAfterBoot is 00:10:00.*').Count | Should -Be 1
    }

    It 'before the first call ever, leaves nothing either' {
        $path = New-TestSchedule -Settings $waiting -Jobs $everyMinute
        @(Invoke-CronScheduler $path).Count | Should -Be 0
        @(Get-ChildItem (Split-Path $path) -Force).Name | Should -Be 'test.xml'
        $minutesUp = 10
        @(Invoke-CronScheduler $path).Count | Should -Be 1
        @(Get-TestLog $path) -like '*First call*' | Should -BeNullOrEmpty
    }

    It 'the log tells of the wait once for each boot, with the previous call' {
        $path = New-TestSchedule -Settings $waiting -Jobs $everyMinute
        $boot = [datetime]'2026-10-06 10:00:20'
        foreach ($minute in 5..20) { Invoke-TestTick $path "2026-10-06 10:$('{0:00}' -f $minute):00" $boot | Out-Null }
        # Off for less time than the wait
        $boot = [datetime]'2026-10-06 10:22:40'
        foreach ($minute in 23..45) { Invoke-TestTick $path "2026-10-06 10:$('{0:00}' -f $minute):00" $boot | Out-Null }

        $lines = @(@(Get-TestLog $path) -like '*First call after*')
        $lines.Count | Should -Be 1
        $lines[0] | Should -BeLike '*10 minutes ago*The previous one was at 2026-10-06 10:20.'
        $first = Get-CronHistory $path | Where-Object Due -GT '2026-10-06 10:20' | Sort-Object Due | Select-Object -First 1
        $first.Due | Should -Be ([datetime]'2026-10-06 10:33')
    }

    It 'the shortest wait is told, too' {
        $path = New-TestSchedule -Settings '<Settings waitAfterBoot="00:01:00" />' -Jobs $everyMinute
        Invoke-TestTick $path '2026-10-06 10:00:59' '2026-10-01' | Out-Null
        @(Invoke-TestTick $path '2026-10-06 10:02:00' '2026-10-06 10:01:01').Count | Should -Be 0
        @(Invoke-TestTick $path '2026-10-06 10:03:00' '2026-10-06 10:01:01').Count | Should -Be 1
        @(Invoke-TestTick $path '2026-10-06 10:04:00' '2026-10-06 10:01:01').Count | Should -Be 1
        @(@(Get-TestLog $path) -like '*First call after*').Count | Should -Be 1
    }

    It 'tells why in the verbose stream, and not as a warning, which cron would send by email' {
        $path = New-TestSchedule -Settings $waiting -Jobs $everyMinute
        $minutesUp = 2.7
        $output = @(Invoke-CronScheduler $path -Verbose *>&1)
        $output.Count | Should -Be 1
        $output[0] | Should -BeOfType [Management.Automation.VerboseRecord]
        "$($output[0])" | Should -Be 'The machine has been up for 2 minute(s): nothing starts before 00:10:00 (waitAfterBoot).'
        @(Invoke-CronScheduler $path *>&1).Count | Should -Be 0
    }

    It 'without it, nothing changes: the jobs start as soon as the scheduler is called' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-CronScheduler $path -Now (Get-Date).AddHours(-3) | Out-Null
        @(Invoke-CronScheduler $path).Count | Should -Be 1
        @(Get-TestLog $path) -like '*First call*' | Should -BeNullOrEmpty
    }

    It 'does not hold a simulation, with -Now' {
        $path = New-TestSchedule -Settings $waiting -Jobs $everyMinute
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05' -WhatIf).Count | Should -Be 1
        @(Invoke-CronScheduler $path -Now '2026-10-06 10:05').Count | Should -Be 1
    }

    It 'holds -Continuous, too' {
        Mock -ModuleName ElektoCronPosh Start-Sleep { throw 'end of the turn' }
        $path = New-TestSchedule -Settings $waiting -Jobs $everyMinute
        { Invoke-CronScheduler $path -Continuous } | Should -Throw 'end of the turn'
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 0 -Exactly
        $minutesUp = 11
        { Invoke-CronScheduler $path -Continuous } | Should -Throw 'end of the turn'
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 1 -Exactly
    }

    It 'the run that the restart interrupted is found by the first call after the wait' {
        $path = New-TestSchedule -Settings $waiting -Jobs $idle
        $record = Add-TestRunRecord $path a
        Invoke-CronScheduler $path | Out-Null
        Test-Path $record | Should -BeTrue
        $minutesUp = 10
        Invoke-CronScheduler $path | Out-Null
        Test-Path $record | Should -BeFalse
        (Get-CronHistory $path a).Reason | Should -Be 'Interrupted'
    }

    It 'a request waits, and says until when' {
        $path = New-TestSchedule -Settings $waiting -Jobs $idle
        Invoke-CronScheduler $path -Now (Get-Date).AddHours(-3) | Out-Null
        $minutesUp = 4
        $warnings = $null
        $request = Request-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue
        $warnings.Count | Should -Be 1
        "$warnings" | Should -Match 'nothing runs before (?<until>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) \(waitAfterBoot\)'
        [void]("$warnings" -match 'before (?<until>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)')
        ([datetime]$Matches.until - (Get-Date)).TotalMinutes | Should -BeGreaterThan 5
        ([datetime]$Matches.until - (Get-Date)).TotalMinutes | Should -BeLessOrEqual 6

        @(Invoke-CronScheduler $path).Count | Should -Be 0
        $minutesUp = 10
        (Invoke-CronScheduler $path).Id | Should -Be 'a'
        (Get-CronHistory $path a).RunId | Should -Be $request.RunId
    }

    It 'a job run by hand does not wait' {
        $path = New-TestSchedule -Settings $waiting -Jobs (New-ShellJob -Id a -Windows 'echo hi' -Unix 'echo hi')
        Invoke-CronJob $path a | Out-Null
        (Get-CronHistory $path a).Status | Should -Be 'Succeeded'
    }

    It 'a schedule that cannot be used is still an error during the wait' {
        $path = New-TestSchedule -Settings $waiting -Jobs '<Job id="a" cron="61 * * * *" executable="shell" />'
        { Invoke-CronScheduler $path } | Should -Throw '*61*'
    }
}

Describe 'Get-CronStatus after a boot' {

    BeforeEach {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { 2147483000 }
        $script:minutesUp = 0
        Mock -ModuleName ElektoCronPosh Get-CronUptime { [timespan]::FromMinutes($minutesUp) }
    }

    It 'with a machine that was off for three hours, <Wait> of wait and <Up> minutes up: <Problem>' -ForEach @(
        @{ Wait = '00:00:00'; Up = 1; Problem = 'none' }
        @{ Wait = '00:00:00'; Up = 14; Problem = 'none' }
        @{ Wait = '00:00:00'; Up = 16; Problem = 'Silent' }
        @{ Wait = '00:10:00'; Up = 1; Problem = 'none' }
        @{ Wait = '00:10:00'; Up = 12; Problem = 'none' }
        @{ Wait = '00:10:00'; Up = 24; Problem = 'none' }
        @{ Wait = '00:10:00'; Up = 26; Problem = 'Silent' }
    ) {
        $path = New-TestSchedule -Settings "<Settings waitAfterBoot=`"$Wait`" />" -Jobs $idle
        Invoke-CronScheduler $path -Now (Get-Date).AddHours(-3) | Out-Null
        $minutesUp = $Up
        $status = Get-CronStatus $path
        $status.Healthy | Should -Be ($Problem -eq 'none')
        ($status.Problems.Reason ?? 'none') | Should -Be $Problem

        $left = ([timespan]$Wait).TotalMinutes - $Up
        if ($left -gt 0) { [Math]::Abs(($status.WaitingUntil - (Get-Date)).TotalMinutes - $left) | Should -BeLessThan 0.5 }
        else { $status.WaitingUntil | Should -BeNullOrEmpty }
    }

    It 'on a machine that has been up all along, counts from the last call' {
        $path = New-TestSchedule -Settings $waiting -Jobs $idle
        $minutesUp = 10000
        Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(-12) | Out-Null
        (Get-CronStatus $path).Healthy | Should -BeTrue
        (Get-CronStatus $path -MaxSilence 00:10:00).Problems.Reason | Should -Be 'Silent'
    }

    It 'does not say that the scheduler was never called while its calls leave no trace' {
        $path = New-TestSchedule -Settings $waiting -Jobs $idle
        $minutesUp = 9
        (Get-CronStatus $path).Healthy | Should -BeTrue
        $minutesUp = 11
        (Get-CronStatus $path).Problems.Message | Should -BeLike '*never called*'

        $minutesUp = 1
        (Get-CronStatus (New-TestSchedule -Jobs $idle)).Problems.Message | Should -BeLike '*never called*'
    }

    It 'shows the end of the wait only while there is one' {
        $path = New-TestSchedule -Settings $waiting -Jobs $idle
        $minutesUp = 3
        Get-CronStatus $path | Out-String | Should -Match 'WaitingUntil\s*:\s*\S'
        $minutesUp = 30
        $status = Get-CronStatus $path
        $status | Out-String | Should -Not -Match 'WaitingUntil'
        $status.PSObject.Properties.Name | Should -Contain 'WaitingUntil'
        ($status | ConvertTo-Json -Depth 1 -WarningAction SilentlyContinue) | Should -Match '"WaitingUntil": null'
    }

    It 'Request-CronJob uses the same measure to say that the scheduler seems to have stopped' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-CronScheduler $path -Now (Get-Date).AddHours(-3) | Out-Null
        $warnings = $null
        $minutesUp = 14
        Request-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        $warnings | Should -BeNullOrEmpty
        $minutesUp = 16
        Request-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        "$warnings" | Should -BeLike '*was last called at *'
    }
}

Describe 'Validating waitAfterBoot' {

    It 'takes <Value>' -ForEach @(
        @{ Value = '00:00:00' }
        @{ Value = '00:07:30' }
        @{ Value = '00:30:00' }
    ) {
        $path = New-TestSchedule -Settings "<Settings waitAfterBoot=`"$Value`" />" -Jobs $everyMinute
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { (Import-CronSchedule $Path).WaitAfterBoot } | Should -Be ([timespan]$Value)
    }

    It 'is zero when omitted' {
        $path = New-TestSchedule -Jobs $everyMinute
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { (Import-CronSchedule $Path).WaitAfterBoot } | Should -Be ([timespan]::Zero)
    }

    It 'refuses <Value>' -ForEach @(
        @{ Value = '00:30:01'; Message = '*Settings: waitAfterBoot="00:30:01" is not valid; it can be at most 00:30:00.' }
        @{ Value = '1.00:00:00'; Message = '*Settings: waitAfterBoot="1.00:00:00" is not valid; it can be at most 00:30:00.' }
        @{ Value = '10'; Message = '*Settings: waitAfterBoot="10" is not valid; expected a duration as hh:mm:ss*' }
    ) {
        $path = New-TestSchedule -Settings "<Settings waitAfterBoot=`"$Value`" />" -Jobs $everyMinute
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeFalse
        $warnings.Count | Should -Be 1
        "$warnings" | Should -BeLike $Message
    }

    It 'the longest time between two runs of <When> is <Gap>' -ForEach @(
        @{ When = 'cron="* * * * *"'; Gap = '00:01:00' }
        @{ When = 'cron="2-59/5 * * * *"'; Gap = '00:05:00' }
        @{ When = 'cron="0,20 * * * *"'; Gap = '00:40:00' }
        @{ When = 'cron="*/5 8-18 * * *"'; Gap = '13:05:00' }
        @{ When = 'cron="0 7 * * *"'; Gap = '1.00:00:00' }
        @{ When = 'every="07:45:00" startingAt="2027-01-04T00:00"'; Gap = '07:45:00' }
    ) {
        $path = New-TestSchedule -Jobs "<Job id=`"a`" $When executable=`"shell`" />"
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { Get-CronLongestGap (Import-CronSchedule $Path).Jobs[0] } | Should -Be ([timespan]$Gap)
    }

    It 'warns, without invalidating, about the jobs that can miss a run because of a wait of <Wait>' -ForEach @(
        @{ Wait = '00:10:00'; Jobs = 'tight' }
        @{ Wait = '00:12:00'; Jobs = 'tight, usual, interval' }
        @{ Wait = '00:05:00'; Jobs = $null }
    ) {
        $path = New-TestSchedule -Settings "<Settings waitAfterBoot=`"$Wait`" />" -Jobs @'
<Job id="tight" cron="0 7 * * *" executable="shell" maxDelay="00:12:00" />
<Job id="usual" cron="0 7 * * *" executable="shell" />
<Job id="interval" every="00:20:00" startingAt="2027-01-04T00:00" executable="shell" />
<Job id="frequent" cron="*/5 * * * *" executable="shell" maxDelay="00:06:00" />
<Job id="patient" cron="0 7 * * *" executable="shell" maxDelay="01:00:00" />
'@
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeTrue
        if ($Jobs) {
            $warnings.Count | Should -Be 1
            "$warnings" | Should -BeLike "With a waitAfterBoot of $Wait, and a call every 5 minutes*and the run is missed: $Jobs."
        }
        else { $warnings | Should -BeNullOrEmpty }
    }

    It 'without it, says nothing about a wait' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="0 7 * * *" executable="shell" maxDelay="00:02:00" />'
        $warnings = $null
        Test-CronSchedule $path -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeTrue
        $warnings.Count | Should -Be 1
        "$warnings" | Should -BeLike 'A maxDelay under 5 minutes*'
    }
}
