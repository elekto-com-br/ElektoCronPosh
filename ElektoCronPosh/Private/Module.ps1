# What the module sets up when it is loaded

# The folder of the manifest: the source has this file in Private, the package has it all in the .psm1
$script:ModuleRoot = if ([IO.File]::Exists((Join-Path $PSScriptRoot 'ElektoCronPosh.psd1'))) { $PSScriptRoot } else { [IO.Path]::GetDirectoryName($PSScriptRoot) }
$script:ModuleManifest = Join-Path $script:ModuleRoot 'ElektoCronPosh.psd1'

function Read-CronSchemaSet {
    $schemas = [Xml.Schema.XmlSchemaSet]::new()
    $reader = [Xml.XmlReader]::Create([IO.Path]::Combine($script:ModuleRoot, 'Schemas', 'ElektoCron.xsd'))
    try { [void]$schemas.Add($null, $reader) } finally { $reader.Dispose() }
    $schemas.Compile()
    $schemas
}

# Schema of the schedule file, compiled once per session
$script:CronSchemaSet = Read-CronSchemaSet
