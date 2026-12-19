# Loads the functions from the source folders. In the published package, Build.ps1 replaces this file by
# one that has them all, which loads faster.
Get-ChildItem -Path (Join-Path $PSScriptRoot 'Private' '*.ps1'), (Join-Path $PSScriptRoot 'Public' '*.ps1') |
    ForEach-Object { . $_.FullName }
