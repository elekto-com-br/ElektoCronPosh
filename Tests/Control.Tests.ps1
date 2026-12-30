BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    $script:everyMinute = '<Job id="a" cron="* * * * *" executable="shell" /><Job id="b" cron="* * * * *" executable="shell" />'
    # Not due around now, whatever the time of the test
    $script:far = (Get-Date).AddMonths(6)
    $script:idle = "<Job id=`"a`" cron=`"0 0 $($far.Day) $($far.Month) *`" executable=`"shell`" />"

    function Get-ControlFile([string]$Path, [string]$Kind) {
        $directory = Get-TestStatePath $Path $Kind
        if (Test-Path $directory) { @(Get-ChildItem -LiteralPath $directory -File) } else { @() }
    }

    function Invoke-TestCall([string]$Path, [double]$After = 0) {
        # A call of the scheduler, so many minutes from now
        @(Invoke-CronScheduler $Path -Now (Get-Date).AddMinutes($After))
    }
}

Describe 'Disable-CronJob and Enable-CronJob' {

    BeforeEach {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId
            2147483000
        }
    }

    It 'the job stays off until it is enabled, and owes nothing then' {
        $path = New-TestSchedule -Jobs $everyMinute
        (Invoke-TestCall $path).Id | Should -Be 'a', 'b'

        $job = Disable-CronJob $path a
        $job.Enabled | Should -BeFalse
        $job.NextRun | Should -BeNullOrEmpty
        $job.DisabledBy | Should -Be (InModuleScope ElektoCronPosh { Get-CronAccount })
        ((Get-Date) - $job.DisabledSince).TotalMinutes | Should -BeLessThan 1

        (Invoke-TestCall $path 5).Id | Should -Be 'b'
        (Invoke-TestCall $path 10).Id | Should -Be 'b'
        @(@(Get-TestLog $path) -like '*`[a`] Disabled by *until Enable-CronJob*').Count | Should -Be 1

        (Enable-CronJob $path a).NextRun | Should -Not -BeNullOrEmpty
        $back = Invoke-TestCall $path 15 | Where-Object Id -EQ a
        $back.Coalesced | Should -Be 4
        @(@(Get-TestLog $path) -like '*`[a`] Enabled again*').Count | Should -Be 1
    }

    It 'what came due while the job was off is not made up for, even if the scheduler was not called in the meantime' {
        Mock -ModuleName ElektoCronPosh Start-CronNotice { $script:told = $Notices.Count }
        $now = Get-Date
        $cron = { param($minutes) $at = $now.AddMinutes($minutes); "$($at.Minute) $($at.Hour) * * *" }
        $path = New-TestSchedule -Jobs @"
<Job id="patient" cron="$(& $cron -30)" executable="shell" maxDelay="06:00:00" />
<Job id="hurried" cron="$(& $cron -40)" executable="shell" />
<Job id="later" cron="$(& $cron 3)" executable="shell" />
<Job id="untouched" cron="$(& $cron -30)" executable="shell" maxDelay="06:00:00" />
"@
        Invoke-TestCall $path -80 | Out-Null
        Disable-CronJob $path patient, hurried, later | Out-Null
        Invoke-TestCall $path -79 | Out-Null
        Enable-CronJob $path patient, hurried, later | Out-Null

        (Invoke-TestCall $path).Id | Should -Be 'untouched'
        $told | Should -Be 0
        @(@(Get-TestLog $path) -like '*Enabled again by *').Count | Should -Be 3
        (Invoke-TestCall $path 5).Id | Should -Be 'later'
        (Get-ControlFile $path enabled).Count | Should -Be 0
        @(@(Get-TestLog $path) -like '*Enabled again*').Count | Should -Be 3
    }

    It 'nor is it when the job was turned off and on between two calls, or when its file was away at the first one' {
        $now = Get-Date
        $at = $now.AddMinutes(-2)
        $path = New-TestSchedule -Jobs '<Include path="jobs.xml" />' -Files @{
            'jobs.xml' = "<Schedule version=`"1`"><Jobs><Job id=`"a`" cron=`"$($at.Minute) $($at.Hour) * * *`" executable=`"shell`" maxDelay=`"01:00:00`" /></Jobs></Schedule>"
        }
        $included = Join-Path (Split-Path $path) 'jobs.xml'
        $text = Get-Content -LiteralPath $included -Raw
        Invoke-TestCall $path -5 | Out-Null
        Disable-CronJob $path a | Out-Null
        Enable-CronJob $path a | Out-Null
        Remove-Item -LiteralPath $included
        (Invoke-TestCall $path 1).Count | Should -Be 0
        Set-Content -LiteralPath $included -Value $text
        (Invoke-TestCall $path 2).Count | Should -Be 0
        (Get-ControlFile $path enabled).Count | Should -Be 0
    }

    It 'enabling a job that is not off does not make it lose what it owes' {
        $at = (Get-Date).AddMinutes(-2)
        $path = New-TestSchedule -Jobs "<Job id=`"a`" cron=`"$($at.Minute) $($at.Hour) * * *`" executable=`"shell`" />"
        Invoke-TestCall $path -5 | Out-Null
        Enable-CronJob $path a | Out-Null
        (Invoke-TestCall $path).Id | Should -Be 'a'
    }

    It 'survives a new version of the file, a lost state and a long absence of the file of the job' {
        $path = New-TestSchedule -Jobs '<Include path="sub/jobs.xml" /><Job id="b" cron="* * * * *" executable="shell" />' -Files @{
            'sub/jobs.xml' = '<Schedule version="1"><Jobs><Job id="a" cron="* * * * *" executable="shell" /></Jobs></Schedule>'
        }
        $included = Join-Path (Split-Path $path) 'sub' 'jobs.xml'
        Invoke-TestCall $path | Out-Null
        Disable-CronJob $path a | Out-Null

        Set-Content -LiteralPath (Get-TestStatePath $path 'state.json') -Value 'damaged'
        (Invoke-TestCall $path 5).Id | Should -Be 'b'

        $text = Get-Content -LiteralPath $included -Raw
        Remove-Item -LiteralPath $included
        (Invoke-TestCall $path 10).Id | Should -Be 'b'
        (Invoke-TestCall $path 60000).Id | Should -Be 'b'
        # The same id, whatever the case
        Set-Content -LiteralPath $included -Value $text.Replace('id="a"', 'id="A"')
        (Invoke-TestCall $path 60005).Id | Should -Be 'b'
    }

    It 'takes several ids and wildcards, and refuses an id that does not exist without changing anything' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        { Disable-CronJob $path a, other } | Should -Throw "*The job 'other' does not exist*"
        { Enable-CronJob $path other } | Should -Throw "*The job 'other' does not exist*"
        (Get-ControlFile $path disabled).Count | Should -Be 0

        (Disable-CronJob $path *).Id | Should -Be 'a', 'b'
        (Invoke-TestCall $path 5).Count | Should -Be 0
        (Enable-CronJob $path a, b).Enabled | Should -Be $true, $true
        (Invoke-TestCall $path 10).Count | Should -Be 2
    }

    It 'says that a job is off in the schedule file, and cannot be enabled elsewhere' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" enabled="false" />'
        Invoke-TestCall $path | Out-Null
        $problem = $null
        (Enable-CronJob $path a -ErrorAction SilentlyContinue -ErrorVariable problem).Enabled | Should -BeFalse
        "$problem" | Should -BeLike "*The job 'a' is still disabled: it has enabled=`"false`" in '$path'*"
        (Invoke-TestCall $path 5).Count | Should -Be 0
    }

    It 'with -WhatIf changes nothing' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        Disable-CronJob $path a -WhatIf | Should -BeNullOrEmpty
        (Get-ControlFile $path disabled).Count | Should -Be 0
        Disable-CronJob $path a | Out-Null
        Enable-CronJob $path a -WhatIf | Should -BeNullOrEmpty
        (Get-ControlFile $path disabled).Count | Should -Be 1
        Request-CronJob $path a -WhatIf | Should -BeNullOrEmpty
        (Get-ControlFile $path requests).Count | Should -Be 0
    }

    It 'touches neither the log nor the state that the scheduler writes, which may be of another account' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        $state = Get-TestStatePath $path 'state.json'
        $before = (Get-FileHash $state).Hash, @(Get-TestLog $path).Count
        Set-ItemProperty -LiteralPath $state -Name LastWriteTime -Value ([datetime]'2026-01-01')

        Disable-CronJob $path a | Out-Null
        Enable-CronJob $path a | Out-Null
        Request-CronJob $path a -WarningAction SilentlyContinue | Out-Null

        (Get-FileHash $state).Hash, @(Get-TestLog $path).Count | Should -Be $before
        (Get-Item $state).LastWriteTime | Should -Be ([datetime]'2026-01-01')
    }

    It 'before the first call of the scheduler works, and warns about who owns the state' {
        $path = New-TestSchedule -Jobs $everyMinute
        $warnings = $null
        Disable-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        "$warnings" | Should -BeLike '*was created now, by *has to be able to write there*'
        (Invoke-TestCall $path).Id | Should -Be 'b'
    }

    It 'a job is off even if what is in the file cannot be used' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        Set-Content -LiteralPath (Get-TestStatePath $path 'disabled/a.json') -Value ''
        (Invoke-TestCall $path 5).Id | Should -Be 'b'
        (Get-CronJob $path a).DisabledBy | Should -Be '(unknown)'
        (Enable-CronJob $path a).Enabled | Should -BeTrue
    }

    It 'an account that cannot read the state gets an error, and not a job that seems to be on' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        Disable-CronJob $path a | Out-Null
        # A job that never ran has no file to trip over
        Get-ChildItem (Get-TestStatePath $path 'history') | Remove-Item
        $state = Get-TestStatePath $path
        if ($IsWindows) { icacls $state /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' | Out-Null } else { chmod 000 $state }
        try {
            # root, and an administrator whose privileges are all on, as in a runner of GitHub, read it all the same
            $denied = try { [void][IO.Directory]::GetFiles($state); $false } catch { $true }
            if (-not $denied) {
                Set-ItResult -Skipped -Because 'this account reads a folder even without permission'
                return
            }
            { Get-CronJob $path } | Should -Throw '*cannot read the state in*'
            { Get-CronHistory $path } | Should -Throw '*cannot read the state in*'
            { Enable-CronJob $path a } | Should -Throw '*cannot read the state in*'
            { Disable-CronJob $path b } | Should -Throw '*cannot read the state in*'
            { Request-CronJob $path b } | Should -Throw '*cannot read the state in*'
            { Invoke-TestCall $path 5 } | Should -Throw
            $problem = (Get-CronStatus $path).Problems
            $problem.Reason | Should -Be 'State'
            $problem.Message | Should -BeLike '*cannot read the state in*'
            # When the jobs are due is in the schedule file, which can be read
            $warnings = $null
            @(Get-CronOccurrence $path -Days 1 -WarningVariable warnings -WarningAction SilentlyContinue).Count | Should -BeGreaterThan 0
            "$warnings" | Should -BeLike '*turned off with Disable-CronJob*cannot read the state in*'
        }
        finally {
            if ($IsWindows) { icacls $state /reset /T | Out-Null } else { chmod 755 $state }
        }
        (Get-CronJob $path a).Enabled | Should -BeFalse
    }

    It 'disabling twice keeps who did it first' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        Set-Content -LiteralPath (Get-TestStatePath $path 'disabled/a.json') -Value '{ "Time": "2026-01-02T03:04:05", "Account": "somebody\nelse" }'
        $job = Disable-CronJob $path a
        $job.DisabledBy | Should -Be 'somebody else'
        $job.DisabledSince | Should -Be ([datetime]'2026-01-02 03:04:05')
    }

    It 'shows in Get-CronStatus, and is neither a problem nor lets an old failure be one' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        Add-TestHistory $path a (Get-Date) -Status Failed -Reason Timeout
        (Get-CronStatus $path).Healthy | Should -BeFalse
        Disable-CronJob $path a | Out-Null
        $status = Get-CronStatus $path
        $status.Healthy | Should -BeTrue
        $status.Jobs | Should -Be 1
        $status.Disabled.Id | Should -Be 'a'
        $status | Out-String | Should -Match 'Disabled +: a \(since \d{4}-\d\d-\d\d \d\d:\d\d, by '
        Get-CronJob $path | Out-String | Should -BeLike '*disabled*'
        @(Get-CronOccurrence $path -Days 1 | Select-Object -ExpandProperty Id -Unique) | Should -Be 'b'
    }

    It 'a run that did not begin yet is dropped when the job is disabled' {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { 2147483000 }
        $path = New-TestSchedule -Jobs $idle.Replace('cron="', 'maxDelay="01:00:00" cron="')
        $due = [datetime]::new($far.Year, $far.Month, $far.Day)
        (Invoke-CronScheduler $path -Now $due).Try | Should -Be 1
        Disable-CronJob $path a | Out-Null
        @(Invoke-CronScheduler $path -Now $due.AddMinutes(5)).Count | Should -Be 0
        Enable-CronJob $path a | Out-Null
        @(Invoke-CronScheduler $path -Now $due.AddMinutes(10)).Count | Should -Be 0
    }
}

Describe 'Request-CronJob' {

    BeforeEach {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess {
            Add-TestHistory $Schedule.Path $Job.Id $ScheduledTime -RunId $RunId
            2147483000
        }
    }

    It 'the next call starts the job, once, with the id of the request' {
        $path = New-TestSchedule -Jobs $idle
        (Invoke-TestCall $path).Count | Should -Be 0

        $request = Request-CronJob $path a
        $request.Id | Should -Be 'a'
        $request.RunId | Should -Match '^[0-9a-f]{12}$'
        $request.RequestedBy | Should -Not -BeNullOrEmpty
        (Get-CronJob $path a).Requested | Should -Not -BeNullOrEmpty
        Get-CronJob $path a | Out-String | Should -BeLike '*at the next call*'

        $result = Invoke-TestCall $path 5
        $result.Count | Should -Be 1
        $result[0].RequestedBy | Should -Be $request.RequestedBy
        ($result[0].ScheduledTime - $request.Requested).Duration().TotalSeconds | Should -BeLessThan 2
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 1 -Exactly -ParameterFilter {
            $RunId -eq $request.RunId -and $RequestedBy -eq $request.RequestedBy
        }
        "$(Get-TestLog $path)" | Should -BeLike "*Started the run due *; requested by $($request.RequestedBy).*"

        (Get-ControlFile $path requests).Count | Should -Be 0
        (Get-CronJob $path a).Requested | Should -BeNullOrEmpty
        (Invoke-TestCall $path 10).Count | Should -Be 0
    }

    It 'runs a job that is off <Where>' -ForEach @(
        @{ Where = 'in the file'; Attribute = 'enabled="false"' }
        @{ Where = 'by Disable-CronJob'; Attribute = '' }
    ) {
        $path = New-TestSchedule -Jobs "<Job id=`"a`" cron=`"* * * * *`" executable=`"shell`" $Attribute />"
        Invoke-TestCall $path | Out-Null
        if (-not $Attribute) { Disable-CronJob $path a | Out-Null }
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 5).Id | Should -Be 'a'
        (Invoke-TestCall $path 10).Count | Should -Be 0
        (Get-CronJob $path a).Enabled | Should -BeFalse
    }

    It 'does not look at the calendar' {
        $path = New-TestSchedule -Calendars '<Calendar name="none" weekend="Sunday Monday Tuesday Wednesday Thursday Friday Saturday" />' `
            -Jobs '<Job id="a" cron="* * * * *" calendar="none" executable="shell" />'
        (Invoke-TestCall $path).Count | Should -Be 0
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 5).Id | Should -Be 'a'
    }

    It 'one run serves for what is due and for the request' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        Invoke-TestCall $path | Out-Null
        $request = Request-CronJob $path a
        $result = Invoke-TestCall $path 5
        $result.Count | Should -Be 1
        $result[0].ScheduledTime.Second | Should -Be 0
        $result[0].ScheduledTime | Should -BeGreaterThan $request.Requested
        @(Get-CronHistory $path a | Where-Object RunId -EQ $request.RunId).Count | Should -Be 1
        (Get-ControlFile $path requests).Count | Should -Be 0
    }

    It 'waits for the previous run to end, and says so once' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        $record = Add-TestRunRecord $path a @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID }
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 5).Count | Should -Be 0
        (Invoke-TestCall $path 10).Count | Should -Be 0
        @(@(Get-TestLog $path) -like '*The run requested by *waits for the previous one*').Count | Should -Be 1
        (Get-CronJob $path a).Requested | Should -Not -BeNullOrEmpty
        Remove-Item -LiteralPath $record
        (Invoke-TestCall $path 15).Count | Should -Be 1
    }

    It 'does not wait for the previous run with allowOverlap' {
        $path = New-TestSchedule -Jobs $idle.Replace('cron="', 'allowOverlap="true" cron="')
        Invoke-TestCall $path | Out-Null
        Add-TestRunRecord $path a @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID } | Out-Null
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 5).Count | Should -Be 1
    }

    It 'is dropped after an hour, because <Cause>, and that is not a failure' -ForEach @(
        @{ Cause = 'the scheduler was not called'; Busy = $false }
        @{ Cause = 'the previous run did not end'; Busy = $true }
    ) {
        $path = New-TestSchedule -OnFailure '<OnFailure><Run executable="shell" arguments="exit 0" /></OnFailure>' -Jobs $idle
        Mock -ModuleName ElektoCronPosh Start-CronNotice { $script:told = $Notices.Count }
        Invoke-TestCall $path | Out-Null
        if ($Busy) { Add-TestRunRecord $path a @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID } | Out-Null }
        $request = Request-CronJob $path a
        if ($Busy) { (Invoke-TestCall $path 59).Count | Should -Be 0 }
        (Invoke-TestCall $path 62).Count | Should -Be 0
        $told | Should -Be 0
        $run = Get-CronHistory $path a
        $run.RunId | Should -Be $request.RunId
        $run.Status, $run.Reason | Should -Be 'Skipped', 'Expired'
        $run.RequestedBy | Should -Be $request.RequestedBy
        "$(Get-TestLog $path)" | Should -BeLike "*WARN*was dropped: $Cause within an hour of the request.*"
        (Get-ControlFile $path requests).Count | Should -Be 0
        (Get-CronStatus $path).Problems | Where-Object Id -EQ a | Should -BeNullOrEmpty
    }

    It 'a request that cannot be deleted does not start the job again, even if the state is lost' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        Mock -ModuleName ElektoCronPosh Remove-CronFile { 'Access denied.' }
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 5).Count | Should -Be 1
        (Invoke-TestCall $path 10).Count | Should -Be 0
        Remove-Item -LiteralPath (Get-TestStatePath $path 'state.json')
        (Invoke-TestCall $path 15).Count | Should -Be 0
        (Get-CronJob $path a).Requested | Should -BeNullOrEmpty
        # Another request is served all the same
        Request-CronJob $path a | Out-Null
        (Invoke-TestCall $path 20).Count | Should -Be 1
        (Invoke-TestCall $path 25).Count | Should -Be 0
        (Invoke-TestCall $path 90).Count | Should -Be 0
        @(Get-CronHistory $path a).Count | Should -Be 2
    }

    It 'when the state cannot be saved, the request stays for the next call' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        Request-CronJob $path a | Out-Null
        Mock -ModuleName ElektoCronPosh Save-CronState { throw 'The disk is full.' }
        { Invoke-TestCall $path 5 } | Should -Throw '*disk is full*'
        Should -Invoke -ModuleName ElektoCronPosh Start-CronJobProcess -Times 0 -Exactly
        (Get-ControlFile $path requests).Count | Should -Be 1
    }

    It 'a run that does not begin is tried again with the same id, whatever the maxDelay, and then fails' {
        $script:ids = [Collections.Generic.List[string]]::new()
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { $ids.Add($RunId); 2147483000 }
        Mock -ModuleName ElektoCronPosh Start-CronNotice { $script:told = $Notices }
        $path = New-TestSchedule -Jobs $idle.Replace('cron="', 'enabled="false" maxDelay="00:01:00" cron="')
        Invoke-TestCall $path | Out-Null
        $request = Request-CronJob $path a
        (Invoke-TestCall $path 5).Try | Should -Be 1
        (Invoke-TestCall $path 10).Try | Should -Be 2
        (Invoke-TestCall $path 15).Try | Should -Be 3
        (Invoke-TestCall $path 20).Count | Should -Be 0
        $ids | Should -Be ($request.RunId, $request.RunId, $request.RunId)
        $told.Reason | Should -Be 'NotStarted'
        # Whoever waits for the run by its id finds how it ended
        $run = Get-CronHistory $path a
        $run.RunId, $run.RequestedBy | Should -Be $request.RunId, $request.RequestedBy
        (Invoke-TestCall $path 25).Count | Should -Be 0
    }

    It 'a run that did not begin waits, too, if the job is running by then' {
        $script:ids = [Collections.Generic.List[string]]::new()
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { $ids.Add($RunId); 2147483000 }
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'
        Invoke-TestCall $path | Out-Null
        $request = Request-CronJob $path a
        (Invoke-TestCall $path 5).Count | Should -Be 1
        $record = Add-TestRunRecord $path a @{ ExecutorId = $PID; ExecutorStart = Get-TestProcessStart $PID }
        (Invoke-TestCall $path 10).Count | Should -Be 0
        Remove-Item -LiteralPath $record
        (Invoke-TestCall $path 15).RequestedBy | Should -Be $request.RequestedBy
        $ids[-1] | Should -Be $request.RunId
    }

    It 'asked twice, there is one request' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        $first = Request-CronJob $path a
        $warnings = $null
        $second = Request-CronJob $path A -WarningVariable warnings -WarningAction SilentlyContinue
        $second.RunId | Should -Be $first.RunId
        "$warnings" | Should -BeLike '*was already requested, by *'
        (Get-ControlFile $path requests).Count | Should -Be 1
    }

    It 'takes ids only, and not wildcards' {
        $path = New-TestSchedule -Jobs $everyMinute
        Invoke-TestCall $path | Out-Null
        { Request-CronJob $path * } | Should -Throw "*The job '*' does not exist*"
        { Request-CronJob $path a, other } | Should -Throw "*'other' does not exist*"
        (Get-ControlFile $path requests).Count | Should -Be 0
        (Request-CronJob $path a, b).Id | Should -Be 'a', 'b'
    }

    It 'serves a request even if what is in the file cannot be used' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        Set-Content -LiteralPath (Get-TestStatePath $path 'requests/a.0123456789ab.json') -Value ''
        Set-Content -LiteralPath (Get-TestStatePath $path 'requests/a.json') -Value ''
        $result = Invoke-TestCall $path 5
        $result.Count | Should -Be 1
        $result[0].RequestedBy | Should -Be '(unknown)'
    }

    It 'warns when the scheduler does not seem to be called' {
        Mock -ModuleName ElektoCronPosh Get-CronUptime { [timespan]::FromDays(9) }
        $path = New-TestSchedule -Jobs $idle
        $warnings = $null
        Request-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        "$warnings" | Should -BeLike '*does not seem to have been called yet*'
        Invoke-TestCall $path -20 | Out-Null
        Request-CronJob $path a -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        "$warnings" | Should -BeLike '*was last called at *'
    }

    It 'waits for a job whose file is away, and is dropped if it does not come back' {
        $path = New-TestSchedule -Jobs '<Include path="jobs.xml" />' -Files @{
            'jobs.xml' = "<Schedule version=`"1`"><Jobs>$idle</Jobs></Schedule>"
        }
        $included = Join-Path (Split-Path $path) 'jobs.xml'
        $text = Get-Content -LiteralPath $included -Raw
        Invoke-TestCall $path | Out-Null
        Request-CronJob $path a | Out-Null
        Remove-Item -LiteralPath $included
        (Invoke-TestCall $path 5).Count | Should -Be 0
        Set-Content -LiteralPath $included -Value $text
        (Invoke-TestCall $path 10).Count | Should -Be 1

        Request-CronJob $path a | Out-Null
        Remove-Item -LiteralPath $included
        (Invoke-TestCall $path 62).Count | Should -Be 0
        "$(Get-TestLog $path)" | Should -BeLike '*was dropped: the job is not in the schedule*'
        (Get-ControlFile $path requests).Count | Should -Be 0
    }

    It 'with -WhatIf the scheduler shows the run, and leaves the request' {
        $path = New-TestSchedule -Jobs $idle
        Invoke-TestCall $path | Out-Null
        Request-CronJob $path a | Out-Null
        (Invoke-CronScheduler $path -Now (Get-Date).AddMinutes(5) -WhatIf).Id | Should -Be 'a'
        (Get-ControlFile $path requests).Count | Should -Be 1
    }
}

Describe 'With -WhatIf' {

    It '<Name> shows its own lines only' -ForEach @(
        @{ Name = 'Invoke-CronScheduler'; Command = 'Invoke-CronScheduler $path -WhatIf | Out-Null'; Count = 3 }
        @{ Name = 'Disable-CronJob'; Command = 'Disable-CronJob $path a -WhatIf'; Count = 1 }
        @{ Name = 'Enable-CronJob'; Command = 'Enable-CronJob $path b -WhatIf'; Count = 1 }
        @{ Name = 'Request-CronJob'; Command = 'Request-CronJob $path a -WhatIf'; Count = 1 }
        @{ Name = 'Disable-CronJob, for a job whose file is away,'; Command = 'try { Disable-CronJob $path other -WhatIf } catch { $_.Exception.Message }'; Count = 0; Says = '*It may be in a file that cannot be used now: *away.xml*' }
    ) {
        $path = New-TestSchedule -Jobs ('<Include path="away.xml" /><Job id="b" cron="0 0 1 1 *" executable="shell" /><Job id="c" cron="0 0 1 1 *" executable="shell" />' +
            '<Job id="a" cron="* * * * *" executable="shell" />')
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } {
            param($Path)
            $schedule = Import-CronSchedule $Path
            Save-CronControl $schedule 'disabled/b' 3>$null
            Save-CronControl $schedule 'requests/c.0123456789ab'
            Save-CronControl $schedule 'requests/b.0123456789ac'
        }
        # The lines of -WhatIf go straight to the console, hence another process
        $output = & (Join-Path $PSHOME ($IsWindows ? 'pwsh.exe' : 'pwsh')) -NoProfile -NonInteractive -Command "
            Import-Module '$ModuleManifestPath'; `$path = '$path'; $Command" 2>&1 | Out-String
        $lines = @($output -split "`r?`n" | Where-Object { $_ -like 'What if:*' })
        $lines | Where-Object { $_ -like '*property*' } | Should -BeNullOrEmpty
        $lines.Count | Should -Be $Count -Because $output
        if ($Says) { $output -replace '\s+', ' ' | Should -BeLike $Says }
    }

    It 'no command of the module asks about what is not its business' {
        # ForEach-Object with the name of a property obeys -WhatIf, and then returns nothing
        foreach ($file in Get-ChildItem (Join-Path $PSScriptRoot '..' 'ElektoCronPosh') -Recurse -Include *.ps1, *.psm1 -Exclude hello.ps1, on-failure.ps1) {
            $tree = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $tree.FindAll({
                    param($node)
                    $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -in 'ForEach-Object', '%' -and
                    $node.CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst]
                }, $true) | ForEach-Object { "$($file.Name):$($_.Extent.StartLineNumber) $($_.Extent.Text)" } | Should -BeNullOrEmpty
        }
    }
}

