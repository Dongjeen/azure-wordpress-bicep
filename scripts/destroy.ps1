<#
.SYNOPSIS
    Deletes the whole resource group, so nothing keeps costing money.

.EXAMPLE
    ./scripts/destroy.ps1
    ./scripts/destroy.ps1 -ResourceGroup rg-wp-test -Force
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-wordpress-bicep',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$exists = az group exists --name $ResourceGroup
if ($exists -ne 'true') {
    Write-Host "Resource group $ResourceGroup does not exist. Nothing to delete."
    exit 0
}

Write-Host "Resources in ${ResourceGroup}:"
az resource list --resource-group $ResourceGroup --query '[].{name:name, type:type}' -o table

if (-not $Force) {
    $answer = Read-Host "`nDelete ALL of the above? Type the resource group name to confirm"
    if ($answer -ne $ResourceGroup) {
        Write-Host 'Cancelled.'
        exit 1
    }
}

az group delete --name $ResourceGroup --yes --no-wait
Write-Host "Deletion started. It finishes in a few minutes; check with: az group exists --name $ResourceGroup"
