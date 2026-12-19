<#
.SYNOPSIS
Generates the schedule of an environment by applying an XSLT transformation, and validates the result.

.DESCRIPTION
The destination file is only written if the result is a valid schedule. The validation here is of the
structure: schema, cron expressions and references. The holiday files, the executables and the included
files are not looked up, because the destination is usually another machine; check there with
Test-CronSchedule.

Each call transforms one file: an Include goes through as it is, and the included file takes a call of
its own.

The transformation runs without access to document() or embedded scripts.

.PARAMETER Path
The source schedule.

.PARAMETER Stylesheet
The XSLT 1.0 transformation.

.PARAMETER Destination
The generated schedule. Relative paths inside it start from the directory of the destination.

.PARAMETER Parameter
Parameters of the transformation (xsl:param), by name.

.PARAMETER Included
The file is meant to be included by another: executables and calendars that it does not declare are
accepted, because the main file can declare them.

.EXAMPLE
Convert-CronSchedule -Path .\schedule.xml -Stylesheet .\production.xslt -Destination \\server\D$\Jobs\schedule.xml

.EXAMPLE
Convert-CronSchedule .\schedule.xml .\environment.xslt .\staging\schedule.xml -Parameter @{ environment = 'staging' }
#>
function Convert-CronSchedule {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([IO.FileInfo])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Mandatory, Position = 1)]
        [string]$Stylesheet,

        [Parameter(Mandatory, Position = 2)]
        [string]$Destination,

        [hashtable]$Parameter = @{},

        [switch]$Included
    )

    $sourcePath = Get-CronFullPath $Path
    $stylesheetPath = Get-CronFullPath $Stylesheet
    $destinationPath = Get-CronFullPath $Destination

    try {
        $transform = [Xml.Xsl.XslCompiledTransform]::new()
        $readerSettings = [Xml.XmlReaderSettings]::new()
        $readerSettings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
        $reader = [Xml.XmlReader]::Create($stylesheetPath, $readerSettings)
        try {
            $transform.Load($reader, [Xml.Xsl.XsltSettings]::Default, $null)
        }
        finally {
            $reader.Dispose()
        }

        $arguments = [Xml.Xsl.XsltArgumentList]::new()
        foreach ($key in $Parameter.psbase.Keys) { $arguments.AddParam([string]$key, '', [string]$Parameter[$key]) }

        $directory = [IO.Path]::GetDirectoryName($destinationPath)
        if (-not [IO.Directory]::Exists($directory)) { [void][IO.Directory]::CreateDirectory($directory) }

        # Generated next to the destination, so that the relative paths are validated from there
        $temp = Join-CronPath $directory ('.{0}.{1}.tmp.xml' -f [IO.Path]::GetFileNameWithoutExtension($destinationPath), $PID)
        try {
            $source = [Xml.XmlReader]::Create($sourcePath, $readerSettings)
            $writer = [Xml.XmlWriter]::Create($temp, $transform.OutputSettings)
            try {
                $transform.Transform($source, $arguments, $writer)
            }
            finally {
                $writer.Dispose()
                $source.Dispose()
            }

            [void](Import-CronSchedule -Path $temp -SkipIncludes -Included:$Included)

            if ($PSCmdlet.ShouldProcess($destinationPath, 'Write the generated schedule')) {
                [IO.File]::Move($temp, $destinationPath, $true)
                Get-Item -LiteralPath $destinationPath
            }
        }
        finally {
            if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
        }
    }
    catch [Management.Automation.MethodInvocationException] {
        # Such as a file that cannot be read, or that is not an XSLT: without this, the function would go on
        throw "The schedule could not be generated from '$sourcePath' with '$stylesheetPath': $($_.Exception.GetBaseException().Message)"
    }
}
