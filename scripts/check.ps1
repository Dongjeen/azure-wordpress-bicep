<#
.SYNOPSIS
    Waits until the new site answers with the WordPress installer, then prints the next step.

.EXAMPLE
    ./scripts/check.ps1 -Url http://wp-abc123.koreacentral.cloudapp.azure.com
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$Url,
    [int]$TimeoutMinutes = 15
)

$deadline = (Get-Date).AddMinutes($TimeoutMinutes)
Write-Host "Waiting for WordPress at $Url (up to $TimeoutMinutes minutes)..."

while ((Get-Date) -lt $deadline) {
    try {
        $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 10
        if ($response.Content -match 'WordPress') {
            Write-Host "`nWordPress is up ($($response.StatusCode))." -ForegroundColor Green
            Write-Host "Open $Url in your browser to choose the site title and admin account."
            exit 0
        }
        Write-Host "  web server answered, but not WordPress yet (cloud-init still running)"
    }
    catch {
        Write-Host "  not reachable yet: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds 20
}

Write-Host "`nTimed out. SSH in and look at: sudo tail -n 50 /var/log/cloud-init-output.log" -ForegroundColor Yellow
exit 1
