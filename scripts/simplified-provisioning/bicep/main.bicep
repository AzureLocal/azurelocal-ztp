// Azure Local simplified machine provisioning (preview): site, site configuration and edge machines claimed from
// ownership vouchers.
// Every resource shape is the one the Azure portal deploys (Machine provisioning (preview) > Provision): a Microsoft.Edge
// site, a Microsoft.Edge/configurations resource with its network, time, connectivity and security settings, the site
// configurationReference, the Azure Local resource-provider role, one Microsoft.AzureStackHCI/edgeMachines per node, and
// the edge machine's constrained role delegations on the resource group and on the Key Vault. The Arc gateway is supported:
// arc_gateway_resource_id goes to each edge machine as arcGatewayResourceId (EdgeMachineProperties, 2026-10-01; the Learn
// article on simplified machine provisioning that says it is not supported in the preview is stale, DC-025). The AKS scenario
// of the portal template is left out.
// RULES: no literal tenant, subscription, address or name; the ownership vouchers arrive only as a secure run-time object
// (never in a file); the administrator password never enters the template - only the ARM ID of the Key Vault secret that
// holds it (the service rejects the https secret URI).
// Deployed at resource-group scope by scripts/simplified-provisioning/Invoke-ZtpAzureProvisioning.ps1. Parameter example:
// main.example.parameters.json.
// API versions (reviewed against Microsoft Learn on 15 Oct 2026):
//   Microsoft.AzureStackHCI/edgeMachines  2026-10-01 (stable). Live-proven: 2026-10-01 (Dell AX-760, 2026-11) and 2025-12-01-preview, with the same properties
//                                         (siteDetails, ownershipVoucherDetails, provisioningDetails.osProfile and userDetails). To go back: change this one version.
//   Microsoft.Edge/sites                  2025-06-01 (stable; same displayName property as the 2025-03-01-preview used before).
//   Microsoft.Edge/configurations and its network, time, connectivity and security children, and configurationReferences:
//                                         2025-12-01-preview, the portal's shape. The stable 2025-06-01 and 2025-08-01 documents list no properties for them, so
//                                         they are not used. No published Bicep types: BCP081 is disabled on those resources.
//   Microsoft.Authorization/roleAssignments 2022-04-01 (stable, current).
//   2026-10-15-preview of edgeMachines exists; not used (a preview is only adopted when a property here needs it).

targetScope = 'resourceGroup'

// ------------------------------------------------------------------ inputs (main.example.parameters.json)
@description('Provisioning region of the site configuration and the edge machines (preview: eastus only).')
param location string
@description('Tags for the site configuration and the edge machines (Microsoft.Edge sites take none).')
param tags object = {}
@description('Object ID of the Azure Local resource provider first-party app in your tenant (portal: hciRPServiceprincipalID).')
param azl_rp_app_object_id string
@description('Key Vault NAME that holds the provisioning administrator secret (portal: keyVaultArmId).')
param key_vault_name string
@description('Resource group of that Key Vault.')
param key_vault_resource_group string
@description('Subscription of the vault. Defaults to the deployment subscription.')
param key_vault_subscription_id string = subscription().subscriptionId
@description('Name of the Microsoft.Edge site (a site groups the machines of one location).')
param site_name string
@description('Display name of the site; empty = site_name.')
param site_display_name string = ''
@description('Name of the Microsoft.Edge/configurations resource.')
param configuration_name string = 'default'
@description('Local administrator user name of the provisioned machines.')
param admin_username string
@description('Name of the Key Vault secret that holds that administrator password.')
// A Key Vault secret NAME, never a value: the linter keys on the word "secret".
#disable-next-line secure-secrets-in-params
param admin_secret_name string
@description('Time zone of the site settings, for example UTC.')
param time_zone string
@description('nodes[]: name (edge machine name = host name); service_tag is read by the script to map vouchers; arc_machine_name (optional, default name) names the Arc machine; management (optional) { ip_assignment static|dhcp|preconfigured, static_method device|site (default device), mac_address, adapter_name, ip_address, subnet_mask, gateway, dns_servers, vlan_id }: static with static_method site sends a Manual adapter keyed by mac_address in the claim; with device (the Device stage sets it) the claim carries none.')
param nodes array

