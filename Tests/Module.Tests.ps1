BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $ModuleManifestPath -Force
}

Describe 'Manifest' {

    It 'is valid' {
        { Test-ModuleManifest $ModuleManifestPath -ErrorAction Stop } | Should -Not -Throw
    }

    It 'exports exactly the public functions' {
        $public = (Get-ChildItem (Join-Path $PSScriptRoot '..' 'ElektoCronPosh' 'Public') -Filter '*.ps1').BaseName | Sort-Object
        $manifest = Import-PowerShellDataFile $ModuleManifestPath
        ($manifest.FunctionsToExport | Sort-Object) | Should -Be $public
        ((Get-Command -Module ElektoCronPosh).Name | Sort-Object) | Should -Be $public
    }
}

Describe 'Help of <_>' -ForEach @(
    'Invoke-CronScheduler', 'Invoke-CronJob', 'Get-CronJob', 'Get-CronOccurrence', 'Get-CronHistory', 'Get-CronStatus',
    'Test-CronSchedule', 'Test-CronBusinessDay', 'Convert-CronSchedule', 'Register-CronSchedulerTask',
    'Disable-CronJob', 'Enable-CronJob', 'Request-CronJob', 'New-CronSchedule'
) {

    BeforeAll {
        $script:help = Get-Help $_ -Full
    }

    It 'has a synopsis, a description and an example' {
        $help.Synopsis | Should -Not -BeLike "$_*"   # without help, the synopsis is the syntax itself
        $help.Description | Should -Not -BeNullOrEmpty
        @($help.Examples.Example).Count | Should -BeGreaterThan 0
    }

    It 'documents every parameter' {
        $common = [System.Management.Automation.PSCmdlet]::CommonParameters + [System.Management.Automation.PSCmdlet]::OptionalCommonParameters
        $command = Get-Command $_
        foreach ($parameter in $command.Parameters.Values) {
            if ($parameter.Name -in $common -or $parameter.Attributes.DontShow -contains $true) { continue }
            $documented = $help.Parameters.Parameter | Where-Object Name -EQ $parameter.Name
            "$($parameter.Name): $($documented.Description.Text)" | Should -Not -Be "$($parameter.Name): "
        }
    }
}

Describe 'Documentation' {

    BeforeAll {
        $script:root = Join-Path $PSScriptRoot '..'
        $script:readme = Get-Content (Join-Path $root 'README.md') -Raw
        $script:about = Get-Content (Join-Path $root 'ElektoCronPosh' 'en-US' 'about_ElektoCronPosh.help.txt') -Raw
        $script:schema = [xml](Get-Content (Join-Path $root 'ElektoCronPosh' 'Schemas' 'ElektoCron.xsd') -Raw)

        function Get-TestExample([string]$Text) {
            # The schedules written in a text
            $file = New-TestSchedule
            foreach ($match in [regex]::Matches($Text, '(?s)<Schedule version="1">.*?</Schedule>')) {
                Set-Content -LiteralPath $file -Value $match.Value -Encoding utf8
                $file
            }
        }
    }

    It 'the README and the about page have every attribute of the schema' {
        $names = $schema.SelectNodes('//*[local-name()="attribute"]/@name').Value | Sort-Object -Unique
        $names.Count | Should -BeGreaterOrEqual 30
        foreach ($name in $names) {
            $readme | Should -MatchExactly "\b$name\b"
            $about | Should -MatchExactly "\b$name\b"
        }
    }

    It 'the README and the about page have every reason, and every command' {
        $reasons = InModuleScope ElektoCronPosh { $script:CronReasons }
        ($schema.SelectNodes('//*[local-name()="simpleType" and @name="Reason"]//*[local-name()="enumeration"]/@value').Value) | Should -Be $reasons
        foreach ($reason in $reasons) {
            $readme | Should -MatchExactly "\| ``$reason`` \|"
            $about | Should -MatchExactly "\b$reason\b"
        }
        foreach ($command in (Get-Command -Module ElektoCronPosh).Name) { $readme | Should -MatchExactly "\| .*``$command``.* \|" }
    }

    It 'the schedules shown are valid' {
        foreach ($text in $readme, $about) {
            $files = @(Get-TestExample $text)
            $files.Count | Should -Be 1
            InModuleScope ElektoCronPosh -Parameters @{ File = $files[0] } {
                param($File)
                { Import-CronSchedule $File -SkipIncludes } | Should -Not -Throw
            }
        }
    }

    It 'the schema documents every element and attribute that is not self-evident' {
        foreach ($attribute in $schema.SelectNodes('//*[local-name()="attribute"][@name!="description" and @name!="version"]')) {
            "$($attribute.name): $($attribute.annotation.documentation)" | Should -Not -Be "$($attribute.name): "
        }
    }

    It 'Get-Help finds the about page' {
        Get-Help about_ElektoCronPosh | Out-String | Should -BeLike '*driven by one XML file*'
    }
}

