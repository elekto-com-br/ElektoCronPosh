BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force
    Mock -ModuleName ElektoCronPosh Start-CronJobProcess { Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId; 2147483000 }
    # The machine of the tests may have just started, and the silence is not counted from before that (see Boot.Tests.ps1)
    Mock -ModuleName ElektoCronPosh Get-CronUptime { [timespan]::FromDays(9) }
}

Describe 'Get-CronStatus' {

    It 'is healthy after a good call' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" /><Job id="off" cron="* * * * *" executable="shell" enabled="false" />'
        Invoke-CronScheduler $path | Out-Null
        $status = Get-CronStatus $path
        $status.Healthy | Should -BeTrue
        @($status.Problems).Count | Should -Be 0
        $status.Jobs | Should -Be 1
        $status.LastCall | Should -BeGreaterThan (Get-Date).AddMinutes(-2)
        $status.Account | Should -Not -BeNullOrEmpty
    }

    It 'says when the scheduler was never called, or went silent' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="0 0 1 1 *" executable="shell" />'
        (Get-CronStatus $path).Problems.Message | Should -BeLike '*never called*'
        Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(-40) | Out-Null
        $status = Get-CronStatus $path
        $status.Healthy | Should -BeFalse
        $status.Problems.Reason | Should -Be 'Silent'
        (Get-CronStatus $path -MaxSilence 01:00:00).Healthy | Should -BeTrue
    }

    It 'blames the disk of the state, and not the task, when that disk is not there' -Skip:(-not $IsWindows) {
        $disk = 'QWXYZ'.ToCharArray() | ForEach-Object { "${_}:\" } | Where-Object { $_ -notin [IO.Directory]::GetLogicalDrives() } | Select-Object -First 1
        $path = New-TestSchedule -Settings "<Settings stateDirectory=`"${disk}state`" />" -Jobs '<Job id="a" cron="0 22 * * *" executable="shell" />'
        $status = Get-CronStatus $path
        $status.Healthy | Should -BeFalse
        $status.Problems.Reason | Should -Be 'State'
        $status.Problems.Message | Should -BeLike "*cannot read the state in '${disk}state*"
        # And nobody is told that the job is on, or that it never ran
        { Get-CronJob $path } | Should -Throw -ExpectedMessage '*cannot read the state*'
        { Get-CronHistory $path } | Should -Throw -ExpectedMessage '*cannot read the state*'
        { Disable-CronJob $path a } | Should -Throw -ExpectedMessage '*cannot read the state*'
        { Enable-CronJob $path a } | Should -Throw -ExpectedMessage '*cannot read the state*'
    }

    It 'reports an invalid or missing schedule instead of failing' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="61 * * * *" executable="shell" />'
        $status = Get-CronStatus $path
        $status.Healthy | Should -BeFalse
        $status.Problems.Reason | Should -Be 'Schedule'
        $status.Problems.Message | Should -BeLike "*Job 'a'*61*"
        (Get-CronStatus (Join-Path $TestDrive 'nowhere.xml')).Problems.Message | Should -BeLike '*does not exist*'
    }

    It 'reports the jobs whose last run failed, until they succeed' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="0 0 1 1 *" executable="shell" /><Job id="b" cron="0 0 1 1 *" executable="shell" />'
        Invoke-CronScheduler $path | Out-Null
        Add-TestHistory $path a '2026-10-06 10:00' -Status Failed -Reason Timeout -Message 'too slow'
        Add-TestHistory $path a '2026-10-06 10:05' -Status Skipped -Reason StillRunning
        Add-TestHistory $path b '2026-10-06 10:00'
        $problem = (Get-CronStatus $path).Problems
        $problem.Id | Should -Be 'a'
        $problem.Reason | Should -Be 'Timeout'
        $problem.Message | Should -Be 'too slow'
        Add-TestHistory $path a '2026-10-06 10:10'
        (Get-CronStatus $path).Healthy | Should -BeTrue
    }

    It 'reports an included file that cannot be used, and since when, but not while it is being replaced' {
        $path = New-TestSchedule -Defaults '<Defaults maxDelay="00:20:00" />' -Jobs '<Include path="gone.xml" />'
        $warnings = $null
        Get-CronStatus $path -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        $warnings | Should -BeLike '*gone.xml*are stopped*'

        Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(-15) | Out-Null
        Invoke-CronScheduler $path | Out-Null
        (Get-CronStatus $path -WarningAction SilentlyContinue).Healthy | Should -BeTrue

        $path = New-TestSchedule -Defaults '<Defaults maxDelay="00:20:00" />' -Jobs '<Include path="gone.xml" />'
        $first = (Get-Date).AddMinutes(-25)
        Invoke-CronScheduler $path -Now $first | Out-Null
        Invoke-CronScheduler $path | Out-Null
        $problem = (Get-CronStatus $path).Problems
        $problem.Reason | Should -Be 'Include'
        $problem.Since | Should -Be $first.Date.AddMinutes([Math]::Floor($first.TimeOfDay.TotalMinutes))
    }

    It 'lists what is running, and what was left without an executor' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="0 0 1 1 *" executable="shell" /><Job id="b" cron="0 0 1 1 *" executable="shell" />'
        Invoke-CronScheduler $path | Out-Null
        $start = Get-TestProcessStart $PID
        Add-TestRunRecord $path a @{ ExecutorId = $PID; ExecutorStart = $start } | Out-Null
        Add-TestRunRecord $path b @{ ProgramId = $PID; ProgramStart = $start } | Out-Null
        $status = Get-CronStatus $path
        $status.Running.Id | Should -Be @('a', 'b')
        $status.Running.ExecutorId | Should -Be @($PID, $null)
        $status.Problems.Id | Should -Be 'b'
        $status.Problems.Reason | Should -Be 'Interrupted'
    }

    It 'only reads, and does not need the lock of the scheduler' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="0 0 1 1 *" executable="shell" />'
        Invoke-CronScheduler $path | Out-Null
        Add-TestRunRecord $path a | Out-Null
        $before = Get-ChildItem (Split-Path $path) -Recurse -File | ForEach-Object { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" }
        $lock = [IO.File]::Open((Get-TestStatePath $path 'scheduler.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try { Get-CronStatus $path | Should -Not -BeNullOrEmpty } finally { $lock.Dispose() }
        Get-ChildItem (Split-Path $path) -Recurse -File | ForEach-Object { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" } | Should -Be $before
    }
}
