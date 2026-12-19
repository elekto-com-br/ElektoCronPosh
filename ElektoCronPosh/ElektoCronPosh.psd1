@{
    RootModule           = 'ElektoCronPosh.psm1'
    ModuleVersion        = '1.0.0'
    CompatiblePSEditions = @('Core')
    GUID                 = 'd3691a50-3652-40bd-840a-fc962c4ae88c'
    Author               = 'JP Negri'
    CompanyName          = 'Elekto Produtos Financeiros'
    Copyright            = '(c) 2026 Elekto Produtos Financeiros. Licensed under the MIT License.'
    Description          = 'A small job scheduler for PowerShell, driven by one XML file with cron expressions. One Task Scheduler task or crontab line runs all the jobs, with timeouts, retries, overlap protection, catch-up after downtime, failure notices, run history, daily logs and business-day calendars. Windows and Linux.'
    PowerShellVersion    = '7.6'
    FormatsToProcess     = @('ElektoCronPosh.Format.ps1xml')
    FunctionsToExport    = @(
        'Convert-CronSchedule'
        'Disable-CronJob'
        'Enable-CronJob'
        'Get-CronHistory'
        'Get-CronJob'
        'Get-CronOccurrence'
        'Get-CronStatus'
        'Invoke-CronJob'
        'Invoke-CronScheduler'
        'New-CronSchedule'
        'Register-CronSchedulerTask'
        'Request-CronJob'
        'Test-CronBusinessDay'
        'Test-CronSchedule'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Tags         = @('cron', 'crontab', 'scheduler', 'TaskScheduler', 'jobs', 'automation', 'DevOps', 'SysAdmin', 'business-days', 'holidays',
                'calendar', 'Windows', 'Linux', 'PSEdition_Core')
            LicenseUri   = 'https://github.com/elekto-com-br/ElektoCronPosh/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/elekto-com-br/ElektoCronPosh'
            ReleaseNotes = @'
## 1.0.0

First public version. From here on, the format of the schedule file and the commands only change in
compatible ways within the same major version. The files in the stateDirectory are internal.
'@
        }
    }
}