@description('Apply the network, time, connectivity and security site settings.')
param apply_site_settings bool = true
@description('Reference the Key Vault in the security settings (needed for the administrator secret).')
param use_key_vault_configuration bool = true
@description('Create the edge machines\' constrained role delegations on the resource group and the Key Vault.')
param assign_provisioning_roles bool = true
@description('Assign the Azure Local resource provider its role on the resource group. Separate switch: a landing zone that already holds this assignment under another name would fail with RoleAssignmentExists.')
param assign_hci_rp_role bool = true
@description('Override of the managed resource group name; empty = service default.')
param managed_resource_group_name string = ''
@description('Network settings: LAN or WLAN kind.')
param network_kind string = 'LAN'
@description('Network settings: Automatic (DHCP) or Manual. Invoke-ZtpEnvironment.ps1 sets Manual only when the management addresses are static with static_method site, Automatic otherwise.')
param ip_assignment_type string = 'Automatic'
@description('Network settings for Manual assignment: addressRange { startIp, endIp } (site_ip_range, default the nodes\' lowest to highest management address), defaultGateway, dnsServers, subnetMask, vLanId (integer).')
param ipv4 object = {}
@description('Time settings: Automatic or Manual NTP.')
param ntp_configuration_choice string = 'Automatic'
@description('Time settings: primary NTP server (Manual).')
param ntp_server string = ''
@description('Time settings: alternate NTP server (Manual).')
param alternate_ntp_server string = ''
@description('Connectivity settings: Public or Proxy.')
param connectivity_type string = 'Public'
@description('Resource ID of the Azure Arc gateway the machines register through (Azure Local registration with Arc gateway, 2506 and later). Empty = no gateway. Built at run time from networking.outbound.arc_gateway of the infrastructure file; never a literal.')
param arc_gateway_resource_id string = ''

// ------------------------------------------------------------------ run-time inputs (the script; never in a file)
@secure()
@description('Node name -> ownership voucher: base64 of the voucher .pem file bytes (portal format; API: "Ownership voucher in base64 encoded format").')
param ownership_vouchers object = {}
@description('Validated solution recipe version (osImages?solution-type=HCI validatedSolutionRecipeVersion) resolved by Get-ZtpOsImage.ps1, for example 12.2609.1003.7.')
param os_version string
@description('Create the Microsoft.Edge site. false = reuse the existing site (the script decides from a GET).')
param create_site bool = true
@description('Create the Microsoft.Edge/configurations resource. false = reuse the existing one and its managed resource group.')
param create_configuration bool = true
@description('Node names to claim in this run; empty = every node. The script leaves out nodes whose edge machine already exists.')
param node_filter array = []
@description('false = site and site configuration only, no edge machine (what-if before the vouchers exist).')
param claim_machines bool = true
@description('Per-deployment salt of the portal role-assignment names (portal: guidValue = newGuid()).')
param guid_value string = newGuid()
// ------------------------------------------------------------------ derived values
var siteName = site_name
var configurationName = configuration_name
var vsrVersion = os_version
var applySiteSettings = apply_site_settings
var useKeyVaultConfiguration = use_key_vault_configuration
var assignProvisioningRoles = assign_provisioning_roles
var assignHciRpRole = assign_hci_rp_role
var managedResourceGroupName = managed_resource_group_name
var keyVaultResourceGroup = key_vault_resource_group
var keyVaultId = resourceId(key_vault_subscription_id, keyVaultResourceGroup, 'Microsoft.KeyVault/vaults', key_vault_name)
// Secret ARM ID (not the https URI): proven by the portal run and by the API refusing the URI.
var adminSecretId = resourceId(key_vault_subscription_id, keyVaultResourceGroup, 'Microsoft.KeyVault/vaults/secrets', key_vault_name, admin_secret_name)
var selectedNodes = claim_machines ? filter(nodes, n => empty(node_filter) || contains(node_filter, n.name)) : []
var emptyIpv4 = {
  addressRange: { startIp: '', endIp: '' }
  defaultGateway: ''
  dnsServers: []
  subnetMask: ''
  vLanId: 0
}

// Built-in role definitions used by the portal template.
var connectedMachineResourceManagerRoleId = 'f5819b54-e033-4d82-ac66-4fec3cbf3f4c' // Azure Connected Machine Resource Manager
var rbacAdministratorRoleId = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168' // Role Based Access Control Administrator
var connectedMachineResourceAdministratorRoleId = 'cd570a14-e51a-42ad-bac8-bafd67325302' // Azure Connected Machine Resource Administrator

// ------------------------------------------------------------------ site and site configuration
resource siteNew 'Microsoft.Edge/sites@2025-06-01' = if (create_site) {
  name: siteName
  properties: {
    displayName: empty(site_display_name) ? siteName : site_display_name
  }
}