Describe 'A requested run, with a real executor' {

    It 'goes like any other: the log and the history say who asked, and a failure is told' {
        $path = New-TestSchedule -OnFailure '<OnFailure><Run executable="shell" arguments="exit 0" /></OnFailure>' -Jobs (
            New-ShellJob a 'echo hello& exit 3' 'echo hello; exit 3' 'cron="0 0 1 1 *" enabled="false"')
        Invoke-CronScheduler $path | Out-Null
        $request = Request-CronJob $path a
        $dispatch = Invoke-CronScheduler $path
        Wait-Process -Id $dispatch.ExecutorId -Timeout 60 -ErrorAction SilentlyContinue

        $run = Get-CronHistory $path a
        $run.RunId | Should -Be $request.RunId
        $run.Status, $run.Reason, $run.ExitCode, $run.Manual | Should -Be 'Failed', 'ExitCode', 3, $false
        $run.RequestedBy | Should -Be $request.RequestedBy
        $log = (Get-TestLog $path) -join "`n"
        $log | Should -BeLike "*Starting the run due *, requested by $($request.RequestedBy). The job is disabled, but this run was asked for.*"
        $log | Should -BeLike '*OUT*hello*'
        $log | Should -BeLike '*`[OnFailure`]*ended with code 0*'
    }
}
