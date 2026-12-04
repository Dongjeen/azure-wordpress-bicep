<#
.SYNOPSIS
    Deploys WordPress on an Azure VM with one command.

.DESCRIPTION
    1. Checks that the Azure CLI is installed and you are signed in.
    2. Uses your SSH public key (creates one if you have none).
    3. Looks up your public IP so that only you can reach SSH.
    4. Creates the resource group and deploys infra/main.bicep.

.EXAMPLE
    ./scripts/deploy.ps1
    ./scripts/deploy.ps1 -ResourceGroup rg-wp-test -AlertEmail me@example.com
    ./scripts/deploy.ps1 -SshAllowedIp 203.0.113.7
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-wordpress-bicep',
    [string]$Location = 'koreacentral',
    [string]$Prefix = 'wp',
    [string]$AlertEmail = '',
    # Leave empty to detect your current public IP automatically.
    [string]$SshAllowedIp = '',
    [string]$SshKeyPath = (Join-Path $HOME '.ssh/id_ed25519')
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$template = Join-Path $repoRoot 'infra/main.bicep'

function Step($text) { Write-Host "`n==> $text" -ForegroundColor Cyan }

# 1. Azure CLI and sign-in
Step 'Checking Azure CLI'
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI not found. Install it with: winget install -e --id Microsoft.AzureCLI'
}
# Windows PowerShell 5.1 turns redirected stderr from native tools into errors, so relax that here.
$ErrorActionPreference = 'Continue'
$account = az account show --query '{name:name, user:user.name}' -o json 2>$null | ConvertFrom-Json
$ErrorActionPreference = 'Stop'
if (-not $account) {
    Write-Host 'Not signed in. Opening the browser...'
    az login | Out-Null
    $account = az account show --query '{name:name, user:user.name}' -o json | ConvertFrom-Json
}
Write-Host "Subscription: $($account.name)  ($($account.user))"

# 2. SSH key (the VM accepts keys only, no passwords)
Step 'Checking SSH key'
$publicKeyPath = "$SshKeyPath.pub"
if (-not (Test-Path $publicKeyPath)) {
    Write-Host "No key at $publicKeyPath, creating one (press Enter twice for no passphrase)."
    New-Item -ItemType Directory -Force -Path (Split-Path $SshKeyPath) | Out-Null
    ssh-keygen -t ed25519 -f $SshKeyPath -C "azure-wordpress-bicep"
}
$sshPublicKey = (Get-Content $publicKeyPath -Raw).Trim()
Write-Host "Using $publicKeyPath"

# 3. Your public IP, so the NSG opens port 22 to you only
Step 'Looking up your public IP'
$myIp = if ($SshAllowedIp) { $SshAllowedIp } else { (Invoke-RestMethod -Uri 'https://api.ipify.org').Trim() }
Write-Host "SSH will be allowed from $myIp only"

# 4. Deploy
Step "Creating resource group $ResourceGroup in $Location"
az group create --name $ResourceGroup --location $Location --tags project=azure-wordpress-bicep -o none

# Parameters go through a file: a public key contains spaces, which are easy to mangle on the command line.
$paramFile = New-TemporaryFile
@{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = @{
        prefix         = @{ value = $Prefix }
        sshPublicKey   = @{ value = $sshPublicKey }
        sshAllowedCidr = @{ value = "$myIp/32" }
        alertEmail     = @{ value = $AlertEmail }
    }
} | ConvertTo-Json -Depth 5 | ForEach-Object {
    # Write UTF-8 without a BOM (Set-Content -Encoding utf8 adds one on Windows PowerShell 5.1).
    [System.IO.File]::WriteAllText($paramFile.FullName, $_)
}

Step 'Deploying infra/main.bicep (about 2-4 minutes)'
try {
    $outputs = az deployment group create `
        --resource-group $ResourceGroup `
        --name "wordpress-$(Get-Date -Format yyyyMMdd-HHmmss)" `
        --template-file $template `
        --parameters "@$($paramFile.FullName)" `
        --query properties.outputs -o json | ConvertFrom-Json
}
finally {
    Remove-Item $paramFile.FullName -ErrorAction SilentlyContinue
}
if ($LASTEXITCODE -ne 0 -or -not $outputs) { throw 'Deployment failed. See the error above.' }

$siteUrl = $outputs.siteUrl.value
Write-Host "`nDeployed." -ForegroundColor Green
Write-Host "  Site : $siteUrl"
Write-Host "  SSH  : $($outputs.sshCommand.value) -i $SshKeyPath"
Write-Host "`nWordPress installs itself on first boot (5-10 minutes). Check progress with:"
Write-Host "  ./scripts/check.ps1 -Url $siteUrl"
Write-Host "When you are done, delete everything with:"
Write-Host "  ./scripts/destroy.ps1 -ResourceGroup $ResourceGroup"
