# WordPress on Azure, as code

![CI](https://github.com/Dongjeen/azure-wordpress-bicep/actions/workflows/ci.yml/badge.svg)

In my cloud computing course at Microsoft AI School, we deployed WordPress on an Azure VM by hand: create a resource group, click through the VM wizard, SSH in, install Apache, PHP and MySQL, then configure WordPress. This repository does the same thing **with one command**, using **Bicep** (Azure's infrastructure-as-code language) and **cloud-init**. It also fixes the security and cost gaps the manual lab left open.

[한국어 README](README.ko.md)

```powershell
./scripts/deploy.ps1     # about 3 minutes to deploy, then 5-10 minutes for WordPress to install itself
./scripts/destroy.ps1    # deletes everything
```

## Screenshots (real deployment, December 2026)

**The site over HTTPS**, with a Let's Encrypt certificate for the VM's Azure DNS name:

![WordPress over HTTPS](docs/screenshots/01-wordpress-https.png)

**Everything the template created**, in one resource group:

![Resource group](docs/screenshots/02-resource-group.png)

**Inbound rules:** HTTP and HTTPS are open to the internet, SSH is open to one admin IP only, and everything else falls through to `DenyAllInBound`:

![NSG inbound rules](docs/screenshots/03-nsg-rules.png)

## Architecture

```mermaid
flowchart LR
    user([Visitor]) -- "HTTPS 443<br/>(80 redirects)" --> pip[Public IP + DNS name]
    admin([Admin, one IP only]) -- "SSH 22" --> pip
    subgraph rg[Resource group]
        pip --> nic[NIC]
        subgraph vnet[VNet 10.10.0.0/16]
            subgraph subnet[Subnet 10.10.1.0/24 + NSG]
                nic --> vm[Ubuntu 24.04 VM<br/>Apache + PHP + MySQL + WordPress<br/>+ Let's Encrypt, set up by cloud-init]
            end
        end
        shutdown[Auto-shutdown 23:00 KST] -.-> vm
        alert[CPU > 80% alert<br/>email, optional] -.-> vm
    end
```

| File | What it does |
|---|---|
| [`infra/main.bicep`](infra/main.bicep) | Network security group, virtual network, public IP with a DNS name, NIC, VM (trusted launch), and the auto-shutdown schedule |
| [`infra/monitoring.bicep`](infra/monitoring.bicep) | Optional email alert when CPU stays above 80% for 15 minutes |
| [`infra/cloud-init.yaml`](infra/cloud-init.yaml) | Runs on first boot: installs the web stack, creates the database, writes `wp-config.php` and gets a Let's Encrypt certificate |
| [`scripts/deploy.ps1`](scripts/deploy.ps1) | Checks the Azure CLI, finds your SSH key and public IP, then deploys |
| [`scripts/check.ps1`](scripts/check.ps1) | Waits until the site answers with the WordPress installer |
| [`scripts/destroy.ps1`](scripts/destroy.ps1) | Lists the resources, asks you to confirm, then deletes the resource group |

## Manual lab vs. this repository

| | Course lab (portal, by hand) | This repository |
|---|---|---|
| Steps | A 55-page step-by-step guide | `./scripts/deploy.ps1` |
| Repeatable | Every click again | Same result on every run; the template is reviewed in Git |
| SSH (port 22) | Open to **the whole internet** | Open to **your IP only** (detected automatically) |
| Login | SSH key, private key downloaded from the portal | SSH key only, password login disabled, your existing key reused |
| Database password | Chosen and typed by hand, then pasted into `wp-config.php` | **Generated on the VM** at first boot; never in the template, deployment history or Git |
| Database | MariaDB on the VM | MySQL on the VM, local only; port 3306 blocked by the NSG |
| HTTPS | `certbot` run by hand | `certbot` runs automatically for the VM's Azure DNS name, with HTTP → HTTPS redirect |
| OS updates | Not covered | `unattended-upgrades` installs security patches automatically |
| Cost control | Remember to stop the VM | **Auto-shutdown every night** plus a one-command delete |
| Monitoring | Not covered | Optional CPU alert by email |
| Clean-up | Delete resources one by one | VM, disk, NIC and public IP are linked with `deleteOption: Delete`; `destroy.ps1` removes the group |

## Deploy it yourself (Windows)

**Prerequisites:** an Azure subscription that lets you create resource groups, the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) (`winget install -e --id Microsoft.AzureCLI`), and PowerShell.

```powershell
git clone https://github.com/Dongjeen/azure-wordpress-bicep.git
cd azure-wordpress-bicep
az login
./scripts/deploy.ps1                                   # or add: -AlertEmail you@example.com
./scripts/check.ps1 -Url <siteUrl printed by deploy>
```

Open the site URL to finish the WordPress setup (site title, admin user). When you are done:

```powershell
./scripts/destroy.ps1
```

<details>
<summary>Same thing with plain Azure CLI (macOS / Linux)</summary>

```bash
az group create -n rg-wordpress-bicep -l koreacentral
az deployment group create -g rg-wordpress-bicep -f infra/main.bicep \
  -p sshPublicKey="$(cat ~/.ssh/id_ed25519.pub)" sshAllowedCidr="$(curl -s https://api.ipify.org)/32"
az group delete -n rg-wordpress-bicep --yes --no-wait
```
</details>

### Parameters

| Parameter | Default | Notes |
|---|---|---|
| `prefix` | `wp` | Prefix for every resource name |
| `sshPublicKey` | (required) | Contents of your `.pub` file |
| `sshAllowedCidr` | (required) | e.g. `203.0.113.7/32`; `deploy.ps1` fills it in |
| `vmSize` | `Standard_DS1_v2` | Same size as the course lab |
| `autoShutdownTime` | `2300` | `HHmm`, Korea Standard Time |
| `alertEmail` | empty | Set it to create the CPU alert |
| `enableHttps` | `true` | Let's Encrypt certificate + redirect to HTTPS |
| `certificateEmail` | empty | Optional, for certificate expiry notices |

## Cost

The course material puts a `Standard_DS1_v2` VM at **about $60 a month** if it runs all the time. That is why this template shuts the VM down every night and why `destroy.ps1` exists. A test deployment that you delete the same day costs well under a dollar. A stopped VM stops compute charges, but its disk and static public IP are still billed, so delete the resource group when you are finished.

## A bug I found by deploying for real

On the first real deployment the site came up on HTTP, but HTTPS never did. `cloud-init-output.log` had no `certbot` output at all, so the certificate request hadn't failed. It had never run.

The setup script checks `if [ "$ENABLE_HTTPS" = "true" ]`, and the template filled that value with `string(enableHttps)`. ARM's `string()` turns the boolean `true` into **`"True"`** with a capital T, so the comparison was false and the HTTPS step was skipped silently. I confirmed it on the VM (`ENABLE_HTTPS="True"` in the generated script), then:

- passed an explicit `enableHttps ? 'true' : 'false'` from Bicep
- made the shell comparison case-insensitive (`${ENABLE_HTTPS,,}`) as a second guard
- added an `HTTPS skipped` log line, so the same mistake can't pass silently again

The CI checks (lint, shellcheck) all passed with this bug in place, because each file was valid on its own. Only a real deployment showed the problem.

## Continuous integration

On every push, GitHub Actions checks the code without needing an Azure subscription:

- **Bicep:** `az bicep build` and `az bicep lint`
- **cloud-init:** YAML structure, then `bash -n` and **shellcheck** on the embedded setup script
- **PowerShell:** **PSScriptAnalyzer** on all scripts

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `SkuNotAvailable` | That VM size isn't offered in the region for your subscription. Pass another size, e.g. `-p vmSize=Standard_B2s` |
| `MissingSubscriptionRegistration` for `Microsoft.DevTestLab` | Run `az provider register -n Microsoft.DevTestLab` once (needed for auto-shutdown) |
| `RequestDisallowedByPolicy` | Your organization's Azure Policy blocks something (often the region or VM size). Ask the subscription owner which values are allowed |
| Site shows the Apache page or nothing | cloud-init is still running. SSH in and run `sudo tail -f /var/log/cloud-init-output.log`. `/var/log/wordpress-setup.done` appears when it finishes |
| `https://` address doesn't open, `http://` does | The certificate request failed (for example a Let's Encrypt rate limit). SSH in and run `sudo certbot --apache -d <your DNS name>` |
| SSH times out | Your public IP changed (new Wi-Fi, VPN). Re-run `deploy.ps1`; it updates the NSG rule |

## What I would add next

- **Azure Database for MySQL** instead of MySQL on the VM, so that the database is backed up and patched by Azure
- **Azure Monitor Agent** for Apache and syslog logs in Log Analytics
- A GitHub Actions workflow that deploys with **OpenID Connect**, so no Azure secrets are stored in GitHub

## Tools

Azure · Bicep · cloud-init · Ubuntu 24.04 · Apache · PHP · MySQL · Let's Encrypt · PowerShell · Azure CLI · GitHub Actions
