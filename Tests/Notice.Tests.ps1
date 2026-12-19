BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    # Writes what it gets to the log, where the tests look for it
    $script:run = '<Run executable="shell" arguments="{0}" />' -f [Security.SecurityElement]::Escape($(if ($IsWindows) {
                'echo NOTICE %ELEKTOCRON_REASON%^|%ELEKTOCRON_JOB_ID%^|%ELEKTOCRON_SCHEDULED_TIME%^|%ELEKTOCRON_EXIT_CODE%^|%ELEKTOCRON_FAILURES%^|%ELEKTOCRON_LOG%'
            }
            else {
                '"echo \"NOTICE $ELEKTOCRON_REASON|$ELEKTOCRON_JOB_ID|$ELEKTOCRON_SCHEDULED_TIME|$ELEKTOCRON_EXIT_CODE|$ELEKTOCRON_FAILURES|$ELEKTOCRON_LOG\""'
            }))

    function Get-TestNotice([string]$Path) {
        @(Get-TestLog $Path | Where-Object { $_ -match ' OUT .*> NOTICE (.*)' } | ForEach-Object { $_ -replace '.*> NOTICE ', '' })
    }
    function Invoke-TestRun([string]$Path, [string]$Id, [string]$At = '2026-10-06 10:00') {
        Invoke-CronJob $Path $Id -ScheduledTime $At -RunId ([guid]::NewGuid().ToString('n')) | Out-Null
    }
}

