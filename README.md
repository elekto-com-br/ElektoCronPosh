# ElektoCronPosh

[![CI](https://github.com/elekto-com-br/ElektoCronPosh/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/elekto-com-br/ElektoCronPosh/actions/workflows/ci.yml)
[![Tests on Windows](https://img.shields.io/github/check-runs/elekto-com-br/ElektoCronPosh/main?nameFilter=Build%20%26%20Test%20%28windows-latest%29&label=tests%20on%20Windows)](https://github.com/elekto-com-br/ElektoCronPosh/actions/workflows/ci.yml)
[![Tests on Linux](https://img.shields.io/github/check-runs/elekto-com-br/ElektoCronPosh/main?nameFilter=Build%20%26%20Test%20%28ubuntu-latest%29&label=tests%20on%20Linux)](https://github.com/elekto-com-br/ElektoCronPosh/actions/workflows/ci.yml)
[![PowerShell Gallery](https://img.shields.io/powershellgallery/v/ElektoCronPosh?label=PowerShell%20Gallery)](https://www.powershellgallery.com/packages/ElektoCronPosh)
[![PowerShell Gallery Downloads](https://img.shields.io/powershellgallery/dt/ElektoCronPosh)](https://www.powershellgallery.com/packages/ElektoCronPosh)
[![License](https://img.shields.io/github/license/elekto-com-br/ElektoCronPosh)](LICENSE)

The poor man's job scheduler: cron expressions in one XML file, run by PowerShell, on Windows and Linux.

It is for sysadmins and DevOps people who have a handful of jobs on a machine and want them in a text
file, under version control, instead of in a pile of Task Scheduler dialogs. One task (or one crontab
line) calls the module every few minutes; everything else is in the XML.

- **One file to read**: every job, its time, its limits and its command, in a format a person or an AI
  assistant can write, review and diff. Split it into several when it grows.
- **Strict**: the file is validated against a schema, and a misspelled attribute is an error, not a
  surprise at 3 AM. The messages say the line, the job and what was expected.
- **Checkable before it runs**: `Test-CronSchedule` says what is wrong, and `Get-CronOccurrence` lists
  when every job will run.
- **The basics done right**: timeouts, retries, overlap protection, catching up after downtime, a history
  of the runs and a log with the output of the programs.
- **It tells you when something fails**, including what the job itself cannot tell: it was killed, it never
  started, the machine restarted in the middle.
- **It speaks the calendar of finance**: "the second Wednesday of the month, or the next business day" is one
  line. So is "the day after the last Friday". [See below](#the-second-wednesday-or-the-next-business-day).

### The second Wednesday, or the next business day

Cron cannot say it, and the Windows Task Scheduler knows nothing about holidays. So it ends up as date
arithmetic inside the scripts, written again for each one. Here, it is an attribute:

```xml
<!-- The second Wednesday of the month or, if it is a holiday, the next business day -->
<Job id="index-roll" cron="0 9 * * WED#2" calendar="br" when="NextOrSameBusinessDay" ... />

<!-- The day after the last Friday of the month, or after the previous business day if that Friday is a holiday -->
<Job id="position-report" cron="0 7 * * FRIL" calendar="br" when="PreviousOrSameBusinessDay" addDays="1" ... />
```

`Get-CronOccurrence` lists the dates before anything runs, so you can check them against the calendar on the
wall. It is the poor man's scheduler, and it was made for the DevOps of an asset manager, who has no time for
this. [All the recipes](#calendars-and-business-days) are below. A job that does not need any of it stays plain
cron.

### What it is not

It is not an orchestrator. There is no dashboard, no cluster, no queue, no dependency graph between jobs,
and the precision is that of whatever calls it: a minute, at best. If you need jobs spread over many
machines, or started to the second, use a tool made for that.

### Why XML

Because XSLT exists. The schedule of one machine is almost that of the next, and the one of production almost
that of development: what changes is a directory, the path of a program, a job that only exists in one of them.
So keep one schedule under version control and, for each environment, a small file with only what is different:

```xml
<!-- schedule.xml.Production.xslt -->
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">

  <!-- Copies everything as it is -->
  <xsl:template match="@*|node()">
    <xsl:copy><xsl:apply-templates select="@*|node()" /></xsl:copy>
  </xsl:template>

  <!-- In production, the logs go to another disk -->
  <xsl:template match="Settings/@logDirectory">
    <xsl:attribute name="logDirectory">E:\Logs\Jobs</xsl:attribute>
  </xsl:template>

</xsl:stylesheet>
```

Two tools apply it:

- [`Convert-CronSchedule`](#from-one-environment-to-another), in this module, generates the schedule of an
  environment, and only writes it if it is valid.
- [Elekto.XsltApply](https://github.com/elekto-com-br/elekto-xslt-apply), a .NET tool, transforms all the XML
  configuration of a source tree at once, schedules included, right before a build or a deployment.

XML also takes comments, for why that job runs at 3 AM, and the schema gives completion and validation in the
editor.

(And JSON with `jq` is so Millennial. But I am a Gen Xer, and not sure that I am allowed to say that.)

## Installation

Requires PowerShell 7.6 or later (`pwsh`). Windows PowerShell 5.1 (`powershell.exe`) is not supported.

```powershell
Install-PSResource ElektoCronPosh -Repository PSGallery -Scope AllUsers
```

Install it for all users: the scheduler usually runs under a service account, which does not see the
modules installed in the profile of another user.

Two other modules are optional, and only needed by a schedule that uses them:

| Module | Needed for |
| --- | --- |
| [ElektoCalendarPosh](https://github.com/elekto-com-br/ElektoCalendarPosh) | [Business days](#calendars-and-business-days): the `Calendars` of the schedule |
| [ElektoMailPosh](https://github.com/elekto-com-br/ElektoMailPosh) | [Failures by email](#when-something-fails): the `Mail` of `OnFailure` |

```powershell
Install-PSResource ElektoCalendarPosh, ElektoMailPosh -Repository PSGallery -Scope AllUsers
```

## Quick Start

`New-CronSchedule` writes, in the directory you choose, a schedule with four demo jobs and their scripts. They
only take a few seconds and write something to the log, and they need no other module:

```powershell
New-CronSchedule D:\Jobs
Set-Location D:\Jobs
```

Check the schedule, and see when the jobs will run:

```powershell
Test-CronSchedule ./schedule.xml
Get-CronOccurrence ./schedule.xml *backup, *download -Days 7
```

Run a job by hand, watching what goes to the log. The first attempt of this one fails on purpose, to show a
retry:

```powershell
Invoke-CronJob ./schedule.xml morning-download -Verbose
```

Then replace the demo jobs with yours, and have something call the scheduler:
[the Windows Task Scheduler](#windows-task-scheduler) or [cron or systemd](#linux). If that will be under another
account, such as a service account, first delete the folders `logs` and `state`, which your tests created. From
then on, `Get-CronJob ./schedule.xml` says how each job is doing.

The module also comes with a [complete sample](ElektoCronPosh/Examples/complete/schedule.xml), in its folder
`Examples/complete`: calendars, an included file, a notice of failure and a transformation.

## The Schedule File

```xml
<?xml version="1.0" encoding="utf-8"?>
<Schedule version="1">
  <Settings logDirectory="D:\Jobs\logs" logRetentionDays="90" />
  <OnFailure><Mail to="ops@example.com" /></OnFailure>
  <Defaults timeout="01:00:00" retries="0" retryInterval="00:05:00" />

  <Calendars>
    <Calendar name="br" holidays="calendars\br-national.txt" />
  </Calendars>

  <Executables>
    <Executable name="backup" path="C:\Tools\backup.exe" />
    <Executable name="pwsh" path="pwsh" arguments="-NoProfile -NonInteractive -ExecutionPolicy Bypass -File" />
  </Executables>

  <Jobs>
    <Job id="database-backup" cron="10 22 * * *" executable="backup" arguments="run --quiet --all"
         timeout="03:00:00" />
    <Job id="daily-report" cron="0 7 * * *" calendar="br" when="DayAfterBusinessDay"
         executable="pwsh" arguments="Send-DailyReport.ps1" />
    <Job id="price-download" cron="0 19 * * *" calendar="br" executable="pwsh" arguments="Get-Price.ps1"
         retries="3" retryInterval="00:10:00" />
  </Jobs>
</Schedule>
```

The command line of a job is the `path` of the executable, the `arguments` of the executable and the
`arguments` of the job, in this order. For the jobs above:

```text
database-backup   C:\Tools\backup.exe run --quiet --all
daily-report      pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File Send-DailyReport.ps1
price-download    pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File Get-Price.ps1
```

So the executable only gets the arguments that every job needs and that come first, such as those of `pwsh`
here. To see the command lines of a schedule, `Get-CronJob ./schedule.xml | Format-List Id, Command`; the log has
that of each run.

The file is validated against the schema [`ElektoCron.xsd`](ElektoCronPosh/Schemas/ElektoCron.xsd) every
time it is read. The schema documents every attribute. For completion, documentation and validation in the
editor, point to it in the root element:

```xml
<Schedule version="1"
          xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
          xsi:noNamespaceSchemaLocation="https://raw.githubusercontent.com/elekto-com-br/ElektoCronPosh/main/ElektoCronPosh/Schemas/ElektoCron.xsd">
```

Relative paths (directories, holiday files, executables, working directories) start from the directory of
the file where they are written, and `%VARIABLE%` is expanded, on every system.

Whoever can write to the schedule file, to the files it includes or to the scripts it calls can run anything
as the account of the scheduler. Whoever can write in the `stateDirectory` can turn jobs off and have them run.
Protect them accordingly.

### Settings

| Attribute | Default | Meaning |
| --- | --- | --- |
| `logDirectory` | `logs` | Where the daily log goes, `<file-name>-yyyymmdd.log` |
| `stateDirectory` | `state` | Where the scheduler keeps what it knows, in a folder named after the file |
| `logRetentionDays` | `0` | Deletes the logs of this schedule older than this; zero keeps them all |
| `historyRuns` | `50` | How many runs of each job `Get-CronHistory` can list |
| `waitAfterBoot` | `00:00:00` | Nothing starts until the machine has been up for this long, 30 minutes at most; see [After a Boot](#after-a-boot) |

### OnFailure

See [When Something Fails](#when-something-fails).

| Attribute | Default | Meaning |
| --- | --- | --- |
| `reasons` | all | The failures that matter, separated by spaces |
| `repeatInterval` | `1.00:00:00` | The same failure of the same job is not told again within this time; zero tells them all |
| `executable`, `arguments` of `Run` | `executable` is required | The program to start |
| `to`, `account` of `Mail` | those of ElektoMailPosh | The recipients, separated by commas, and the account to send from |

### Defaults

They apply to every job that does not say otherwise, in this file and in the included ones.

| Attribute | Default | Meaning |
| --- | --- | --- |
| `timeout` | `1.00:00:00` | Maximum time of each attempt; past it, the process and those under it are killed |
| `retries` | `0` | Extra attempts when one fails |
| `retryInterval` | `00:01:00` | Wait between attempts |
| `maxDelay` | `00:15:00` | How late a job may still start; see [How It Runs](#how-it-runs) |
| `allowOverlap` | `false` | If false, a run that finds the previous one still going is skipped |
| `successExitCodes` | `0` | Exit codes that count as success, separated by spaces |

Durations are always `hh:mm:ss` or `d.hh:mm:ss`. A bare number is refused, so that `5` never turns into five
days.

### Calendars

Everything about business days is worked out by the
[ElektoCalendarPosh](https://github.com/elekto-com-br/ElektoCalendarPosh) module, which also reads the holiday
files: ElektoCronPosh has no calendar of its own. Without that module, a job with a `calendar` does not start, and
the log says why. A schedule without calendars does not need it. See
[Calendars and Business Days](#calendars-and-business-days).

| Attribute | Default | Meaning |
| --- | --- | --- |
| `name` | (required) | Name used in the jobs |
| `holidays` | none | File of non-working days |
| `weekend` | what the file says, or `Saturday Sunday` | Days of the week that are never business days; empty for none |
| `description` | | Free text |

### Executables

| Attribute | Default | Meaning |
| --- | --- | --- |
| `name` | (required) | Short name used in the jobs |
| `path` | (required) | The program. A bare name (`pwsh`, `cmd.exe`) is looked up in the `PATH` |
| `arguments` | | Arguments always passed, before those of the job |
| `workingDirectory` | directory of the file of the job | Working directory of the jobs that use this executable |
| `outputEncoding` | that of the console | Encoding of the output of the program; see [Encoding](#encoding) |
| `successExitCodes` | those of `Defaults` | Success codes of the jobs that use this executable |
| `description` | | Free text |

### Jobs

| Attribute | Default | Meaning |
| --- | --- | --- |
| `id` | (required) | Unique identifier, whatever the case, used in the log, in the state and in the commands |
| `cron` | (this or `every`) | When it runs; see [Cron Expressions](#cron-expressions) |
| `every`, `startingAt` | (these or `cron`) | How often it runs, and the first time; see [Intervals](#intervals) |
| `executable` | (required) | Short name of an `Executable` |
| `arguments` | | Arguments of the job, after those of the executable |
| `enabled` | `true` | False keeps the scheduler from starting it, unless [asked to](#turning-a-job-off-and-running-it-now) |
| `calendar` | none | One or more calendars, separated by spaces |
| `when` | `BusinessDay` | Calendar condition; see [Calendars and Business Days](#calendars-and-business-days) |
| `businessDayOfMonth` | none | Only on the Nth business day of the month; negative counts from the end |
| `addDays`, `addBusinessDays` | none | Runs so many days, or business days, after that day; negative for before |
| `timeout`, `retries`, `retryInterval`, `maxDelay`, `allowOverlap`, `successExitCodes`, `workingDirectory` | those of the executable or of `Defaults` | Override the defaults for this job |
| `description` | | Free text |

Arguments follow the rules of the Windows command line, on every system: for an argument with spaces, use
double quotes, and wrap the attribute in single quotes so that `&quot;` is not needed:

```xml
<Job id="cleanup" cron="30 22 * * *" executable="pwsh"
     arguments='Remove-OldFile.ps1 -Path "D:\Shared Files" -Days 30' />
```

### Splitting the Schedule

`Jobs` can include other files, each one usually deployed along with the scripts it runs:

```xml
<Jobs>
  <Include path="D:\Backup\jobs.xml" />
  <Include path="jobs.d\*.xml" />
  <Job id="heartbeat" cron="@hourly" executable="pwsh" arguments="Send-Heartbeat.ps1" />
</Jobs>
```

An included file has the same format, with `Executables` and `Jobs` only:

- It inherits the executables, the calendars and the `Defaults` of the main file. Mind that a `retries` added
  to the main `Defaults` reaches every included job that does not give its own.
- It can declare executables, or replace one of the main file, as a whole and for its own jobs only.
- `Settings`, `OnFailure`, `Defaults`, `Calendars` and `Include` are errors in it.
- **A file that is missing or invalid stops only its own jobs.** The log says so, and `Get-CronStatus` says
  since when. If it comes back soon, as in a deployment, its jobs catch up with what they missed, within
  their `maxDelay`.
- On Windows, a folder cannot be replaced while it is the working directory of a program, and that is the folder
  of the included file, unless told otherwise. If a deployment replaces the folder, give the executables a
  `workingDirectory` outside it; a script then needs its full path in `arguments`. The scheduler and its
  executors never work from the folder of an included file.
- With wildcards, files whose name starts with a dot are left out, and a file that goes away is not an error:
  its jobs leave the schedule, and the log says which ones.

To validate an included file where it is built, without the main one:

```powershell
Test-CronSchedule ./jobs.xml -Included
```

It warns about the executables and the calendars that the main file has to declare, and lists what the jobs
leave to its `Defaults`.

## Cron Expressions

Five fields: minute, hour, day of month, month and day of week.

| Form | Example | Meaning |
| --- | --- | --- |
| `*` | `* * * * *` | Every value |
| value | `15 22 * * *` | 10:15 PM |
| list | `0 8,12,18 * * *` | 8 AM, noon and 6 PM |
| range | `0 9 * * 1-5` | Monday to Friday |
| step | `*/10 * * * *`, `0-30/10`, `5/15` | Every 10 minutes; 0, 10, 20 and 30; 5, 20, 35 and 50 |
| names | `0 9 1 JAN,JUL *`, `0 9 * * MON-FRI` | Month and day of week, three letters, in English |
| Nth day of week | `0 9 * * WED#2`, `0 9 * * FRIL` | The second Wednesday of the month; the last Friday |

Sunday is `0` or `7`, and a range of days of the week can wrap around (`5-1` is Friday to Monday).

**A step that only matches once is an error.** `*/90` in the minutes does not mean every 90 minutes: the field ends
at 59, so only 0 matches, and cron would run the job every hour. The message says what to write instead: an
[interval](#intervals), or `0`, which is what `*/60` comes to.

A step also starts over with its field. `0 */7 * * *` runs at 0, 7, 14 and 21, and again at 0, three hours later;
`0 2 */3 * *` runs on the 31st and on the 1st. That is how cron works, so it is accepted, but `Test-CronSchedule`
warns about it.

The macros are those of cron, and all of them start at the first minute of the period:

| Macro | Same as | When |
| --- | --- | --- |
| `@hourly` | `0 * * * *` | Every hour, at minute 0 |
| `@daily` or `@midnight` | `0 0 * * *` | Every day, at 00:00 |
| `@weekly` | `0 0 * * 0` | On Sunday, at 00:00 |
| `@monthly` | `0 0 1 * *` | On the 1st of the month, at 00:00 |
| `@yearly` or `@annually` | `0 0 1 1 *` | On January 1st, at 00:00 |

**With both the day of month and the day of week, a day that matches either of them is enough**, as in cron:
`0 2 1,15 * MON` runs on the 1st, on the 15th and on every Monday. Also as in cron, a field that starts with
`*`, even `*/2`, does not count as given, and then the day has to match both. `Test-CronSchedule` warns about
the jobs that give both, because `0 9 1-7 * MON` looks like the first Monday of the month and is not: it runs
on the first seven days and on every Monday.

**The first Monday is `MON#1`**, and the last Friday is `FRIL`. The notation is that of Quartz, and not of the
cron of Linux, so do not take it to a crontab: the cron of Debian refuses `FRIL`, but reads `MON#1` as every
Monday, without a word. It only takes names: in Quartz, Sunday is 1 and not 0, so `3#2` would be a trap. A
month without a fifth Friday has no `FRI#5`.

Times are those of the local clock of the machine. A time that the clock skips, at the start of daylight
saving time, runs at the first call after the jump; one that happens twice, at the end of it, runs once.

## Intervals

For what cron cannot say, because its fields start over at each hour, day or month: every 90 minutes, every 3 days
without starting over on the 1st, every other Monday. Give the job `every` and `startingAt`, in place of `cron`:

```xml
<!-- Every 7 hours and 45 minutes: in 31 weeks, it goes through every quarter of an hour of the week -->
<Job id="speed-test" every="07:45:00" startingAt="2027-01-04T00:00" ... />

<!-- Every other Monday, at 9 AM, or on the next business day -->
<Job id="fortnightly" every="14.00:00:00" startingAt="2027-01-04T09:00" calendar="br" when="NextOrSameBusinessDay" ... />
```

- `every` is a duration, `hh:mm:ss` or `d.hh:mm:ss`, in whole minutes, from one minute to 366 days.
- `startingAt` is the first run, as `yyyy-MM-ddTHH:mm`, by the local clock. Nothing runs before it.
- **The runs are always counted from `startingAt`**, and never from the last run: a late run, a missed one or a
  restart does not push the others. It also means that changing `startingAt`, or `every`, moves all of them.
- The rest is as with cron: `maxDelay`, several late runs merged into one, `Get-CronOccurrence` to see the dates.
- The count is by the local clock, so every 14 days at 9 AM is still at 9 AM after daylight saving time begins; one
  of the intervals is then an hour shorter, and another one, when it ends, an hour longer.
- With a calendar, any interval can be restricted to some days, as in every 2 hours, on business days only. What
  takes the run to another day (`NextOrSameBusinessDay`, `PreviousOrSameBusinessDay`, `addDays` and
  `addBusinessDays`) needs an `every` in whole days. Only that run moves, and not the ones after it.

They need version 1.1.0; the one before it refuses the file. So update the module first, and then the schedule.

## Calendars and Business Days

They need the [ElektoCalendarPosh](https://github.com/elekto-com-br/ElektoCalendarPosh) module, which does all
the business-day arithmetic. A calendar is the weekend plus a file of non-working days, in the format of that
module:

```text
# National holidays
2026-01-01  New Year's Day
2026-11-20  Black Consciousness Day
2026-12-25  Christmas Day
2027-01-01  New Year's Day
```

One `yyyy-MM-dd` date per line; the rest of the line is a free description and `#` starts a comment.
Weekends need not be listed. The complete sample comes with the Brazilian national holidays of 2026 and 2027,
in [`br-national.txt`](ElektoCronPosh/Examples/complete/calendars/br-national.txt).

The cron expression, or the [interval](#intervals), gives the day, and `when` says what the calendar does
with it:

| `when` | The job runs | With `0 9 * * FRI`, in the week of Friday, 2026-12-25 |
| --- | --- | --- |
| `BusinessDay` (the default) | only if it is a business day | does not run |
| `NextOrSameBusinessDay` | on that day or, if it is not a business day, on the next one | Mon, Dec 28 |
| `PreviousOrSameBusinessDay` | on that day or, if it is not a business day, on the previous one | Thu, Dec 24 |
| `NonBusinessDay` | only if it is not a business day | Fri, Dec 25 |
| `DayBeforeBusinessDay` | only if the day after it is a business day | does not run |
| `DayAfterBusinessDay` | only if the day before it was a business day | Fri, Dec 25 |

Then `addDays` runs the job so many days after the day found, or before it, with a negative number; and
`addBusinessDays` does the same, counting only business days. The time is always that of the cron expression, or of
the interval.

| When the job runs | `cron` | and |
| --- | --- | --- |
| Every business day | `0 22 * * *` | |
| The morning after every business day | `0 7 * * *` | `when="DayAfterBusinessDay"` |
| The last business day of the month | `0 20 * * *` | `businessDayOfMonth="-1"` |
| The morning after the last business day of the month | `0 7 * * *` | `businessDayOfMonth="-1" addDays="1"` |
| The 5th, or the next business day | `0 9 5 * *` | `when="NextOrSameBusinessDay"` |
| The second Wednesday, or the next business day | `0 9 * * WED#2` | `when="NextOrSameBusinessDay"` |
| The day after the last Friday, or after the previous business day | `0 7 * * FRIL` | `when="PreviousOrSameBusinessDay" addDays="1"` |
| Two business days after the third Friday | `0 9 * * FRI#3` | `when="NextOrSameBusinessDay" addBusinessDays="2"` |

"The day after" can mean two things, and they differ when it matters. The last Friday of December 2026 is
Christmas, so the previous business day is Thursday, the 24th: with `addDays="1"` the job runs on Friday, the
25th, and with `addBusinessDays="1"`, on Monday, the 28th.

If two of those days land on the same one, as a Saturday and a Sunday moved to Monday, the job runs
once. A move can end in another month. `addDays` needs no calendar.

`DayAfterBusinessDay` is for the morning jobs that process the previous day: it runs on the day after each
business day, and not after a holiday, when there is nothing to process. A cron `2-6` would miss that.

`businessDayOfMonth="1"` runs only on the first business day of the month, `"-1"` only on the last, `"5"`
only on the fifth. The cron expression still gives the time: `cron="0 20 * * *" businessDayOfMonth="-1"` is
8 PM on the last business day. In a month with fewer business days than asked for, the last one stands for it.

With more than one calendar (`calendar="br us"`), the day is a business day only if it is one in all of them.

**Coverage.** A calendar covers the period from the first to the last date of its file. A date outside it is
an error: the job does not start, and the log says why, instead of treating a holiday as a business day
without a word. End the file with the first holiday of the year after, and leave the year before in it: in the
first days of January, some jobs have to look back at December. `Test-CronSchedule` warns 90 days ahead.

Scripts started by the scheduler can use the same calendars:

```powershell
if (Test-CronBusinessDay -Path $env:ELEKTOCRON_SCHEDULE -Calendar br -Date (Get-Date).AddDays(-1)) { ... }
```

## How It Runs

```text
Task Scheduler or cron ──(every few minutes)──> Invoke-CronScheduler ──(one process per job)──> Invoke-CronJob ──> program
```

**The scheduler** (`Invoke-CronScheduler`) reads the XML, looks for what came due since the last call, starts
each of those jobs in a `pwsh` of its own, without waiting, and ends. It takes about a second.

- **A job starts at the first call after its time.** With a call every five minutes, at 10:00, 10:05 and so
  on, a job due at 10:00 starts at 10:00, and one due at 10:03 starts at 10:05.
- **After downtime**, a job still starts if it is not later than its `maxDelay`. Past that, the run is
  missed, and reported as a failure. Keep `maxDelay` at twice the interval between calls, at least, so that
  one missed call does not lose a run; give hours to what can wait, such as a weekly cleanup.
- A job that came due more than once since the last call is started only once, for the latest time.
- Only what the scheduler did not get to evaluate can be late. A job that is new, that was disabled or taken
  out of its file, or whose cron expression changed, owes nothing from before the previous call. One turned on
  with `Enable-CronJob` owes nothing from before that.
- What is about to start is saved first, so that nothing starts twice. If it cannot be saved (a full disk,
  for instance), nothing starts and the call fails.
- If an executor does not get to run the job, the next call starts another, up to three times.
- If the clock goes back by up to two hours, the minutes already evaluated are not evaluated again, and the
  log says until when nothing starts. Beyond that, the clock is taken as having been wrong, and the
  evaluation goes on from the new time.
- A job that does not start because of the calendar leaves a line in the log, once a day.
- After a boot, the scheduler can [wait for the machine to be ready](#after-a-boot).

**The executor** (`Invoke-CronJob`) runs the program and waits for it.

- Past the `timeout`, the process is killed along with the processes under it, and the attempt counts as a
  failure. A process left behind by one that already ended is not found, and goes on. If the program cannot be
  killed, the log says so, and the job does not start again until it ends.
- An attempt that ends with a code outside `successExitCodes`, or by timeout, is repeated up to `retries`
  times, with `retryInterval` between them.
- With `allowOverlap="false"` (the default), if the previous run of the same job is still going, the new one
  is skipped and the log says so.
- If the executor is killed, or the machine restarts in the middle, the next call finds the interrupted run
  and counts it as a failure. It is not repeated: only who wrote the job knows whether that is safe. If the
  program itself survived, the job does not start again until it ends or its timeout is up.

The executing task (Program, Script) receives, in its environment:

| Variable | Content |
| --- | --- |
| `ELEKTOCRON_SCHEDULE` | Path of the schedule file |
| `ELEKTOCRON_JOB_ID` | The `id` of the job |
| `ELEKTOCRON_SCHEDULED_TIME` | When the run was due, `yyyy-MM-ddTHH:mm:ss`, which may be earlier than now |
| `ELEKTOCRON_ATTEMPT` | 1, 2, 3... |
| `ELEKTOCRON_DEADLINE` | When this attempt will be killed, in the same format |

Use `ELEKTOCRON_SCHEDULED_TIME`, and not the current time, for what depends on the day: a job due at 23:58 can
start on the next day.

On Windows, the program gets `PSModulePath` without the folders that `pwsh` adds to it, so that a script of
Windows PowerShell finds its own modules. A `pwsh` script puts them back, ahead of any folder of yours: to
load a module from a particular folder, import it by its path.

### After a Boot

Right after a boot, what the jobs need may not be ready: a disk that takes minutes to show up, a network drive, a
database that is still recovering. `waitAfterBoot` holds all the jobs for a while:

```xml
<Settings waitAfterBoot="00:10:00" />
```

Until the machine has been up for 10 minutes, a call of the scheduler reads the file and ends, without starting
anything or writing anything, not even to the log. The first call after that catches up, as after any downtime, and
the log says that the machine had started.

- **The wait counts as delay.** A run due while the machine starts can be as late as the wait plus the interval
  between calls, and is missed if that is more than the `maxDelay` of the job. A wait of 10 minutes, with a call every
  five, fits in the default `maxDelay`, of 15 minutes. `Test-CronSchedule` says which jobs a longer one can hurt.
- `Request-CronJob` says until when the request waits. `Invoke-CronJob`, by hand, does not wait, and neither does a
  simulation with `-Now`.
- What counts is how long the system has been up, and not the clock. Waking up from sleep or hibernation is not a
  boot. On Windows with Fast Startup, which is on by default on desktops, neither is turning the machine off and on:
  only a restart is. In a container, the time is usually that of the host.
- Keep the schedule file on the system disk. The scheduler has to read it to know about the wait, and a call that
  cannot read it fails.

It needs version 1.2.0; the ones before it refuse the file. So update the module first, and then the schedule.

### The Log

The scheduler and all the executors write to the same daily log. `OUT` and `ERR` are the outputs of the
program, with its PID:

```text
2026-10-06 22:00:00.450 INFO  [ 25136] [end-of-day] Started the run due 2026-10-06 22:00, executor PID 26180.
2026-10-06 22:00:01.544 INFO  [ 26180] [end-of-day] Starting the run due 2026-10-06 22:00.
2026-10-06 22:00:01.650 INFO  [ 26180] [end-of-day] Attempt 1 of 3 started (PID 36700): "C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File scripts/hello.ps1 -Message "End of day"
2026-10-06 22:00:02.032 OUT   [ 26180] [end-of-day] 36700> End of day
2026-10-06 22:00:02.059 INFO  [ 26180] [end-of-day] Attempt 1 ended with code 0 in 00:00:00.4.
2026-10-06 22:00:02.072 INFO  [ 26180] [end-of-day] Ended, succeeded, in 00:00:00.5.
```

The command line and the output are written as they are. Do not pass passwords as arguments, and do not let
the programs print them.

### Encoding

On Windows, a program started without a console usually writes in the old OEM code page of the system, and
`Manhã` reaches the log garbled. When the program can write UTF-8, make it do so and say it in the executable:

```xml
<Executable name="pwsh" path="pwsh" arguments="-NoProfile -NonInteractive -File" outputEncoding="utf-8" />
```

For a PowerShell script, saying it is not enough: it has to start with
`[Console]::OutputEncoding = [Text.UTF8Encoding]::new()`, or what the code page does not have is lost on the
way out. For an old program, give its code page: `outputEncoding="ibm850"`.

## Seeing What Happened

```powershell
Get-CronJob D:\Jobs\schedule.xml
```

```text
Id         Schedule   Condition                 LastRun          LastResult NextRun
--         --------   ---------                 -------          ---------- -------
heartbeat  @hourly                              2026-12-18 16:00 Succeeded  2026-12-18 17:00
end-of-day 0 22 * * * BusinessDay(br)           2026-12-17 22:00 Timeout    2026-12-18 22:00
month-end  0 20 * * * BusinessDayOfMonth=-1(br) 2026-11-30 20:00 Succeeded  2026-12-31 20:00
```

`Get-CronHistory` lists the last runs, with duration, result and exit code:

```powershell
Get-CronHistory D:\Jobs\schedule.xml end-of-day -Last 10
Get-CronHistory D:\Jobs\schedule.xml | Where-Object Status -EQ Failed
```

`Get-CronStatus` says whether all is well: the scheduler is being called, the files are valid, and the last
run of every job succeeded. It only reads, and any account that can read the files can call it, so it suits a
watchdog:

```powershell
$status = Get-CronStatus D:\Jobs\schedule.xml
$status.Problems | ForEach-Object { Write-Output "$($_.Reason) $($_.Id): $($_.Message)" }
exit ($status.Healthy ? 0 : 1)
```

The jobs that somebody turned off are in `Disabled`, and are not a problem.

The scheduler is taken as stopped after 15 minutes without a call (`-MaxSilence`). The time the machine was off does
not count, and neither does the [wait after a boot](#after-a-boot); `WaitingUntil` says when the wait ends. The boot is
that of the machine where the command runs.

An included file that is away counts as a problem only after the `maxDelay` of `Defaults`, the same patience as
that of `OnFailure`; until then, as during a deployment, it is a warning.

`OnFailure`, below, cannot tell that the scheduler itself stopped being called. Have something else look at
`Get-CronStatus` now and then: the monitoring tool you already have, or a task on another machine.

A job can be stopped by killing its program, whose PID is in `Get-CronJob` (`ProgramId`).

## Turning a Job Off, and Running It Now

Two things that should not take a new version of the schedule file:

```powershell
Disable-CronJob D:\Jobs\schedule.xml nightly-export   # does not start any more, on this machine
Enable-CronJob D:\Jobs\schedule.xml nightly-export    # starts again
Request-CronJob D:\Jobs\schedule.xml nightly-export   # starts at the next call of the scheduler
```

They work from any account that can read and write in the `stateDirectory`, such as an administrator, and count
from the next call of the scheduler. The scheduler is who starts the job, under its own account, and the log
says who asked.

- **A job that is off** stays off until `Enable-CronJob`, whatever happens to the schedule file, as long as it
  keeps its `id`. A run in progress goes on, and what came due in the meantime is not made up for, even if the
  scheduler was not called. `Get-CronJob` and `Get-CronStatus` show the jobs that are off, since when and by
  whom. What the file turns off, with `enabled="false"`, only the file turns on.
- **A request** does not look at the cron expression or the interval, at the calendar or at whether the job is
  off. If the job is due at the same call, one run serves for both. If the previous run has not ended, the request
  waits for it. One that could not be served within an hour is dropped, and the log and the history say so.
- From there on it is a run like any other, with its timeout, retries, log, history and `OnFailure`.

`Invoke-CronJob` is another thing: it runs the job right there, and waits for it. It is for trying a schedule
out, and for the account of the scheduler.

## When Something Fails

A program can report its own errors. `OnFailure` is for what it cannot:

| Reason | What happened |
| --- | --- |
| `ExitCode` | The program ended with a code outside `successExitCodes` |
| `Timeout` | The program was killed for running longer than its `timeout` |
| `NotStarted` | The program, or the executor that runs it, did not start |
| `Interrupted` | The executor died in the middle of the run: killed, or the machine restarted |
| `Missed` | The scheduler was not called, or the included file was away, and the run got later than `maxDelay` |
| `Calendar` | The calendar could not tell whether the day was a business day |
| `Include` | An included file has been missing or invalid for longer than the `maxDelay` of `Defaults` |

An email, with the [ElektoMailPosh](https://github.com/elekto-com-br/ElektoMailPosh) module:

```xml
<OnFailure>
  <Mail to="ops@example.com" account="alerts" />
</OnFailure>
```

The server and the password are in the account, created with `Set-MailAccount` by the same user that runs the
scheduler, and never in the schedule. Without `account`, the default one is used; without `to`, the recipients
of the account.

Or any program: a chat webhook, a ticket, the event log. It gets the failure in `ELEKTOCRON_REASON`,
`ELEKTOCRON_MESSAGE`, `ELEKTOCRON_JOB_ID`, `ELEKTOCRON_SCHEDULED_TIME`, `ELEKTOCRON_EXIT_CODE`,
`ELEKTOCRON_FAILURES` (how many times in a row the job has failed), `ELEKTOCRON_SCHEDULE` and `ELEKTOCRON_LOG`,
and has two minutes to end:

```xml
<OnFailure reasons="Timeout NotStarted Interrupted Missed" repeatInterval="06:00:00">
  <Run executable="pwsh" arguments="Send-Alert.ps1" />
</OnFailure>
```

- With retries, only the last attempt counts.
- The same failure of the same job is told once per `repeatInterval`, or again after the job succeeds. The
  next notice says how many were held back. Another exit code is another failure. An included file that came
  back and went away again is told again, too.
- To decide in the program, use `repeatInterval="00:00:00"`, which holds nothing back: it can ignore the exit
  code of a job that already told its failure, or wait for the third failure in a row. An included file that is
  away is still told once, and not at every call.
- What one call of the scheduler finds goes out together: after a restart, one notice with all the
  interrupted jobs. `ELEKTOCRON_JOB_ID` then has several ids, separated by spaces.
- A job run by hand, with `Invoke-CronJob`, does not notify anybody. One asked for with `Request-CronJob` does.
- A notice that fails goes to the log, and the next failure tries again.
- If the main file itself is missing or invalid, there is no `OnFailure` to follow. The log, the last result of
  the task and `Get-CronStatus` tell.

## Windows Task Scheduler

`Register-CronSchedulerTask` creates the task that calls `Invoke-CronScheduler` every five minutes, with no
end date, with the `pwsh` that is running the command. In an elevated console:

```powershell
Register-CronSchedulerTask D:\Jobs\schedule.xml -Credential (Get-Credential DOMAIN\svc-jobs)
```

- **Use a service account.** With `-Credential`, the task runs whether or not the user is logged on, without
  any window. That is the account that needs the permissions the jobs use. Without `-Credential`, the task
  runs as the current user, only while they are logged on, in a hidden window that may flash at every call.
- `-IntervalMinutes 1` starts the jobs in the minute they are due, at the cost of a `pwsh` every minute.
- A new instance does not start while the previous one runs, and each one has ten minutes to end. The jobs
  are not part of it: they outlive the call, the time limit and a stop of the task.
- If the module is installed, the task imports it by name, and an update of the module takes effect without
  registering the task again.
- `-WhatIf` shows the command of the task without registering anything. A task made in any other way works as
  well, including one that runs without a stored password (S4U), as long as it runs that command.
- The last result of the task is 0 when the call went well and 1 when it failed: the schedule file is missing
  or invalid, or the state could not be saved.

## Linux

Call the scheduler from the crontab of the account that runs the jobs (`crontab -e`):

```text
*/5 * * * * /usr/bin/pwsh -NoProfile -NonInteractive -Command "Import-Module ElektoCronPosh; Invoke-CronScheduler -Path /srv/jobs/schedule.xml"
```

With a systemd timer, the service needs `KillMode=process`. Without it, systemd kills the jobs as soon as the
call ends:

```ini
# /etc/systemd/system/jobs.service
[Service]
Type=oneshot
User=svc-jobs
KillMode=process
ExecStart=/usr/bin/pwsh -NoProfile -NonInteractive -Command "Import-Module ElektoCronPosh; Invoke-CronScheduler -Path /srv/jobs/schedule.xml"

# /etc/systemd/system/jobs.timer
[Timer]
OnCalendar=*:0/5

[Install]
WantedBy=timers.target
```

## On the Console

`Invoke-CronScheduler -Continuous` stays in the foreground and evaluates the schedule at every turn of the
minute, on any system. With `-Verbose` it shows the log as it happens, which is a good way to watch a new
schedule before handing it over:

```powershell
Invoke-CronScheduler ./schedule.xml -Continuous -Verbose
```

## One Account per Scheduler

All the jobs of a schedule run as the account that calls the scheduler; a job cannot ask for another one. To
run jobs under different accounts, use one main file per account, each called by its own task or crontab. An
included file can serve more than one of them, and its jobs then run once in each.

The state belongs to the account that created it, and a call or a manual run by another account is refused,
instead of mixing the two. What other accounts can do, if they can read and write in the `stateDirectory`, is
[turn jobs off and on, and ask for a run](#turning-a-job-off-and-running-it-now). Give main files that share a
`stateDirectory` different names.

## From One Environment to Another

The same schedule usually changes little from one environment to the next: the log directory, the path of an
executable, a job that only exists in production. Keep one file and generate the others with XSLT:

```powershell
Convert-CronSchedule ./schedule.xml ./environment.xslt D:\Jobs\schedule.xml -Parameter @{ environment = 'prod' }
```

The destination is only written if the result is a valid schedule. As it usually goes to another machine, the
holiday files, the executables and the included files are not looked up; check there with `Test-CronSchedule`.

If the schedule is part of a source tree with other XML configuration, the .NET tool
[Elekto.XsltApply](https://github.com/elekto-com-br/elekto-xslt-apply) transforms all of it by naming convention:
`elekto-xslt-apply Production 1 .` applies each `NAME.Production.xslt` to the file `NAME` beside it, and then
deletes the `.xslt` files. Check the result with `Test-CronSchedule`.

To mark elements for the transformation, use attributes from a namespace of your own: the schema accepts them
and the scheduler ignores them. The sample [`environment.xslt`](ElektoCronPosh/Examples/complete/environment.xslt)
removes the jobs marked with `env:only` for another environment, changes the log directory and turns a job
off outside production.

## Validating in a Pipeline

`Test-CronSchedule` returns `$true` or `$false` and writes each problem as a warning, all of them at once.
What depends on the target machine (executables, working directories and modules that are not there) only
warns, so a schedule can be checked where it is built:

```powershell
if (-not (Test-CronSchedule ./schedule.xml)) { exit 1 }
```

## Writing Schedules with an AI Assistant

Point the assistant at the machine, or paste the output of these two: the first has the whole format and the
rules in one page, and the second corrects what comes out of it.

```powershell
Get-Help about_ElektoCronPosh
Test-CronSchedule ./schedule.xml
```

## Commands

| Command | What for |
| --- | --- |
| `New-CronSchedule` | Creates, in a directory, a schedule to start from, with demo jobs |
| `Invoke-CronScheduler` | Evaluates the schedule and starts the jobs that are due (what the task or cron calls) |
| `Invoke-CronJob` | Runs a job right here, waiting for it (the executor; also for running by hand) |
| `Request-CronJob` | Asks the scheduler to run a job at its next call |
| `Disable-CronJob`, `Enable-CronJob` | Turns a job off and on, without touching the schedule file |
| `Get-CronJob` | Lists the jobs, resolved, with the last result and the next run |
| `Get-CronHistory` | Lists the last runs of the jobs |
| `Get-CronStatus` | Tells whether the schedule is healthy, and what is wrong |
| `Get-CronOccurrence` | Lists when the jobs will run in a period, with the calendars applied |
| `Test-CronSchedule` | Validates a schedule |
| `Test-CronBusinessDay` | Tells whether a date is a business day in a calendar of the schedule |
| `Convert-CronSchedule` | Generates the schedule of an environment with XSLT, validating the result |
| `Register-CronSchedulerTask` | Registers the task in the Windows Task Scheduler |

Each one has full help: `Get-Help Invoke-CronJob -Full`.

## Compatibility

The format of the schedule file and the commands only change in compatible ways within a major version. The
files in the `stateDirectory` are internal: read them through the commands.

There was one exception. Version 1.1.0 refuses the steps that only match once, such as `*/60` and `*/90`, which 1.0.0
accepted. Before updating a scheduler that is in use, bring the new version to another folder, with
`Save-PSResource`, and run its `Test-CronSchedule` on the schedule.

## Security

Every release is built by
[a public workflow](https://github.com/elekto-com-br/ElektoCronPosh/blob/main/.github/workflows/publish.yml),
from a commit of `main` that passed the tests on Windows and Linux, in a job with no third-party tools. A person
approves each publication, with a one-time code. The package has no dependencies and no binaries.

The package carries a build provenance attestation. To check the one that the Gallery serves:

```powershell
Invoke-WebRequest https://www.powershellgallery.com/api/v2/package/ElektoCronPosh/1.0.0 -OutFile ElektoCronPosh.nupkg
gh attestation verify ElektoCronPosh.nupkg --repo elekto-com-br/ElektoCronPosh
```

The files are not Authenticode signed. In production, pin the version you install.

Found a vulnerability? [Report it privately](https://github.com/elekto-com-br/ElektoCronPosh/security/advisories/new),
not in an issue.

## Development

`Build.ps1` checks the syntax and the manifest, runs PSScriptAnalyzer and the Pester tests, and stages the
package in `out`. The tests need Pester 6 and ElektoCalendarPosh, and run on Windows and on Linux:

```powershell
./Build.ps1
```

## License

[MIT](LICENSE)
