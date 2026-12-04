// WordPress on a single Ubuntu VM, the same setup as the course lab, but as code.
// What the lab did by clicking through the portal, this template does in one deployment,
// and it closes the gaps the lab left open (SSH open to the internet, no cost guard, no alert).

targetScope = 'resourceGroup'

@description('Short name used as a prefix for every resource.')
@minLength(2)
@maxLength(10)
param prefix string = 'wp'

@description('Azure region. Defaults to the resource group region (the lab used Korea Central).')
param location string = resourceGroup().location

@description('Admin user on the VM.')
param adminUsername string = 'azureuser'

@description('Contents of your SSH PUBLIC key (for example ~/.ssh/id_ed25519.pub). Password login is disabled.')
param sshPublicKey string

@description('Only this address range may connect over SSH, for example "203.0.113.7/32" (your own IP).')
param sshAllowedCidr string

@description('VM size. Standard_DS1_v2 is what the course lab used.')
param vmSize string = 'Standard_DS1_v2'

@description('Daily auto-shutdown time, HHmm, in the time zone below. Stops paying for compute you forgot about.')
param autoShutdownTime string = '2300'

@description('Windows time zone id used by the auto-shutdown schedule.')
param autoShutdownTimeZone string = 'Korea Standard Time'

@description('Optional. If set, a CPU alert emails this address. Leave empty to skip monitoring alerts.')
param alertEmail string = ''

@description('Get a free Let\'s Encrypt certificate and redirect HTTP to HTTPS (the lab did this by hand with certbot).')
param enableHttps bool = true

@description('Optional email for Let\'s Encrypt expiry notices.')
param certificateEmail string = ''

var suffix = uniqueString(resourceGroup().id)
var dnsLabel = toLower('${prefix}-${suffix}')
var vmName = '${prefix}-vm'
var tags = {
  project: 'azure-wordpress-bicep'
  managedBy: 'bicep'
}

// ---------------------------------------------------------------- network

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${prefix}-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'Allow-HTTP'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '80'
        }
      }
      {
        name: 'Allow-HTTPS'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '443'
        }
      }
      {
        // The lab opened 22 to the whole internet. Here only your own IP can reach SSH.
        name: 'Allow-SSH-from-admin'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: sshAllowedCidr
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      // Everything else, including MySQL 3306, is blocked by the NSG's default deny rule.
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: '${prefix}-vnet'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: ['10.10.0.0/16']
    }
    subnets: [
      {
        name: 'web'
        properties: {
          addressPrefix: '10.10.1.0/24'
          networkSecurityGroup: { id: nsg.id }
        }
      }
    ]
  }
}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: '${prefix}-pip'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: {
    publicIPAllocationMethod: 'Static'
    dnsSettings: {
      // Gives a stable name like wp-abc123.koreacentral.cloudapp.azure.com
      domainNameLabel: dnsLabel
    }
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: '${prefix}-nic'
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: vnet.properties.subnets[0].id }
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: publicIp.id
            properties: { deleteOption: 'Delete' }
          }
        }
      }
    ]
  }
}

// ---------------------------------------------------------------- compute

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: vmName
  location: location
  tags: tags
  properties: {
    hardwareProfile: { vmSize: vmSize }
    securityProfile: {
      // Same "trusted launch" choice as the lab: secure boot + virtual TPM.
      securityType: 'TrustedLaunch'
      uefiSettings: {
        secureBootEnabled: true
        vTpmEnabled: true
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        name: '${prefix}-osdisk'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: { storageAccountType: 'Premium_LRS' }
      }
    }
    osProfile: {
      computerName: vmName
      adminUsername: adminUsername
      // cloud-init installs and configures WordPress on first boot (see cloud-init.yaml).
      // Placeholders in the file are filled in here, so the script knows its own DNS name.
      customData: base64(replace(replace(replace(loadTextContent('cloud-init.yaml'),
        '__FQDN__', publicIp.properties.dnsSettings.fqdn),
        '__ENABLE_HTTPS__', enableHttps ? 'true' : 'false'), // not string(): ARM turns true into 'True'
        '__CERT_EMAIL__', certificateEmail))
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
          properties: { deleteOption: 'Delete' }
        }
      ]
    }
    diagnosticsProfile: {
      // Managed boot diagnostics: lets you see the serial log if first boot goes wrong.
      bootDiagnostics: { enabled: true }
    }
  }
}

// ---------------------------------------------------------------- cost guard

resource autoShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = {
  // Azure requires this exact name pattern for a VM's auto-shutdown schedule.
  name: 'shutdown-computevm-${vmName}'
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: autoShutdownTime }
    timeZoneId: autoShutdownTimeZone
    targetResourceId: vm.id
    notificationSettings: { status: 'Disabled' }
  }
}

// ---------------------------------------------------------------- monitoring

module monitoring 'monitoring.bicep' = if (!empty(alertEmail)) {
  name: 'monitoring'
  params: {
    prefix: prefix
    vmId: vm.id
    alertEmail: alertEmail
    tags: tags
  }
}

// ---------------------------------------------------------------- outputs

output siteUrl string = '${enableHttps ? 'https' : 'http'}://${publicIp.properties.dnsSettings.fqdn}'
output publicIpAddress string = publicIp.properties.ipAddress
output sshCommand string = 'ssh ${adminUsername}@${publicIp.properties.dnsSettings.fqdn}'