Describe 'OnFailure' {

    It 'runs the program with the failure in the environment' {
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        Invoke-TestRun $path failing
        Get-TestNotice $path | Should -BeLike "ExitCode|failing|2026-10-06T10:00:00|3|1|*test-*.log"
    }

    It 'tells a timeout, and a program that does not exist' {
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Executables "$ShellExecutable <Executable name=`"gone`" path=`"no/such/program`" />" `
            -Jobs ((New-ShellJob -Id slow -Windows (Get-SleepCommand 20) -Unix (Get-SleepCommand 20) -Attributes 'timeout="00:00:01"') + '<Job id="gone" cron="* * * * *" executable="gone" />')
        Invoke-TestRun $path slow
        Invoke-TestRun $path gone
        $notices = Get-TestNotice $path
        $notices[0] | Should -BeLike 'Timeout|slow|*'
        $notices[1] | Should -BeLike 'NotStarted|gone|*'
    }

    It 'stays quiet when the job succeeds, and when somebody runs it by hand' {
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Jobs ((New-ShellJob -Id good -Windows 'exit 0' -Unix 'exit 0') + (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3'))
        Invoke-TestRun $path good
        Invoke-CronJob $path failing | Out-Null
        (Get-TestNotice $path).Count | Should -Be 0
    }

    It 'only tells the reasons asked for' {
        $path = New-TestSchedule -OnFailure "<OnFailure reasons=`"Timeout Missed`">$run</OnFailure>" -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        Invoke-TestRun $path failing
        (Get-TestNotice $path).Count | Should -Be 0
    }

    It 'does not repeat itself within repeatInterval, unless the job succeeds in between' {
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" `
            -Jobs (New-ShellJob -Id moody -Windows 'if exist good (exit 0) else (exit 3)' -Unix '[ -e good ]')
        $good = Join-Path (Split-Path $path) 'good'
        1..3 | ForEach-Object { Invoke-TestRun $path moody }
        (Get-TestNotice $path).Count | Should -Be 1

        Set-Content $good 'x'
        Invoke-TestRun $path moody
        Remove-Item -LiteralPath $good
        Invoke-TestRun $path moody
        (Get-TestNotice $path).Count | Should -Be 2
    }

    It 'repeats itself after repeatInterval, and says how many it held back' {
        $path = New-TestSchedule -OnFailure '<OnFailure repeatInterval="01:00:00"><Mail to="ops@example.com" /></OnFailure>'
        InModuleScope ElektoCronPosh -Parameters @{ Path = $path } {
            param($Path)
            $schedule = Import-CronSchedule $Path
            $notice = { , @(@{ JobId = 'a'; Reason = 'ExitCode'; Key = 'a/ExitCode'; Message = 'x' }) }
            @(Select-CronNotice $schedule (& $notice) -Now '2026-10-06 10:00').Count | Should -Be 1
            @(Select-CronNotice $schedule (& $notice) -Now '2026-10-06 10:30').Count | Should -Be 0
            @(Select-CronNotice $schedule (& $notice) -Now '2026-10-06 10:59').Count | Should -Be 0
            @(Select-CronNotice $schedule (& $notice) -Now '2026-10-06 11:00')[0].HeldBack | Should -Be 2
        }
    }

    It 'takes another exit code for another failure' {
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        Invoke-TestRun $path failing
        (Get-Content $path -Raw).Replace('exit 3', 'exit 1') | Set-Content $path -Encoding utf8
        Invoke-TestRun $path failing
        Invoke-TestRun $path failing
        $notices = @(Get-TestNotice $path)
        $notices.Count | Should -Be 2
        $notices[1] | Should -BeLike 'ExitCode|failing|*|1|2|*'
    }

    It 'with a repeatInterval of zero, tells every failure, with how many there were in a row' {
        $path = New-TestSchedule -OnFailure "<OnFailure repeatInterval=`"00:00:00`">$run</OnFailure>" -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        $failing = Get-Content $path -Raw
        Invoke-TestRun $path failing
        Invoke-TestRun $path failing
        Invoke-CronJob $path failing | Out-Null     # by hand: neither tells nor counts
        Invoke-TestRun $path failing
        $failing.Replace('exit 3', 'exit 0') | Set-Content $path -Encoding utf8
        Invoke-TestRun $path failing
        $failing | Set-Content $path -Encoding utf8
        Invoke-TestRun $path failing
        Get-TestNotice $path | ForEach-Object { ($_ -split '\|')[4] } | Should -Be @('1', '2', '3', '1')
    }

    It 'tries again at the next failure when the program fails' {
        $path = New-TestSchedule -OnFailure ('<OnFailure>{0}</OnFailure>' -f ((New-ShellJob -Id x -Windows 'exit 1' -Unix 'exit 1') -replace '<Job id="x" cron="[^"]*"', '<Run')) `
            -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
        1..2 | ForEach-Object { Invoke-TestRun $path failing }
        @((Get-TestLog $path) -like '*ERROR*`[OnFailure`] Attempt 1 ended with code 1*').Count | Should -Be 2
    }

    It 'the scheduler groups what it finds in one call' {
        Mock -ModuleName ElektoCronPosh Start-CronJobProcess { 2147483000 }
        # The process that notifies, in this one
        Mock -ModuleName ElektoCronPosh Start-CronPwsh { InModuleScope ElektoCronPosh ([scriptblock]::Create($Command)) }
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Jobs @'
<Job id="one" cron="0 10 * * *" executable="shell" />
<Job id="two" cron="5 10 * * *" executable="shell" />
'@
        Invoke-CronScheduler $path -Now '2026-10-06 09:00' | Out-Null
        Add-TestRunRecord $path one | Out-Null
        Invoke-CronScheduler $path -Now '2026-10-06 12:00' | Out-Null
        $notices = Get-TestNotice $path
        $notices.Count | Should -Be 2
        $notices -like 'Missed|one two|*' | Should -Not -BeNullOrEmpty
        $notices -like 'Interrupted|one|2026-10-06T10:00:00|*' | Should -Not -BeNullOrEmpty
    }

    It 'tells of an included file only after it has been away for as long as the jobs can wait' {
        Mock -ModuleName ElektoCronPosh Start-CronPwsh { InModuleScope ElektoCronPosh ([scriptblock]::Create($Command)) }
        $path = New-TestSchedule -OnFailure "<OnFailure>$run</OnFailure>" -Jobs '<Include path="gone.xml" />'
        Invoke-CronScheduler $path -Now '2026-10-06 10:00' | Out-Null
        Invoke-CronScheduler $path -Now '2026-10-06 10:10' | Out-Null
        (Get-TestNotice $path).Count | Should -Be 0
        Invoke-CronScheduler $path -Now '2026-10-06 10:15' | Out-Null
        Invoke-CronScheduler $path -Now '2026-10-06 10:20' | Out-Null
        Get-TestNotice $path | Should -BeLike 'Include|*'
    }

    Context 'Mail' {

        BeforeAll {
            # Stands for ElektoMailPosh, which does not need to be installed for the tests
            InModuleScope ElektoCronPosh { function script:Send-Mail { [CmdletBinding()] param($Subject, $Body, $To, $Account) } }
            Mock -ModuleName ElektoCronPosh Import-CronCompanion { }
        }

        AfterAll {
            InModuleScope ElektoCronPosh { Remove-Item function:Send-Mail }
        }

        It 'sends the failure, with where to look' {
            Mock -ModuleName ElektoCronPosh Send-Mail { }
            $path = New-TestSchedule -OnFailure '<OnFailure><Mail to="ops@example.com" account="alerts" /></OnFailure>' -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
            Invoke-TestRun $path failing
            Should -Invoke -ModuleName ElektoCronPosh Send-Mail -Times 1 -Exactly -ParameterFilter {
                $To -eq 'ops@example.com' -and $Account -eq 'alerts' -and
                $Subject -eq "[ElektoCron] $([Environment]::MachineName), test: failing (ExitCode)" -and
                $Body -like "Job failing: The program ended with code 3. It was due 2026-10-06 10:00.*Schedule: $path*Log: *"
            }
            (Get-TestLog $path) -join "`n" | Should -BeLike '*`[OnFailure`] Email sent: failing (ExitCode)*'
        }

        It 'logs the email that could not be sent, and tries again at the next failure' {
            Mock -ModuleName ElektoCronPosh Send-Mail { throw 'no route to host' }
            $path = New-TestSchedule -OnFailure '<OnFailure><Mail /></OnFailure>' -Jobs (New-ShellJob -Id failing -Windows 'exit 3' -Unix 'exit 3')
            1..2 | ForEach-Object { Invoke-TestRun $path failing }
            @((Get-TestLog $path) -like '*ERROR*was not sent: no route to host*').Count | Should -Be 2
        }
    }
}