resource site 'Microsoft.Edge/sites@2025-06-01' existing = {
  name: siteName
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource configurationNew 'Microsoft.Edge/configurations@2025-12-01-preview' = if (create_configuration) {
  name: configurationName
  location: location
  tags: tags
  properties: {
    managedResourcesConfiguration: {
      enabled: true
      managedResourceGroupNameOverride: empty(managedResourceGroupName) ? null : managedResourceGroupName
      additionalIdentitiesMetadata: [
        {
          servicePrincipalObjectId: azl_rp_app_object_id
          name: 'AzureLocal'
        }
      ]
    }
  }
  dependsOn: [
    siteNew
  ]
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource configuration 'Microsoft.Edge/configurations@2025-12-01-preview' existing = {
  name: configurationName
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource networkSettings 'Microsoft.Edge/configurations/networkConfigurations@2025-12-01-preview' = if (applySiteSettings) {
  parent: configuration
  name: 'default'
  kind: network_kind
  properties: {
    ipAssignments: {
      ipAssignmentType: ip_assignment_type
      ipv4: union(emptyIpv4, ipv4)
    }
    scenario: 'Provisioning'
  }
  dependsOn: [
    configurationNew
  ]
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource timeSettings 'Microsoft.Edge/configurations/timeServerConfigurations@2025-12-01-preview' = if (applySiteSettings) {
  parent: configuration
  name: 'default'
  properties: {
    ntpConfigurationChoice: ntp_configuration_choice
    ntpServerConfiguration: {
      alternateNtpServer: alternate_ntp_server
      ntpServer: ntp_server
    }
    scenario: 'Provisioning'
    timezone: time_zone
  }
  dependsOn: [
    configurationNew
  ]
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource connectivitySettings 'Microsoft.Edge/configurations/connectivityConfigurations@2025-12-01-preview' = if (applySiteSettings) {
  parent: configuration
  name: 'default'
  properties: {
    connectivityType: connectivity_type
    scenario: 'Provisioning'
  }
  dependsOn: [
    configurationNew
  ]
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource securitySettings 'Microsoft.Edge/configurations/securityConfigurations@2025-12-01-preview' = if (applySiteSettings && useKeyVaultConfiguration) {
  parent: configuration
  name: 'default'
  properties: {
    scenario: 'Provisioning'
    secretReferences: [
      {
        keyvaultResourceId: keyVaultId
        purpose: 'LocalAdminCredentials'
        secretUri: ''
        vaultUri: 'https://${key_vault_name}${environment().suffixes.keyvaultDns}/'
      }
    ]
  }
  dependsOn: [
    configurationNew
  ]
}

#disable-next-line BCP081 // no published Bicep types for this preview API; shapes are the portal template's
resource configurationLink 'Microsoft.Edge/configurationReferences@2025-12-01-preview' = if (create_site || create_configuration) {
  scope: site
  name: 'default'
  properties: {
    configurationResourceId: configuration.id
  }
  dependsOn: [
    siteNew
    configurationNew
  ]
}

// ------------------------------------------------------------------ Azure Local resource provider on the resource group
// Same deterministic name as the portal, so a re-run (or the portal's own assignment) is an idempotent re-PUT.
resource hciRpRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (assignHciRpRole) {
  name: guid(azl_rp_app_object_id, 'Management', resourceGroup().name, subscription().id)
  properties: {
    principalId: azl_rp_app_object_id
    roleDefinitionId: tenantResourceId('Microsoft.Authorization/roleDefinitions', connectedMachineResourceManagerRoleId)
    principalType: 'ServicePrincipal'
  }
}

// ------------------------------------------------------------------ edge machines (claim with the ownership voucher)
// arcMachineResourceId names the Arc machine (2026-10-01 spec, EdgeMachines_CreateOrUpdate example). Default: the node name,
// so Arc matches the host. Open research item: in live runs (2026-11) the service overwrote it at claim time, and the Arc
// machines still came out as ROE1-<id> and then <device-id>-1. It is sent anyway, and the handoff reads the name the
// service actually used from the edge machine after Ready.
// static_method device (the default): the claim carries no Manual adapter. The Device stage has already set the static
// address on the port with the management MAC in the maintenance environment, and the site is Automatic, so the OS
// install has no static of its own to put on the first ready port (a Manual adapter's MAC is ignored by the install;
// seen live on a Dell AX-760, where the address landed on a ConnectX port).
// static_method site: a static management address goes per machine in siteDetails.deviceConfiguration.network.
// networkAdapters[], keyed by the port's MAC (NetworkAdapter: ipAssignmentType Manual, macAddress, adapterName, ipAddress,
// subnetMask, gateway, dnsAddressArray, vlanId), with the site's Manual range above. For environments without the
// Device stage; the Network stage moves the address to the right port after the install.
// For dhcp and preconfigured the entry is left out, not sent as Automatic: Automatic is what the service applies to every
// port without an entry (a provisioned edge machine reports networkAdapters [{ ipAssignmentType: Automatic }]), so an
// Automatic entry would change nothing, and leaving it out keeps the request to the shape proven in live runs.
var managedResourceGroupId = configuration.properties.managedResourcesConfiguration.managedResourceGroupId
resource edgeMachines 'Microsoft.AzureStackHCI/edgeMachines@2026-10-01' = [
  for node in selectedNodes: {
    name: node.name
    location: location
    tags: tags
    identity: {
      type: 'SystemAssigned'
    }
    properties: {
      arcMachineResourceGroupId: managedResourceGroupId
      arcGatewayResourceId: empty(arc_gateway_resource_id) ? null : arc_gateway_resource_id
      arcMachineResourceId: '${managedResourceGroupId}/providers/Microsoft.HybridCompute/machines/${empty(node.?arc_machine_name ?? '') ? node.name : node.arc_machine_name}'
      siteDetails: {
        siteResourceId: site.id
        deviceConfiguration: union(
          {
            hostName: node.name
          },
          (node.?management.?ip_assignment ?? '') == 'static' && (node.?management.?static_method ?? 'device') == 'site'
            ? {
                network: {
                  networkAdapters: [
                    union(
                      {
                        ipAssignmentType: 'Manual'
                        macAddress: node.management.mac_address
                        ipAddress: node.management.ip_address
                        subnetMask: node.management.subnet_mask
                        gateway: node.management.gateway
                        dnsAddressArray: node.management.dns_servers
                        vlanId: string(node.management.vlan_id)
                      },
                      empty(node.management.?adapter_name ?? '') ? {} : { adapterName: node.management.adapter_name }
                    )
                  ]
                }
              }
            : {}
        )
      }
      ownershipVoucherDetails: {
        ownerKeyType: 'MicrosoftManaged'
        #disable-next-line use-secure-value-for-secure-inputs // indexed from the @secure() object parameter
        ownershipVoucher: ownership_vouchers[node.name]
      }
      provisioningDetails: {
        osProfile: {
          osType: 'HCI'
          vsrVersion: vsrVersion
        }
        userDetails: [
          {
            secretLocation: adminSecretId
            secretType: 'KeyVault'
            userName: admin_username
          }
        ]
      }
    }
    dependsOn: [
      configurationNew
      configurationLink
      networkSettings
      timeSettings
      connectivitySettings
      securitySettings
      hciRpRole
    ]
  }
]

// The edge machine may assign only Azure Connected Machine Resource Administrator in this resource group (ABAC
// condition verbatim from the portal template). The service uses it for the target Arc machine ("SetupPermissions").
resource machineRoleDelegation 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for (node, i) in selectedNodes: if (assignProvisioningRoles) {
    #disable-next-line use-stable-resource-identifiers // portal formula: a new name per run so an orphaned assignment of a deleted edge machine never collides
    name: guid(resourceGroup().id, node.name, 'roleDefinitions/${connectedMachineResourceAdministratorRoleId}', guid_value, 'Azure connected machine role')
    properties: {
      roleDefinitionId: tenantResourceId('Microsoft.Authorization/roleDefinitions', rbacAdministratorRoleId)
      principalId: edgeMachines[i].identity.principalId
      principalType: 'ServicePrincipal'
      condition: '((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/write\'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${connectedMachineResourceAdministratorRoleId}})) AND ((!(ActionMatches{\'Microsoft.Authorization/roleAssignments/delete\'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${connectedMachineResourceAdministratorRoleId}}))'
      conditionVersion: '2.0'
    }
  }
]

// Same delegation on the Key Vault, limited to Key Vault Secrets User (portal: nested "Key vault template").
module keyVaultDelegation 'modules/key-vault-delegation.bicep' = [
  for (node, i) in selectedNodes: if (assignProvisioningRoles) {
    name: guid(keyVaultId, node.name, 'Key vault template', guid_value)
    scope: resourceGroup(key_vault_subscription_id, keyVaultResourceGroup)
    params: {
      key_vault_name: key_vault_name
      edge_machine_name: node.name
      principal_id: edgeMachines[i].identity.principalId
      guid_value: guid_value
    }
  }
]

// ------------------------------------------------------------------ outputs
output site_id string = site.id
output configuration_id string = configuration.id
output os_version string = vsrVersion
output edge_machine_names array = [for node in selectedNodes: node.name]
output edge_machine_ids array = [for (node, i) in selectedNodes: edgeMachines[i].id]
#disable-next-line outputs-should-not-contain-secrets
output admin_secret_resource_id string = adminSecretId

