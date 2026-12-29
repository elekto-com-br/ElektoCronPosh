BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force

    function Get-ValidationWarning([string]$Path) {
        $warnings = $null
        $valid = Test-CronSchedule $Path -WarningVariable warnings -WarningAction SilentlyContinue
        [pscustomobject]@{ Valid = $valid; Warnings = @($warnings | ForEach-Object { "$_" }) }
    }
}

Describe 'Validating the schedule' {

    It 'accepts the sample that comes with the module' {
        $example = Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'Examples' 'complete' 'schedule.xml'
        $result = Get-ValidationWarning $example
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeNullOrEmpty
        $included = Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'Examples' 'complete' 'jobs.d' 'housekeeping.xml'
        Test-CronSchedule $included -Included -WarningAction SilentlyContinue | Should -BeTrue
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'an unknown attribute'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" timout="00:01:00" />'; Message = "*Job 'a'*no attribute 'timout'*timeout*" }
        @{ Case = 'an executable that is not declared'; Jobs = '<Job id="a" cron="* * * * *" executable="nothing" />'; Message = "*Job 'a'*'nothing' is not declared*shell*" }
        @{ Case = 'a repeated id'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" /><Job id="a" cron="0 * * * *" executable="shell" />'; Message = "*Job 'a'*another job with this id*" }
        @{ Case = 'ids that only differ in case'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" /><Job id="A" cron="0 * * * *" executable="shell" />'; Message = '*another job with this id*' }
        @{ Case = 'a cron expression with seconds'; Jobs = '<Job id="a" cron="0 0 22 * * *" executable="shell" />'; Message = "*Job 'a'*expected 5 fields*found 6*seconds*" }
        @{ Case = 'a maxDelay of more than 31 days'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" maxDelay="32.00:00:00" />'; Message = "*maxDelay*at most 31 day*" }
        @{ Case = 'an invalid cron expression'; Jobs = '<Job id="a" cron="61 * * * *" executable="shell" />'; Message = "*Job 'a'*61*" }
        @{ Case = 'a timeout given as a bare number'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" timeout="5" />'; Message = "*Job 'a'*timeout=`"5`"*hh:mm:ss*" }
        @{ Case = 'a timeout of zero'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" timeout="00:00:00" />'; Message = "*greater than zero*" }
        @{ Case = 'when without a calendar'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" when="BusinessDay" />'; Message = '*needs a calendar*' }
        @{ Case = 'businessDayOfMonth without a calendar'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" businessDayOfMonth="1" />'; Message = '*needs a calendar*' }
        @{ Case = 'a calendar that is not declared'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" calendar="xx" />'; Message = "*'xx' is not declared*" }
        @{ Case = 'a businessDayOfMonth of zero'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" calendar="xx" businessDayOfMonth="0" />'; Message = '*businessDayOfMonth*' }
        @{ Case = 'addBusinessDays without a calendar'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" addBusinessDays="1" />'; Message = "*Job 'a'*addBusinessDays needs a calendar*" }
        @{ Case = 'addDays with addBusinessDays'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" addDays="1" addBusinessDays="1" />'; Message = '*both addDays and addBusinessDays*' }
        @{ Case = 'addBusinessDays after a day that may not be a business day'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" calendar="xx" when="NonBusinessDay" addBusinessDays="1" />'; Message = '*does not go with when="NonBusinessDay"*' }
        @{ Case = 'an addDays of zero'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" addDays="0" />'; Message = '*addDays="0"*1 to 31*' }
        @{ Case = 'businessDayOfMonth with a day that moves'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" calendar="xx" when="NextOrSameBusinessDay" businessDayOfMonth="1" />'; Message = '*businessDayOfMonth only goes with*' }
        @{ Case = 'a job that does not say when it runs'; Jobs = '<Job id="a" executable="shell" />'; Message = "*Job 'a'*does not say when it runs*cron*every*startingAt*" }
        @{ Case = 'cron with every'; Jobs = '<Job id="a" cron="* * * * *" every="01:30:00" startingAt="2027-01-04T09:00" executable="shell" />'; Message = "*Job 'a'*both cron and every*" }
        @{ Case = 'every without startingAt'; Jobs = '<Job id="a" every="01:30:00" executable="shell" />'; Message = "*Job 'a'*every needs a startingAt*" }
        @{ Case = 'startingAt with cron'; Jobs = '<Job id="a" cron="* * * * *" startingAt="2027-01-04T09:00" executable="shell" />'; Message = "*Job 'a'*startingAt only goes with every*" }
        @{ Case = 'an every of zero'; Jobs = '<Job id="a" every="00:00:00" startingAt="2027-01-04T09:00" executable="shell" />'; Message = '*every="00:00:00"*greater than zero*' }
        @{ Case = 'an every with seconds'; Jobs = '<Job id="a" every="00:01:30" startingAt="2027-01-04T09:00" executable="shell" />'; Message = '*every="00:01:30"*whole minutes*' }
        @{ Case = 'an every given as a bare number'; Jobs = '<Job id="a" every="90" startingAt="2027-01-04T09:00" executable="shell" />'; Message = '*every="90"*hh:mm:ss*' }
        @{ Case = 'an every of more than 366 days'; Jobs = '<Job id="a" every="367.00:00:00" startingAt="2027-01-04T09:00" executable="shell" />'; Message = '*every="367.00:00:00"*at most 366 day*' }
        @{ Case = 'a startingAt that does not exist'; Jobs = '<Job id="a" every="01:30:00" startingAt="2027-02-30T09:00" executable="shell" />'; Message = '*startingAt="2027-02-30T09:00"*no such date*' }
        @{ Case = 'a startingAt with a time zone'; Jobs = '<Job id="a" every="01:30:00" startingAt="2027-01-04T09:00Z" executable="shell" />'; Message = '*startingAt="2027-01-04T09:00Z"*yyyy-MM-ddTHH:mm*without a time zone*' }
        @{ Case = 'a startingAt without the time'; Jobs = '<Job id="a" every="01:30:00" startingAt="2027-01-04" executable="shell" />'; Message = '*startingAt="2027-01-04"*yyyy-MM-ddTHH:mm*' }
        @{ Case = 'addDays with an every that is not in whole days'; Jobs = '<Job id="a" every="1.12:00:00" startingAt="2027-01-04T09:00" addDays="1" executable="shell" />'; Message = "*Job 'a'*addDays takes the run to another day*whole days*" }
        @{ Case = 'an unknown when'; Jobs = '<Job id="a" cron="* * * * *" executable="shell" calendar="xx" when="Holiday" />'; Message = '*when*' }
    ) {
        $result = Get-ValidationWarning (New-TestSchedule -Jobs $Jobs)
        $result.Valid | Should -BeFalse
        ($result.Warnings -join "`n") | Should -BeLike $Message
    }

    It 'refuses businessDayOfMonth with a when other than BusinessDay' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" />' -Jobs '<Job id="a" cron="0 8 * * *" executable="shell" calendar="br" when="NonBusinessDay" businessDayOfMonth="1" />'
        (Get-ValidationWarning $path).Warnings | Should -BeLike '*only goes with*'
    }

    It 'reports all the problems at once, in the order of the file' {
        $path = New-TestSchedule -Settings '<Settings retention="1" />' -Jobs @'
<Job id="a" cron="61 25 * * *" executable="shell" />
<Job id="b" cron="* * * * *" executable="shell" when="BusinessDay" />
<Job id="c" cron="* * * * *" executable="nothing" timeout="30" />
'@
        $warnings = (Get-ValidationWarning $path).Warnings
        $warnings.Count | Should -Be 5
        $warnings[0] | Should -BeLike "line 3: Settings:*'retention'*"
        $warnings[1] | Should -BeLike "line 8: Job 'a':*minute*61*hour*25*"
        $warnings[2] | Should -BeLike "line 9: Job 'b':*needs a calendar*"
        $warnings[3] | Should -BeLike "line 10: Job 'c': timeout=*"
        $warnings[4] | Should -BeLike "line 10: Job 'c':*'nothing'*"
    }

    It 'says only once what is wrong with an interval: <Attributes>' -ForEach @(
        @{ Attributes = 'every="90" startingAt="2027-01-04T09:00"' }
        @{ Attributes = 'every="01:30:00" startingAt="tomorrow"' }
        @{ Attributes = 'every="00:00:30" startingAt="2027-01-04T09:00" addDays="1"' }
        @{ Attributes = 'startingAt="2027-01-04T09:00"' }
    ) {
        (Get-ValidationWarning (New-TestSchedule -Jobs "<Job id=`"a`" $Attributes executable=`"shell`" />")).Warnings.Count | Should -Be 1
    }

    It 'refuses a day that moves with an every that is not in whole days' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" />' -Jobs '<Job id="a" every="07:45:00" startingAt="2027-01-04T09:00" executable="shell" calendar="br" when="NextOrSameBusinessDay" />'
        (Get-ValidationWarning $path).Warnings | Should -BeLike '*when="NextOrSameBusinessDay" takes the run to another day*whole days*'
    }

    It 'refuses an OnFailure that <Case>' -ForEach @(
        @{ Case = 'does nothing'; Xml = '<OnFailure />'; Message = '*OnFailure: it needs a Run*' }
        @{ Case = 'runs an executable that is not declared'; Xml = '<OnFailure><Run executable="nothing" /></OnFailure>'; Message = "*'nothing' of Run is not declared*" }
        @{ Case = 'has an unknown reason'; Xml = '<OnFailure reasons="Timeout Boredom"><Mail /></OnFailure>'; Message = '*reasons=*expected one or more of ExitCode, Timeout*' }
    ) {
        (Get-ValidationWarning (New-TestSchedule -OnFailure $Xml)).Warnings | Should -BeLike $Message
    }

    It 'warns, without invalidating, about a job that never runs and about a schedule without jobs' {
        $result = Get-ValidationWarning (New-TestSchedule -Jobs '<Job id="a" cron="0 22 31 2 *" executable="shell" /><Job id="b" cron="0 22 29 2 *" executable="shell" />')
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeLike "Job 'a': it never runs*"

        $result = Get-ValidationWarning (New-TestSchedule)
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeLike '*has no jobs*'
    }

    It 'refuses malformed XML' {
        $path = New-TestSchedule
        Set-Content $path '<Schedule><Executables>' -Encoding utf8
        (Get-ValidationWarning $path).Warnings | Should -BeLike '*Malformed XML*'
    }

    It 'refuses another root element' {
        $path = New-TestSchedule
        Set-Content $path '<Crontab />' -Encoding utf8
        (Get-ValidationWarning $path).Warnings | Should -BeLike "*'Crontab'*"
    }

    It 'refuses the root element in a namespace' {
        $path = New-TestSchedule
        Set-Content $path '<Schedule xmlns="urn:other"><Executables /></Schedule>' -Encoding utf8
        (Get-ValidationWarning $path).Warnings -join "`n" | Should -BeLike "*urn:other*"
    }

    It 'accepts attributes from another namespace, to mark elements for transformations' {
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" xmlns:x="urn:test" x:environment="prod" />'
        Test-CronSchedule $path | Should -BeTrue
    }

    It 'warns, without invalidating, about an executable that does not exist on this machine' {
        $path = New-TestSchedule -Executables '<Executable name="cli" path="no/such/cli.exe" />' `
            -Jobs '<Job id="a" cron="* * * * *" executable="cli" /><Job id="b" cron="* * * * *" executable="cli" />'
        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeTrue
        $result.Warnings.Count | Should -Be 1     # and not once per job
        $result.Warnings | Should -BeLike "*cli.exe*does not exist*"
    }

    It 'warns, without invalidating, about a job with both the day of month and the day of week' {
        $path = New-TestSchedule -Jobs @'
<Job id="first-monday" cron="0 9 1-7 * MON" executable="shell" />
<Job id="odd-mondays" cron="0 9 */2 * MON" executable="shell" />
<Job id="february" cron="0 9 31 2 MON" executable="shell" />
'@
        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeTrue
        $result.Warnings.Count | Should -Be 2
        $result.Warnings[0] | Should -BeLike "Job 'first-monday': '0 9 1-7 * MON'*match either of them*MON#1*"
        $result.Warnings[1] | Should -BeLike "Job 'february': *match either of them*"     # and not that it never runs
    }

    It 'warns, without invalidating, about a step that does not come out even: <Cron>' -ForEach @(
        @{ Cron = '*/45 * * * *'; Message = "Job 'a': minute field '`*/45': it starts over at minute 0 of every hour, even if 45 minutes have not passed.*every=`"00:45:00`"*" }
        @{ Cron = '0 */7 * * *'; Message = "Job 'a': hour field '`*/7': it starts over at midnight, even if 7 hours have not passed.*every=`"07:00:00`"*" }
        @{ Cron = '0 2 */3 * *'; Message = "Job 'a': day of month field '`*/3': it starts over on the 1st of every month, even if 3 days have not passed.*every=`"3.00:00:00`"*" }
    ) {
        $result = Get-ValidationWarning (New-TestSchedule -Jobs "<Job id=`"a`" cron=`"$Cron`" executable=`"shell`" />")
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeLike $Message
    }

    It 'does not warn about a step that comes out even, or that no interval would replace: <_>' -ForEach '*/15 * * * *', '0 */8 * * *',
    '0 0 */1 * *', '*/7 9-17 * * *', '0 */7 * * 1-5', '0 9 */2 * MON', '5/20 * * * *', '@hourly' {
        (Get-ValidationWarning (New-TestSchedule -Jobs "<Job id=`"a`" cron=`"$_`" executable=`"shell`" />")).Warnings | Should -BeNullOrEmpty
    }

    It 'warns once, with the jobs, about a missing directory and a maxDelay shorter than the usual interval' {
        $path = New-TestSchedule -Jobs @'
<Job id="a" cron="* * * * *" executable="shell" workingDirectory="no-such-folder" />
<Job id="b" cron="* * * * *" executable="shell" workingDirectory="no-such-folder" maxDelay="00:02:00" />
<Job id="c" cron="* * * * *" executable="shell" maxDelay="00:05:00" />
'@
        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeTrue
        $result.Warnings.Count | Should -Be 2
        $result.Warnings[0] | Should -BeLike '*no-such-folder*does not exist. Used by: a, b.'
        $result.Warnings[1] | Should -BeLike '*maxDelay under 5 minutes*Jobs: b.'
    }

    It 'warns, without invalidating, about a calendar that is running out' {
        $end = (Get-Date).AddDays(60).ToString('yyyy-MM-dd')
        $path = New-TestSchedule -Calendars '<Calendar name="br" holidays="br.txt" />' -Files @{ 'br.txt' = "2026-01-01`n$end" } `
            -Jobs '<Job id="a" cron="0 8 * * *" executable="shell" calendar="br" />'
        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeLike "*'br' only goes up to $end*Used by: a*"
        Test-CronSchedule $path -CalendarWarningDays 30 -WarningVariable warnings | Should -BeTrue
        @($warnings).Count | Should -Be 0
    }
}

Describe 'Interpreting the schedule' {

    BeforeAll {
        $env:ELEKTOCRON_TEST_ROOT = Join-Path $TestDrive 'expanded'
        $script:path = New-TestSchedule -Settings '<Settings logDirectory="%ELEKTOCRON_TEST_ROOT%/job-logs" historyRuns="10" />' `
            -Defaults '<Defaults timeout="00:30:00" retries="2" retryInterval="00:00:10" maxDelay="02:00:00" successExitCodes="0 1" />' `
            -Executables @"
$ShellExecutable
<Executable name="local" path="bin/tool.exe" workingDirectory="work" successExitCodes="0 2" />
<Executable name="pwsh" path="pwsh" arguments="-NoProfile -File" />
"@ -Jobs @'
<Job id="inherits" cron="* * * * *" executable="shell" arguments="echo hi" />
<Job id="overrides" cron="* * * * *" executable="shell" timeout="00:01:00" retries="0" maxDelay="1.00:00:00" allowOverlap="true" successExitCodes="5" workingDirectory="other" />
<Job id="local" cron="* * * * *" executable="local" />
<Job id="pwsh" cron="* * * * *" executable="pwsh" arguments='script.ps1 -Name "with space"' enabled="false" />
'@
        $script:schedule = InModuleScope ElektoCronPosh -Parameters @{ Path = $path } { Import-CronSchedule $Path }
        $script:jobs = @{}
        foreach ($job in $schedule.Jobs) { $jobs[$job.Id] = $job }
        $script:directory = Split-Path $path
    }

    AfterAll {
        $env:ELEKTOCRON_TEST_ROOT = $null
    }

    It 'expands environment variables and resolves paths relative to the file' {
        $schedule.LogDirectory | Should -Be ([IO.Path]::GetFullPath("$env:ELEKTOCRON_TEST_ROOT/job-logs"))
        $schedule.StateDirectory | Should -Be (Join-Path $directory 'state')
        $jobs.inherits.Executable.Path | Should -Be $ShellPath
        $jobs.local.Executable.Path | Should -Be (Join-Path $directory 'bin' 'tool.exe')
    }

    It 'looks up in the PATH an executable given by name only' {
        $jobs.pwsh.Executable.IsBareName | Should -BeTrue
        $jobs.pwsh.Executable.Path | Should -Be 'pwsh'
    }

    It 'reads the general settings' {
        $schedule.HistoryRuns | Should -Be 10
        $schedule.LogRetentionDays | Should -Be 0
        $schedule.Name | Should -Be 'test'
    }

    It 'applies Defaults' {
        $jobs.inherits.Timeout | Should -Be ([timespan]'00:30:00')
        $jobs.inherits.Retries | Should -Be 2
        $jobs.inherits.RetryInterval | Should -Be ([timespan]'00:00:10')
        $jobs.inherits.MaxDelay | Should -Be ([timespan]'02:00:00')
        $jobs.inherits.AllowOverlap | Should -BeFalse
        $jobs.inherits.SuccessExitCodes | Should -Be @(0, 1)
        $jobs.inherits.WorkingDirectory | Should -Be $directory
        $jobs.inherits.Enabled | Should -BeTrue
    }

    It 'lets the job override the defaults' {
        $jobs.overrides.Timeout | Should -Be ([timespan]'00:01:00')
        $jobs.overrides.Retries | Should -Be 0
        $jobs.overrides.MaxDelay | Should -Be ([timespan]'1.00:00:00')
        $jobs.overrides.AllowOverlap | Should -BeTrue
        $jobs.overrides.SuccessExitCodes | Should -Be @(5)
        $jobs.overrides.WorkingDirectory | Should -Be (Join-Path $directory 'other')
        $jobs.pwsh.Enabled | Should -BeFalse
    }

    It 'uses the working directory and the success codes of the executable' {
        $jobs.local.WorkingDirectory | Should -Be (Join-Path $directory 'work')
        $jobs.local.SuccessExitCodes | Should -Be @(0, 2)
    }

    It 'joins the fixed arguments of the executable with those of the job' {
        $jobs.inherits.AllArguments | Should -Be ($IsWindows ? '/d /c echo hi' : '-c echo hi')
        $jobs.pwsh.AllArguments | Should -Be '-NoProfile -File script.ps1 -Name "with space"'
        $jobs.local.AllArguments | Should -Be ''
    }

    It 'uses BusinessDay when there is a calendar and no when' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" />' -Jobs '<Job id="a" cron="0 8 * * *" executable="shell" calendar="br" />'
        $job = (Get-CronJob $path)[0]
        $job.When | Should -Be 'BusinessDay'
        $job.Condition | Should -Be 'BusinessDay(br)'
    }

    It 'says in the condition how the day moves' {
        $path = New-TestSchedule -Calendars '<Calendar name="br" />' -Jobs @'
<Job id="a" cron="0 8 * * FRIL" executable="shell" calendar="br" when="PreviousOrSameBusinessDay" addDays="1" />
<Job id="b" cron="0 8 * * *" executable="shell" calendar="br" businessDayOfMonth="-1" addBusinessDays="-2" />
<Job id="c" cron="0 8 * * FRIL" executable="shell" addDays="2" />
'@
        (Get-CronJob $path).Condition | Should -Be @('PreviousOrSameBusinessDay(br) +1 day', 'BusinessDayOfMonth=-1(br) -2 business days', '+2 days')
    }
}

Describe 'New-CronSchedule' {

    It 'writes a valid schedule, with its scripts, that needs no other module' {
        $directory = Join-Path $TestDrive 'new [1]' 'jobs'
        $file = New-CronSchedule $directory
        $file.FullName | Should -Be (Join-Path $directory 'schedule.xml')
        $result = Get-ValidationWarning $file.FullName
        $result.Valid | Should -BeTrue
        $result.Warnings | Should -BeNullOrEmpty
        $jobs = Get-CronJob $file.FullName
        $jobs.Count | Should -BeGreaterThan 2
        $jobs.Condition | Where-Object { $_ } | Should -BeNullOrEmpty
        foreach ($job in $jobs) { [IO.File]::Exists((Join-Path $directory ($job.Arguments -split ' ')[0])) | Should -BeTrue }
    }

    It 'writes nothing if one of the files is already there, or with -WhatIf' {
        $directory = Join-Path $TestDrive 'taken'
        New-CronSchedule $directory -WhatIf
        Test-Path $directory | Should -BeFalse
        New-Item -ItemType Directory $directory | Out-Null
        Set-Content (Join-Path $directory 'schedule.xml') 'mine'
        { New-CronSchedule $directory } | Should -Throw -ExpectedMessage '*Nothing was written*schedule.xml*'
        @(Get-ChildItem $directory -Recurse).Count | Should -Be 1
        Get-Content (Join-Path $directory 'schedule.xml') | Should -Be 'mine'
    }
}

Describe 'Convert-CronSchedule' {

    BeforeAll {
        $script:examples = Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'Examples' 'complete'
        $script:target = Join-Path $TestDrive 'converted'
        New-Item -ItemType Directory $target -Force | Out-Null
    }

    It 'generates the schedule of the environment with the parameters of the transformation' {
        $destination = Join-Path $target 'staging.xml'
        $file = Convert-CronSchedule (Join-Path $examples 'schedule.xml') (Join-Path $examples 'environment.xslt') $destination `
            -Parameter @{ environment = 'staging'; logs = '/srv/elektocron/logs' }
        $file.FullName | Should -Be $destination

        [xml]$xml = Get-Content $destination -Raw
        $xml.Schedule.Settings.logDirectory | Should -Be '/srv/elektocron/logs'
        $xml.Schedule.Jobs.Job.id | Should -Not -Contain 'heartbeat'                       # env:only="dev"
        ($xml.Schedule.Jobs.Job | Where-Object id -EQ 'maintenance').enabled | Should -Be 'false'
        (Get-Content $destination -Raw) | Should -Not -BeLike '*env:only*'
    }

    It 'does not write the destination if the result is invalid' {
        $xslt = Join-Path $target 'breaks.xslt'
        Set-Content $xslt -Encoding utf8 -Value @'
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:template match="@* | node()"><xsl:copy><xsl:apply-templates select="@* | node()" /></xsl:copy></xsl:template>
  <xsl:template match="Job/@cron"><xsl:attribute name="cron">99 * * * *</xsl:attribute></xsl:template>
</xsl:stylesheet>
'@
        $destination = Join-Path $target 'invalid.xml'
        { Convert-CronSchedule (Join-Path $examples 'schedule.xml') $xslt $destination } | Should -Throw -ExpectedMessage '*99*'
        Test-Path $destination | Should -BeFalse
        @(Get-ChildItem $target -Filter '*.tmp.xml' -Force).Count | Should -Be 0
    }

    Context 'with included files' {

        BeforeAll {
            $script:identity = Join-Path $target 'identity.xslt'
            Set-Content $identity -Encoding utf8 -Value @'
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:template match="@* | node()"><xsl:copy><xsl:apply-templates select="@* | node()" /></xsl:copy></xsl:template>
</xsl:stylesheet>
'@
        }

        It 'leaves an Include as it is, without looking for the file' {
            $source = New-TestSchedule -Jobs '<Include path="jobs.d/*.xml" /><Include path="missing.xml" />'
            $destination = Join-Path $target 'with-include.xml'
            Convert-CronSchedule $source $identity $destination | Should -Not -BeNullOrEmpty
            ([xml](Get-Content $destination -Raw)).Schedule.Jobs.Include.path | Should -Be @('jobs.d/*.xml', 'missing.xml')
        }

        It 'transforms an included file that depends on the main one' {
            $source = New-TestSchedule -Executables '' -Jobs '<Job id="a" cron="* * * * *" executable="from-main" calendar="br" />'
            $destination = Join-Path $target 'included.xml'
            { Convert-CronSchedule $source $identity $destination } | Should -Throw -ExpectedMessage "*'from-main'*"
            Convert-CronSchedule $source $identity $destination -Included | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'Included files' {

    BeforeAll {
        function Get-TestJob([string]$Path) {
            $jobs = @{}
            foreach ($job in Get-CronJob $Path -WarningAction SilentlyContinue) { $jobs[$job.Id] = $job }
            $jobs
        }
    }

    It 'inherits the executables and the defaults of the main file' {
        $path = New-TestSchedule -Defaults '<Defaults retries="3" timeout="00:05:00" />' -Executables @"
$ShellExecutable
<Executable name="tool" path="bin/tool.exe" />
"@ -Jobs '<Include path="backup/backup.xml" /><Job id="main" cron="0 1 * * *" executable="tool" />' -Files @{
            'backup/backup.xml' = '<Schedule><Jobs><Job id="sub" cron="0 2 * * *" executable="tool" timeout="00:01:00" /></Jobs></Schedule>'
        }
        Test-CronSchedule $path -WarningAction SilentlyContinue | Should -BeTrue
        $jobs = Get-TestJob $path
        $directory = Split-Path $path
        $jobs.sub.Executable.Path | Should -Be (Join-Path $directory 'bin' 'tool.exe')   # written in the main file
        $jobs.sub.WorkingDirectory | Should -Be (Join-Path $directory 'backup')
        $jobs.sub.Retries | Should -Be 3
        $jobs.sub.Timeout | Should -Be ([timespan]'00:01:00')
        $jobs.sub.File | Should -Be (Join-Path $directory 'backup' 'backup.xml')
        $jobs.main.WorkingDirectory | Should -Be $directory
    }

    It 'replaces an executable only for its own jobs, as a whole' {
        $path = New-TestSchedule -Executables '<Executable name="tool" path="bin/tool.exe" arguments="--main" successExitCodes="0 7" />' `
            -Jobs '<Include path="a/a.xml" /><Include path="b/b.xml" /><Job id="main" cron="0 1 * * *" executable="tool" />' -Files @{
            'a/a.xml' = '<Schedule><Executables><Executable name="tool" path="own.exe" /><Executable name="extra" path="extra.exe" /></Executables><Jobs><Job id="a" cron="0 2 * * *" executable="tool" /></Jobs></Schedule>'
            'b/b.xml' = '<Schedule><Jobs><Job id="b" cron="0 2 * * *" executable="tool" /></Jobs></Schedule>'
        }
        $jobs = Get-TestJob $path
        $jobs.a.Executable.Path | Should -Be 'own.exe'
        $jobs.a.AllArguments | Should -Be ''
        $jobs.a.SuccessExitCodes | Should -Be @(0)
        $jobs.b.AllArguments | Should -Be '--main'
        $jobs.main.SuccessExitCodes | Should -Be @(0, 7)
    }

    It 'uses the calendars of the main file' {
        $path = New-TestSchedule -Calendars '<Calendar name="week" />' -Jobs '<Include path="sub.xml" />' -Files @{
            'sub.xml' = '<Schedule><Jobs><Job id="sub" cron="0 2 * * *" executable="shell" calendar="week" /></Jobs></Schedule>'
        }
        (Get-TestJob $path).sub.Condition | Should -Be 'BusinessDay(week)'
    }

    It 'refuses <Element> in an included file' -ForEach @(
        @{ Element = 'Settings'; Xml = '<Schedule><Settings /><Jobs /></Schedule>' }
        @{ Element = 'Defaults'; Xml = '<Schedule><Defaults /><Jobs /></Schedule>' }
        @{ Element = 'OnFailure'; Xml = '<Schedule><OnFailure><Mail /></OnFailure><Jobs /></Schedule>' }
        @{ Element = 'Calendars'; Xml = '<Schedule><Calendars /><Jobs /></Schedule>' }
        @{ Element = 'Include'; Xml = '<Schedule><Jobs><Include path="other.xml" /></Jobs></Schedule>' }
    ) {
        $path = New-TestSchedule -Jobs '<Include path="sub.xml" />' -Files @{ 'sub.xml' = $Xml }
        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeFalse
        $result.Warnings | Should -BeLike "*sub.xml: line 1: $Element*"
    }

    It 'leaves out only the jobs of a file that is <Case>' -ForEach @(
        @{ Case = 'missing'; Xml = $null; Message = '*does not exist*' }
        @{ Case = 'malformed'; Xml = '<Schedule><Jobs>'; Message = '*Malformed XML*' }
        @{ Case = 'invalid'; Xml = '<Schedule><Jobs><Job id="x" cron="61 * * * *" executable="shell" /><Job id="y" cron="* * * * *" executable="shell" /></Jobs></Schedule>'; Message = "*Job 'x'*61*" }
        @{ Case = 'repeating an id of another'; Xml = '<Schedule><Jobs><Job id="MAIN" cron="* * * * *" executable="shell" /></Jobs></Schedule>'; Message = "*'MAIN'*already has a job with this id*" }
    ) {
        $files = @{ 'good.xml' = '<Schedule><Jobs><Job id="good" cron="* * * * *" executable="shell" /></Jobs></Schedule>' }
        if ($Xml) { $files['sub.xml'] = $Xml }
        $path = New-TestSchedule -Jobs '<Include path="sub.xml" /><Include path="good.xml" /><Job id="main" cron="* * * * *" executable="shell" />' -Files $files

        $result = Get-ValidationWarning $path
        $result.Valid | Should -BeFalse
        $result.Warnings | Should -BeLike $Message
        (Get-TestJob $path).Keys | Sort-Object | Should -Be @('good', 'main')
    }

    It 'takes wildcards, leaves out files that start with a dot, and reads each file once' {
        $sub = { param($id) "<Schedule><Jobs><Job id=`"$id`" cron=`"* * * * *`" executable=`"shell`" /></Jobs></Schedule>" }
        $path = New-TestSchedule -Jobs '<Include path="jobs.d/*.xml" /><Include path="jobs.d/b.xml" />' -Files @{
            'jobs.d/a.xml' = & $sub a; 'jobs.d/b.xml' = & $sub b; 'jobs.d/.tmp.xml' = & $sub a; 'jobs.d/c.txt' = 'no'
        }
        Test-CronSchedule $path | Should -BeTrue
        (Get-CronJob $path).Id | Should -Be @('a', 'b')
    }

    It 'validates an included file alone, and says what it leaves to the main file' {
        $path = New-TestSchedule -Executables '' -Jobs @'
<Job id="a" cron="* * * * *" executable="tool" timeout="00:01:00" />
<Job id="b" cron="* * * * *" executable="tool" timeout="00:01:00" retries="0" calendar="br" />
'@
        Test-CronSchedule $path -WarningAction SilentlyContinue | Should -BeFalse
        $warnings = $null
        Test-CronSchedule $path -Included -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeTrue
        $text = $warnings -join "`n"
        @($warnings -like "*The executable 'tool'*main file has to declare it*Used by: all the jobs.").Count | Should -Be 1
        $text | Should -BeLike "*The calendar 'br'*Used by: b.*"
        $text | Should -BeLike '*Left to the Defaults of the main file by a: retries.*'
        $text | Should -BeLike '*by all the jobs: allowOverlap, maxDelay, retryInterval, successExitCodes.*'
        $text | Should -Not -BeLike '*timeout*'
    }
}
