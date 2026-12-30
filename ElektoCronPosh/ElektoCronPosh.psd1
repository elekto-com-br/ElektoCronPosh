@{
    RootModule           = 'ElektoCronPosh.psm1'
    ModuleVersion        = '1.2.0'
    CompatiblePSEditions = @('Core')
    GUID                 = 'd3691a50-3652-40bd-840a-fc962c4ae88c'
    Author               = 'JP Negri'
    CompanyName          = 'Elekto Produtos Financeiros'
    Copyright            = '(c) 2026 Elekto Produtos Financeiros. Licensed under the MIT License.'
    Description          = 'A small job scheduler for PowerShell, driven by one XML file with cron expressions and intervals. One Task Scheduler task or crontab line runs all the jobs, with timeouts, retries, overlap protection, catch-up after downtime, failure notices, run history, daily logs and business-day calendars. Windows and Linux.'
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
## 1.2.0

- `waitAfterBoot`, in `Settings`, for what is not ready right after a boot, such as a disk that takes minutes to show up:
  with `waitAfterBoot="00:10:00"`, nothing starts until the machine has been up for 10 minutes. The wait counts as delay,
  and `Test-CronSchedule` says which jobs have a `maxDelay` too short for it. The versions before this one refuse a file
  that has it: update the module first.
- `Get-CronStatus` no longer says that the scheduler is `Silent` just because the machine was off: only the time since
  the boot counts. The warning of `Request-CronJob` follows the same rule.
- `Get-CronStatus` has `WaitingUntil`, the end of the wait, if there is one.

## 1.1.0

**Check your schedules before updating.** A step that only matches once, such as `*/60` or `*/90` in the minutes, is now
an error, and an error in the main file stops all of its jobs. Version 1.0.0 accepted them, and both ran every hour.
`Test-CronSchedule` of this version says which ones they are, and what to write instead.

- Intervals, for what cron cannot say: `every="01:30:00" startingAt="2027-01-04T00:00"`, in place of `cron`, runs the job
  every 90 minutes, and `every="14.00:00:00"`, every other week. The runs are counted from `startingAt`, so a late or
  missed run does not push the others. Version 1.0.0 refuses a file that has them: update the module first.
- `Test-CronSchedule` warns about the steps that do not come out even: `0 */7 * * *` runs at 21:00 and again at midnight.
- `Get-CronJob` has `Every` and `StartingAt`, and `Cron` is empty for a job with an interval. In its table, the column
  `Cron` is now `Schedule`.

## 1.0.0

First public version. From here on, the format of the schedule file and the commands only change in
compatible ways within the same major version. The files in the stateDirectory are internal.
'@
        }
    }
}