Describe 'Register-CronSchedulerTask' -Skip:(-not $IsWindows) {

    It 'builds the task with pwsh, every five minutes, with no end date' {
        Mock -ModuleName ElektoCronPosh Register-ScheduledTask { $InputObject }
        $path = New-TestSchedule -Jobs '<Job id="a" cron="* * * * *" executable="shell" />'

        $task = Register-CronSchedulerTask $path

        Should -Invoke -ModuleName ElektoCronPosh Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $TaskName -eq 'ElektoCron test' -and $TaskPath -eq '\ElektoCron\' -and -not $User
        }
        $task.Actions[0].Execute | Should -BeLike '*pwsh.exe'
        $task.Actions[0].Arguments | Should -BeLike "*-WindowStyle Hidden -Command `"Import-Module *; Invoke-CronScheduler -Path '$path'`""
        $task.Actions[0].WorkingDirectory | Should -Be (Split-Path $path)
        $task.Triggers[0].Repetition.Interval | Should -Be 'PT5M'
        $task.Triggers[0].Repetition.Duration | Should -BeNullOrEmpty
        ([datetime]$task.Triggers[0].StartBoundary).TimeOfDay | Should -Be ([timespan]::Zero)   # calls at round minutes
        $task.Settings.MultipleInstances | Should -Be 'IgnoreNew'
    }

    It 'takes another interval, and warns about the jobs that cannot stand a missed call' {
        Mock -ModuleName ElektoCronPosh Register-ScheduledTask { $InputObject }
        $path = New-TestSchedule -Jobs @'
<Job id="patient" cron="* * * * *" executable="shell" maxDelay="01:00:00" />
<Job id="hurried" cron="* * * * *" executable="shell" />
'@
        $warnings = $null
        $task = Register-CronSchedulerTask $path -IntervalMinutes 10 -WarningVariable warnings -WarningAction SilentlyContinue
        $task.Triggers[0].Repetition.Interval | Should -Be 'PT10M'
        "$warnings" | Should -BeLike '*: hurried.'
    }

    It 'passes the service account when given' {
        Mock -ModuleName ElektoCronPosh Register-ScheduledTask { }
        $path = New-TestSchedule -Jobs ''
        $credential = [pscredential]::new('DOMAIN\svc', (ConvertTo-SecureString 'test-password' -AsPlainText -Force))

        Register-CronSchedulerTask $path -Credential $credential -TaskName 'Other'

        Should -Invoke -ModuleName ElektoCronPosh Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $TaskName -eq 'Other' -and $User -eq 'DOMAIN\svc' -and $Password -eq 'test-password'
        }
    }

    It 'registers nothing with -WhatIf' {
        Mock -ModuleName ElektoCronPosh Register-ScheduledTask { }
        $warnings = $null
        $path = New-TestSchedule -Jobs '<Job id="hurried" cron="* * * * *" executable="shell" maxDelay="00:06:00" />'
        Register-CronSchedulerTask $path -WhatIf -WarningVariable warnings -WarningAction SilentlyContinue
        "$warnings" | Should -BeLike '*: hurried.'
        Should -Invoke -ModuleName ElektoCronPosh Register-ScheduledTask -Times 0 -Exactly
    }
}

Describe 'Register-CronSchedulerTask outside Windows' -Skip:$IsWindows {

    It 'refuses, and says what to use instead' {
        { Register-CronSchedulerTask (New-TestSchedule) } | Should -Throw -ExpectedMessage '*only exists on Windows*systemd timer*'
    }
}
