#Requires -Version 7.0
<#
.SYNOPSIS
Shared helpers for the infrastructure file (dot-sourced by Invoke-ZtpEnvironment.ps1 and the BMC tools).
.DESCRIPTION
Reads the one input of every script: the azurelocal-toolkit infrastructure.yml, schema 5 (Read-ZtpInfrastructure). Any
other file stops the run with exit code 2 (an input error). The reader validates the file (the toolkit's
Test-AzlInfrastructure when the toolkit is found, always followed by ZTP's own checks) and maps the schema 5 keys
ZTP reads onto the internal keys below, so every script reads one shape; every message names the schema 5 key
(ConvertTo-ZtpSchema5Message). docs/environment-file.md lists the schema 5 keys, docs/infrastructure-schema-5.md the
mapping. Secrets stay secret references in the file and are read only through the toolkit's one resolver,
scripts/common/secrets/AzlSecret.psm1 (Import-ZtpSecretResolver, Get-ZtpSecret, Get-ZtpBmcCredential). Nothing here talks
to Azure or to a node, and nothing prompts.

The internal keys (in memory only; no file is written in this shape):
    cluster_nodes[].name, .ip_address, .mac_address (the management port), .service_tag, .idrac_ip
    cluster_nodes[].adapter_name, .arc_machine_name   (optional; the Arc name defaults to the node name)
    cluster_nodes[].maintenance_address               (optional; where the Device stage reaches the maintenance environment)
    azure_identity.azure_tenant_id
    network_intents.management.subnet, .gateway, .dns_servers
    network_intents.management.ip_assignment, .vlan_id   (optional; static, dhcp_reservation, dhcp or preconfigured;
                                                          default static)
    network_intents.management.static_method             (optional; device (default) or site; who sets a static
                                                          address: the Device stage by MAC, with the site Automatic and
                                                          no Manual adapter in the claim, or Microsoft's OS install from
                                                          the site's Manual setting and the claim)
    network_intents.management.site_ip_range.start, .end (optional; the site's Manual range with static_method site;
                                                          default the nodes' range)
    network_intents.management.provisioning_dhcp_range.start, .end (optional; where the Device stage scans for the
                                                          maintenance environment of a node without maintenance_address;
                                                          default the management subnet)
    network_intents.management.provisioning_network      (optional; dhcp or static; how the maintenance environment
                                                          reaches Azure: dhcp, DHCP on the management network
                                                          (Mode A or B); static, none there (Mode C: another port
                                                          with role provisioning must have DHCP))
    network_intents.outbound.path                        (optional; direct (default), proxy, arc_gateway,
                                                          proxy_arc_gateway or private_path: how the machines reach
                                                          Azure. Schema 5: scenario.outbound_path. ZTP supports the Arc
                                                          gateway paths)
    network_intents.outbound.proxy.url, .bypass          (with path proxy or proxy_arc_gateway; schema 5
                                                          networking.outbound.proxy: the site connectivity is Proxy and
                                                          the Device stage sends the URL and bypass list to each
                                                          maintenance environment)
    network_intents.outbound.arc_gateway.name, .resource_group  (required name with arc_gateway and proxy_arc_gateway,
                                                          optional with private_path; schema 5
                                                          networking.outbound.arc_gateway. The Arc gateway resource ID is
                                                          built from them at run time (Get-ZtpArcGatewayResourceId) and
                                                          goes to each edge machine as arcGatewayResourceId)
    network_intents.outbound.private_path.firewall_private_ip, .firewall_port, .proxy_bypass  (with path private_path;
                                                          schema 5 networking.outbound.private_path: the Azure Firewall
                                                          explicit proxy is the machines' proxy server)
    hardware.bios, cluster_nodes[].bios                  (optional; BIOS attribute -> string value: the machine's final
                                                          state, set by the Boot stage)
    hardware.bios_during_provisioning, cluster_nodes[].bios_during_provisioning (optional; temporary values for the
                                                          install only: Boot applies them over hardware.bios, Restore sets
                                                          each back to hardware.bios or the value saved before Boot)
    hardware.vendor                                       (picks config/oem/<vendor>.json)
    azure_resources.location
    site.name
    ztp.subscription_id, .resource_group
    ztp.site_name, .time_zone, .provisioning_iso, .os_version, .share_name
    ztp.share_host or ztp.share_host_adapter
    ztp.admin_secret.subscription_id, .resource_group, .vault, .name, .username  (keyvault:// only: Azure reads the
                                                          provisioning administrator password from the vault itself)
    ztp.bmc_secret.username, .password                  (hardware.bmc: secret references; the user name may be the name)
    ztp.maintenance_password_secret (optional secret reference: keyvault://, env://, file:// or command://)
    ztp.tags (optional mapping), ztp.azl_rp_object_id (optional GUID)
    Optional, each with the default ZTP always used (schema 5.4 names them provisioning.simplified.*): ztp.isolate_san_adapters,
    ztp.enable_embedded_nics (BIOS actions derived from the inventory: see Get-ZtpDerivedBios), ztp.create_resource_group, ztp.configuration_name,
    ztp.managed_resource_group_name, ztp.apply_site_settings, ztp.use_key_vault_configuration, ztp.assign_provisioning_roles,
    ztp.assign_hci_rp_role, ztp.network_kind, ztp.ntp.{configuration,server,alternate_server}, ztp.site_mode, ztp.deployment_name,
    ztp.skip_azure_check, ztp.include_preview, ztp.max_train, ztp.retry_provision_os, ztp.keep_share, ztp.share_account_name,
    ztp.usb_image.{size_gb,name_prefix}, ztp.maintenance_environment.{port,username}, ztp.timeouts.*, ztp.rfs_write_attribute,
    ztp.verify_bmc_certificate. cluster_nodes[].san.hbas[].{slot,type} and cluster_nodes[].network_adapters[].slot feed the
    derived BIOS plan.
    ztp.media_path      downloads, images, vouchers and run state  (default %ProgramData%\AzureLocalZtp\<site_name>\media)
    ztp.evidence_path   the event log, change logs and run logs    (default %ProgramData%\AzureLocalZtp\<site_name>\evidence)
    Neither may be inside a git working tree: Resolve-ZtpDataPath refuses one, and creates the folder.
ZTP reads hardware.sbe only in its last stage (SBE and drivers), through the toolkit (Invoke-ZtpSbeAndDrivers.ps1), so it is not mapped
here. identity.local_admin (the deployment admin), networking.ntp_servers and the other ports' settings are OS configuration:
they may stay in the file and are ignored.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function New-ZtpInputError {
    <#
    .SYNOPSIS
    An input problem: an exception whose Data['ZtpExit'] is 2. The scripts turn it into exit code 2.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an exception object only.')]
    [CmdletBinding()]
    [OutputType([System.ArgumentException])]
    param([Parameter(Mandatory)][string]$Message)
    $e = [System.ArgumentException]::new($Message)
    $e.Data['ZtpExit'] = 2
    return $e
}

function Read-ZtpEnvironmentFile {
    <#
    .SYNOPSIS
    Parses a YAML file into an ordered dictionary, or throws one clear input error (exit code 2). Read-ZtpInfrastructure
    is the reader the scripts use; this is its first step.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (New-ZtpInputError "The infrastructure file '$Path' doesn't exist. Pass -InfrastructureFile with the path of your infrastructure.yml (schema 5).") }
    $full = (Resolve-Path -LiteralPath $Path).Path
    $text = [IO.File]::ReadAllText($full)
    if ([string]::IsNullOrWhiteSpace($text)) { throw (New-ZtpInputError "The infrastructure file '$full' is empty.") }
    try { $parsed = ConvertFrom-Yaml $text -Ordered }
    catch { throw (New-ZtpInputError "The infrastructure file '$full' isn't valid YAML: $($_.Exception.Message)") }
    if ($parsed -isnot [System.Collections.IDictionary]) { throw (New-ZtpInputError "The infrastructure file '$full' must be a YAML mapping of keys at the top level.") }
    return $parsed
}

function Get-ZtpEnvValue {
    # StrictMode-safe dotted read from the parsed environment ('ztp.admin_secret.vault'); a missing key gives $null.
    [CmdletBinding()]
    param([AllowNull()][object]$Environment, [Parameter(Mandatory)][string]$Path)
    $current = $Environment
    foreach ($part in $Path.Split('.')) {
        if ($current -is [System.Collections.IDictionary] -and $current.Contains($part)) { $current = $current[$part] }
        else { return $null }
    }
    return , $current
}

function Test-ZtpEnvironment {
    <#
    .SYNOPSIS
    Returns every problem found in the parsed infrastructure file as a string; no output means it is valid. Checks every
    key Invoke-ZtpEnvironment.ps1 reads, and nothing else.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $problems = [System.Collections.Generic.List[string]]::new()
    $isText = { param($v) $null -ne $v -and $v -isnot [System.Collections.IDictionary] -and $v -isnot [System.Collections.IList] -and -not [string]::IsNullOrWhiteSpace([string]$v) }
    $isIp = { param($v) $ip = [ipaddress]::None; $v -is [string] -and $v -match '^\d{1,3}(\.\d{1,3}){3}$' -and [ipaddress]::TryParse($v, [ref]$ip) }
    $isGuid = { param($v) $guid = [guid]::Empty; $null -ne $v -and [guid]::TryParse([string]$v, [ref]$guid) }
    # Kind: text | guid | ip | cidr | mac | textlist | iplist
    $check = {
        param([object]$Root, [string]$Path, [string]$Label, [string]$Kind, [switch]$Optional)
        $v = Get-ZtpEnvValue -Environment $Root -Path $Path
        if ($null -eq $v -or ($v -is [string] -and -not $v.Trim())) {
            if (-not $Optional) { $problems.Add("$Label is required.") }
            return
        }
        switch ($Kind) {
            'text' { if (-not (& $isText $v)) { $problems.Add("$Label must be a single value.") } }
            'guid' { if (-not (& $isGuid $v)) { $problems.Add("$Label must be a GUID.") } }
            'ip' { if (-not (& $isIp ([string]$v))) { $problems.Add("$Label must be an IPv4 address, not '$v'.") } }
            'cidr' {
                $parts = ([string]$v) -split '/'
                $prefix = 0
                if ($parts.Count -ne 2 -or -not (& $isIp $parts[0]) -or -not [int]::TryParse($parts[1], [ref]$prefix) -or [int]$parts[1] -lt 1 -or [int]$parts[1] -gt 32) {
                    $problems.Add("$Label must be an IPv4 subnet such as 192.0.2.0/24, not '$v'.")
                }
            }
            'mac' { if (([string]$v) -notmatch '^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$') { $problems.Add("$Label must be a MAC address such as AA:BB:CC:DD:EE:FF, not '$v'.") } }
            'textlist' {
                $items = @($v)
                if ($v -isnot [System.Collections.IList] -or $items.Count -eq 0 -or @($items | Where-Object { -not (& $isText $_) }).Count) { $problems.Add("$Label must be a non-empty list of values.") }
            }
            'iplist' {
                $items = @($v)
                if ($v -isnot [System.Collections.IList] -or $items.Count -eq 0) { $problems.Add("$Label must be a non-empty list of IPv4 addresses.") }
                else { foreach ($i in $items) { if (-not (& $isIp ([string]$i))) { $problems.Add("$Label has '$i', which isn't an IPv4 address.") } } }
            }
        }
    }

    # BIOS attributes: a mapping of attribute names to string values (quote numbers and words YAML reads as booleans).
    $checkBios = {
        param([object]$Bios, [string]$Label)
        if ($null -eq $Bios) { return }
        if ($Bios -isnot [System.Collections.IDictionary]) { $problems.Add("$Label must be a mapping of BIOS attribute names to values."); return }
        foreach ($k in $Bios.Keys) {
            if ([string]$k -notmatch '^[A-Za-z0-9_.\[\]-]{1,128}$') { $problems.Add("$Label has '$k', which isn't a BIOS attribute name.") }
            if ($Bios[$k] -isnot [string]) { $problems.Add("$Label.$k must be a string; quote it ('$($Bios[$k])').") }
        }
    }
    & $checkBios (Get-ZtpEnvValue -Environment $Environment -Path 'hardware.bios') 'hardware.bios'
    & $checkBios (Get-ZtpEnvValue -Environment $Environment -Path 'hardware.bios_during_provisioning') 'hardware.bios_during_provisioning'

    # The optional settings (schema 5.4): a wrong type or a value out of range is named before anything runs.
    foreach ($k in 'isolate_san_adapters', 'enable_embedded_nics', 'create_resource_group', 'apply_site_settings', 'use_key_vault_configuration', 'assign_provisioning_roles', 'assign_hci_rp_role', 'skip_azure_check', 'include_preview', 'retry_provision_os', 'keep_share', 'rfs_write_attribute', 'verify_bmc_certificate') {
        $v = Get-ZtpEnvValue -Environment $Environment -Path "ztp.$k"
        if ($null -ne $v) { try { $null = ConvertTo-ZtpBoolean $v "ztp.$k" } catch { $problems.Add($_.Exception.Message) } }
    }
    foreach ($spec in @(
            @{ Path = 'ztp.network_kind'; Values = 'LAN', 'WLAN' }
            @{ Path = 'ztp.site_mode'; Values = 'Auto', 'Create', 'Reuse' }
            @{ Path = 'ztp.ntp.configuration'; Values = 'Automatic', 'Manual' })) {
        $v = Get-ZtpEnvValue -Environment $Environment -Path $spec.Path
        if ($null -ne $v -and "$v" -ne '' -and [string]$v -cnotin $spec.Values) { $problems.Add("$($spec.Path) must be $($spec.Values -join ', ') (case matters), not '$v'.") }
    }
    foreach ($spec in @(
            @{ Path = 'ztp.configuration_name'; Pattern = '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$' }
            @{ Path = 'ztp.managed_resource_group_name'; Pattern = '^$|^[A-Za-z0-9._()-]{1,89}[A-Za-z0-9_()-]$' }
            @{ Path = 'ztp.deployment_name'; Pattern = '^[A-Za-z0-9._()-]{1,64}$' }
            @{ Path = 'ztp.share_account_name'; Pattern = '^[A-Za-z0-9][A-Za-z0-9_-]{0,19}$' }
            @{ Path = 'ztp.usb_image.name_prefix'; Pattern = '^[A-Za-z0-9._-]{0,40}$' }
            @{ Path = 'ztp.max_train'; Pattern = '^$|^[0-9]{4}$' })) {
        $v = Get-ZtpEnvValue -Environment $Environment -Path $spec.Path
        if ($null -ne $v -and ($v -isnot [string] -and $v -isnot [int] -or [string]$v -notmatch $spec.Pattern)) { $problems.Add("$($spec.Path) '$v' isn't valid (pattern $($spec.Pattern)).") }
    }
    foreach ($spec in @(
            @{ Path = 'ztp.usb_image.size_gb'; Min = 2; Max = 128 }
            @{ Path = 'ztp.maintenance_environment.port'; Min = 1; Max = 65535 }
            @{ Path = 'ztp.timeouts.bootstrap_minutes'; Min = 1; Max = 1440 }
            @{ Path = 'ztp.timeouts.bootstrap_voucher_minutes'; Min = 1; Max = 1440 }
            @{ Path = 'ztp.timeouts.bootstrap_stall_minutes'; Min = 1; Max = 240 }
            @{ Path = 'ztp.timeouts.voucher_wait_minutes'; Min = 0; Max = 1440 }
            @{ Path = 'ztp.timeouts.device_minutes'; Min = 0; Max = 1440 }
            @{ Path = 'ztp.timeouts.ready_minutes'; Min = 0; Max = 1440 }
            @{ Path = 'ztp.timeouts.network_minutes'; Min = 0; Max = 1440 }
            @{ Path = 'ztp.timeouts.adapters_minutes'; Min = 0; Max = 240 }
            @{ Path = 'ztp.timeouts.restore_settle_minutes'; Min = 0; Max = 120 }
            @{ Path = 'ztp.timeouts.bios_minutes'; Min = 1; Max = 240 }
            @{ Path = 'ztp.timeouts.poll_interval_seconds'; Min = 0; Max = 3600 })) {
        $v = Get-ZtpEnvValue -Environment $Environment -Path $spec.Path
        $number = 0
        if ($null -ne $v -and ($v -is [bool] -or -not [int]::TryParse([string]$v, [ref]$number) -or $number -lt $spec.Min -or $number -gt $spec.Max)) { $problems.Add("$($spec.Path) must be a whole number from $($spec.Min) to $($spec.Max), not '$v'.") }
    }
    $maintenanceUser = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.maintenance_environment.username'
    if ($null -ne $maintenanceUser -and -not (& $isText $maintenanceUser)) { $problems.Add('ztp.maintenance_environment.username must be a single value.') }
    $ntpMode = [string](Get-ZtpEnvValue -Environment $Environment -Path 'ztp.ntp.configuration')
    if ($ntpMode -eq 'Manual' -and -not (Get-ZtpEnvValue -Environment $Environment -Path 'ztp.ntp.server')) { $problems.Add('ztp.ntp.server is required when ztp.ntp.configuration is Manual.') }

    $nodes = Get-ZtpEnvValue -Environment $Environment -Path 'cluster_nodes'
    if ($nodes -isnot [System.Collections.IList] -or @($nodes).Count -eq 0) { $problems.Add('cluster_nodes is required: a list with one entry per node.') }
    else {
        $seen = @{}
        $index = 0
        foreach ($n in @($nodes)) {
            $name = [string](Get-ZtpEnvValue -Environment $n -Path 'name')
            $label = if ($name) { "cluster_nodes[$index] ($name)" } else { "cluster_nodes[$index]" }
            if ($n -isnot [System.Collections.IDictionary]) { $problems.Add("$label must be a mapping with name, ip_address and mac_address."); $index++; continue }
            & $check $n 'name' "$label.name" 'text'
            if ($name) { if ($seen.ContainsKey($name.ToLowerInvariant())) { $problems.Add("$label.name '$name' is used twice.") } else { $seen[$name.ToLowerInvariant()] = $true } }
            # A static address needs ip_address; Mode A (dhcp_reservation), dhcp and preconfigured can go without (nothing to compare).
            & $check $n 'ip_address' "$label.ip_address" 'ip' -Optional:((Get-ZtpManagementAssignment -Environment $Environment -Node $n) -ne 'static')
            & $check $n 'mac_address' "$label.mac_address" 'mac'
            & $check $n 'adapter_name' "$label.adapter_name" 'text' -Optional
            & $check $n 'arc_machine_name' "$label.arc_machine_name" 'text' -Optional
            $arcName = [string](Get-ZtpEnvValue -Environment $n -Path 'arc_machine_name')
            # Microsoft.HybridCompute/machines name rule: 1-54 characters, letters, digits, '-', '_' and '.', not ending in '.'.
            if ($arcName -and ($arcName -notmatch '^[A-Za-z0-9_.-]{1,54}$' -or $arcName.EndsWith('.'))) { $problems.Add("$label.arc_machine_name '$arcName' isn't a valid Arc machine name (1-54 letters, digits, '-', '_', '.').") }
            & $check $n 'service_tag' "$label.service_tag" 'text'
            & $check $n 'idrac_ip' "$label.idrac_ip" 'ip'
            # Where the Device stage reaches the maintenance environment's REST service (without it, the stage scans for it).
            & $check $n 'maintenance_address' "$label.maintenance_address" 'ip' -Optional
            & $checkBios (Get-ZtpEnvValue -Environment $n -Path 'bios') "$label.bios"
            & $checkBios (Get-ZtpEnvValue -Environment $n -Path 'bios_during_provisioning') "$label.bios_during_provisioning"
            $nodeMode = Get-ZtpEnvValue -Environment $n -Path 'ip_assignment'
            if ($null -ne $nodeMode -and [string]$nodeMode -notin 'static', 'dhcp_reservation', 'dhcp', 'preconfigured') { $problems.Add("$label.ip_assignment must be static, dhcp_reservation, dhcp or preconfigured, not '$nodeMode'.") }
            # The BIOS actions ZTP derives from the inventory: an unknown slot label, a slot shared with a network port, a vendor
            # without a mapping. Named here, so the run stops before it touches the hardware.
            foreach ($derivedProblem in @((Get-ZtpDerivedBios -Environment $Environment -Node $n -Index $index).Problems)) { $problems.Add($derivedProblem) }
            $index++
        }
    }

    & $check $Environment 'azure_identity.azure_tenant_id' 'azure_identity.azure_tenant_id' 'guid'
    & $check $Environment 'network_intents.management.subnet' 'network_intents.management.subnet' 'cidr'
    & $check $Environment 'network_intents.management.gateway' 'network_intents.management.gateway' 'ip'
    & $check $Environment 'network_intents.management.dns_servers' 'network_intents.management.dns_servers' 'iplist'
    $mode = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.ip_assignment'
    if ($null -ne $mode -and [string]$mode -notin 'static', 'dhcp_reservation', 'dhcp', 'preconfigured') { $problems.Add("network_intents.management.ip_assignment must be static, dhcp_reservation, dhcp or preconfigured, not '$mode'.") }
    $vlan = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.vlan_id'
    $vlanNumber = 0
    if ($null -ne $vlan -and (-not [int]::TryParse([string]$vlan, [ref]$vlanNumber) -or $vlanNumber -lt 0 -or $vlanNumber -gt 4094)) { $problems.Add("network_intents.management.vlan_id must be 0-4094, not '$vlan'.") }
    # The site's network setting: with static addresses, a Manual range that holds every node's address.
    $subnetText = [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.subnet')
    $subnetOk = $subnetText -match '^\d{1,3}(\.\d{1,3}){3}/([1-9]|[12]\d|3[0-2])$' -and (& $isIp ($subnetText -split '/')[0])
    $range = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.site_ip_range'
    $rangeOk = $false
    if ($null -ne $range) {
        if ($range -isnot [System.Collections.IDictionary]) { $problems.Add('network_intents.management.site_ip_range must be a mapping with start and end.') }
        else {
            & $check $range 'start' 'network_intents.management.site_ip_range.start' 'ip'
            & $check $range 'end' 'network_intents.management.site_ip_range.end' 'ip'
            if ((& $isIp ([string]$range['start'])) -and (& $isIp ([string]$range['end']))) {
                if ((ConvertTo-ZtpIpNumber $range['start']) -gt (ConvertTo-ZtpIpNumber $range['end'])) { $problems.Add("network_intents.management.site_ip_range starts at $($range['start']), after its end $($range['end']).") }
                elseif ($subnetOk -and -not ((Test-ZtpAddressInSubnet $range['start'] $subnetText) -and (Test-ZtpAddressInSubnet $range['end'] $subnetText))) { $problems.Add("network_intents.management.site_ip_range $($range['start'])-$($range['end']) isn't inside network_intents.management.subnet $subnetText.") }
                else { $rangeOk = $true }
            }
        }
    }
    $nodeValue = Get-ZtpEnvValue -Environment $Environment -Path 'cluster_nodes'
    $nodeList = @(@($nodeValue) | Where-Object { $_ -is [System.Collections.IDictionary] })
    $i = 0
    foreach ($n in $nodeList) {
        if ((Get-ZtpManagementAssignment -Environment $Environment -Node $n) -eq 'static') {
            $ip = [string]$n['ip_address']
            if (& $isIp $ip) {
                if ($subnetOk -and -not (Test-ZtpAddressInSubnet $ip $subnetText)) { $problems.Add("cluster_nodes[$i] ($($n['name'])).ip_address $ip isn't in network_intents.management.subnet $subnetText.") }
                elseif ($rangeOk -and (Get-ZtpStaticMethod -Environment $Environment) -eq 'site' -and ((ConvertTo-ZtpIpNumber $ip) -lt (ConvertTo-ZtpIpNumber $range['start']) -or (ConvertTo-ZtpIpNumber $ip) -gt (ConvertTo-ZtpIpNumber $range['end']))) {
                    $problems.Add("cluster_nodes[$i] ($($n['name'])).ip_address $ip is outside network_intents.management.site_ip_range $($range['start'])-$($range['end']); with ip_assignment static every node address is in the site range.")
                }
            }
        }
        $i++
    }
    $provisioning = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.provisioning_network'
    if ($null -ne $provisioning -and [string]$provisioning -notin 'dhcp', 'static') { $problems.Add("network_intents.management.provisioning_network must be dhcp or static, not '$provisioning'.") }
    # Who sets a static management address: the Device stage by MAC (device, the default), or Microsoft's OS install from
    # the site's Manual setting and the claim's Manual adapter (site, for environments without the Device stage).
    $method = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.static_method'
    if ($null -ne $method -and "$method" -ne '' -and ([string]$method).ToLowerInvariant() -notin 'device', 'site') { $problems.Add("network_intents.management.static_method must be device or site, not '$method'.") }
    # How the machines reach Azure: direct, proxy, or one of the Arc gateway paths (arc_gateway, proxy_arc_gateway, private_path).
    # ZTP supports the Arc gateway (Learn: Register Azure Local with Azure Arc using Arc gateway, 2506 and later; DC-025). The
    # gateway is named by networking.outbound.arc_gateway.name and .resource_group; its resource ID is built at run time.
    $outPath = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.path'
    if ($null -ne $outPath -and "$outPath" -ne '') {
        if ([string]$outPath -cnotin 'direct', 'proxy', 'arc_gateway', 'proxy_arc_gateway', 'private_path') { $problems.Add("network_intents.outbound.path must be direct, proxy, arc_gateway, proxy_arc_gateway or private_path (case matters), not '$outPath'.") }
    }
    if ([string]$outPath -cin 'arc_gateway', 'proxy_arc_gateway') {
        $gatewayName = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.arc_gateway.name'
        if (-not (& $isText $gatewayName)) { $problems.Add("network_intents.outbound.arc_gateway.name is required when network_intents.outbound.path is $outPath.") }
    }
    $gatewayName = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.arc_gateway.name'
    if ((& $isText $gatewayName) -and [string]$gatewayName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,89}$') { $problems.Add("network_intents.outbound.arc_gateway.name '$gatewayName' isn't an Azure resource name.") }
    $gatewayGroup = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.arc_gateway.resource_group'
    if ($null -ne $gatewayGroup -and "$gatewayGroup" -ne '' -and [string]$gatewayGroup -notmatch '^[-\w\._\(\)]{1,90}$') { $problems.Add("network_intents.outbound.arc_gateway.resource_group '$gatewayGroup' isn't an Azure resource group name.") }
    if ([string]$outPath -ceq 'private_path') {
        # The Azure Firewall explicit proxy is the machines' proxy server on this path, so the maintenance environment gets it as one.
        $firewallIp = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.firewall_private_ip'
        $firewallPort = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.firewall_port'
        $privateBypass = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.proxy_bypass'
        if ($privateBypass -isnot [System.Collections.IList] -or @($privateBypass).Count -eq 0) { $problems.Add('network_intents.outbound.private_path.proxy_bypass must be a non-empty list when network_intents.outbound.path is private_path (the maintenance environment needs at least one entry with a proxy URL).') }
        if (-not (& $isIp ([string]$firewallIp))) { $problems.Add('network_intents.outbound.private_path.firewall_private_ip is required when network_intents.outbound.path is private_path: the Azure Firewall explicit proxy is the machines'' proxy server.') }
        if ($null -eq $firewallPort -or "$firewallPort" -notmatch '^\d{1,5}$' -or [int]$firewallPort -lt 1 -or [int]$firewallPort -gt 65535) { $problems.Add('network_intents.outbound.private_path.firewall_port is required when network_intents.outbound.path is private_path (1 to 65535).') }
    }
    if ([string]$outPath -cin 'proxy', 'proxy_arc_gateway') {
        # Learn (Register Azure Local with Azure Arc, and Decision 10 of the network considerations): a plain proxy, no PAC file,
        # no credentials, no .local domain; the bypass list holds each machine's address and NetBIOS name, the cluster's, and
        # the infrastructure addresses, with localhost instead of <local> and wildcards instead of CIDR.
        $proxyUrl = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.proxy.url'
        if (-not (& $isText $proxyUrl)) { $problems.Add('network_intents.outbound.proxy.url is required when network_intents.outbound.path is '+$outPath+'.') }
        elseif ([string]$proxyUrl -notmatch '^https?://[A-Za-z0-9.-]+(:\d{1,5})?/?$') { $problems.Add("network_intents.outbound.proxy.url must be http://<host>:<port> (or https://), a plain proxy without credentials, path or PAC file, not '$proxyUrl'.") }
        elseif (([uri][string]$proxyUrl).Host -like '*.local') { $problems.Add("network_intents.outbound.proxy.url '$proxyUrl' is in a .local domain, which Azure Local doesn't support for the proxy.") }
        $bypass = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.proxy.bypass'
        if ($bypass -isnot [System.Collections.IList] -or @($bypass).Count -eq 0 -or @($bypass | Where-Object { -not (& $isText $_) }).Count) {
            $problems.Add('network_intents.outbound.proxy.bypass must be a non-empty list when network_intents.outbound.path is ' + $outPath + ': each machine''s address and NetBIOS name, the cluster''s, and the infrastructure addresses (the maintenance environment needs at least one entry with a proxy URL).')
        }
        else {
            foreach ($b in @($bypass)) {
                $t = ([string]$b).Trim()
                if ($t -eq '<local>') { $problems.Add('network_intents.outbound.proxy.bypass has <local>; use localhost.') }
                elseif ($t.Contains('/')) { $problems.Add("network_intents.outbound.proxy.bypass has '$t'; CIDR isn't supported, use a wildcard such as 192.0.2.*.") }
                elseif ($t -match '[,;\s]') { $problems.Add("network_intents.outbound.proxy.bypass has '$t'; give one name or address per list entry.") }
            }
        }
    }
    # Where the Device stage scans for a maintenance environment it has no address for (the DHCP pool of the provisioning network).
    $scan = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.provisioning_dhcp_range'
    if ($null -ne $scan) {
        if ($scan -isnot [System.Collections.IDictionary]) { $problems.Add('network_intents.management.provisioning_dhcp_range must be a mapping with start and end.') }
        else {
            & $check $scan 'start' 'network_intents.management.provisioning_dhcp_range.start' 'ip'
            & $check $scan 'end' 'network_intents.management.provisioning_dhcp_range.end' 'ip'
            if ((& $isIp ([string]$scan['start'])) -and (& $isIp ([string]$scan['end']))) {
                $size = (ConvertTo-ZtpIpNumber $scan['end']) - (ConvertTo-ZtpIpNumber $scan['start'])
                if ($size -lt 0) { $problems.Add("network_intents.management.provisioning_dhcp_range starts at $($scan['start']), after its end $($scan['end']).") }
                elseif ($size -ge 4096) { $problems.Add("network_intents.management.provisioning_dhcp_range $($scan['start'])-$($scan['end']) has more than 4096 addresses; narrow it to the DHCP pool.") }
            }
        }
    }
    # Static node addresses: unique, and not inside the provisioning DHCP pool (the pool would lease them to another device).
    $scanLow = $null; $scanHigh = $null
    if ($scan -is [System.Collections.IDictionary] -and (& $isIp ([string]$scan['start'])) -and (& $isIp ([string]$scan['end']))) { $scanLow = ConvertTo-ZtpIpNumber $scan['start']; $scanHigh = ConvertTo-ZtpIpNumber $scan['end'] }
    $seenIp = @{}
    $nodeIndex = 0
    foreach ($n in $nodeList) {
        if ((Get-ZtpManagementAssignment -Environment $Environment -Node $n) -eq 'static' -and (& $isIp ([string]$n['ip_address']))) {
            $ip = [string]$n['ip_address']
            if ($seenIp.ContainsKey($ip)) { $problems.Add("cluster_nodes[$nodeIndex] ($($n['name'])).ip_address $ip is also the address of $($seenIp[$ip]); every node needs its own.") } else { $seenIp[$ip] = "cluster_nodes[$nodeIndex] ($($n['name']))" }
            if ($null -ne $scanLow -and (ConvertTo-ZtpIpNumber $ip) -ge $scanLow -and (ConvertTo-ZtpIpNumber $ip) -le $scanHigh) {
                $problems.Add("cluster_nodes[$nodeIndex] ($($n['name'])).ip_address $ip is inside network_intents.management.provisioning_dhcp_range $($scan['start'])-$($scan['end']), where it could be leased to another device. Use an address outside the pool.")
            }
        }
        $nodeIndex++
    }
    & $check $Environment 'hardware.vendor' 'hardware.vendor' 'text'
    & $check $Environment 'ztp.subscription_id' 'ztp.subscription_id' 'guid'
    & $check $Environment 'ztp.resource_group' 'ztp.resource_group' 'text'
    & $check $Environment 'ztp.admin_secret.subscription_id' 'ztp.admin_secret.subscription_id' 'guid'
    foreach ($k in 'vault', 'name', 'username') { & $check $Environment "ztp.admin_secret.$k" "ztp.admin_secret.$k" 'text' }
    foreach ($k in 'media_path', 'evidence_path') {
        & $check $Environment "ztp.$k" "ztp.$k" 'text' -Optional
        $p = Get-ZtpEnvValue -Environment $Environment -Path "ztp.$k"
        if ($p -is [string] -and $p.Trim()) {
            if (-not [IO.Path]::IsPathFullyQualified($p)) { $problems.Add("ztp.$k must be a full path such as D:\Data\azl-ztp\site\$($k -replace '_path$'), not '$p'.") }
            else {
                $repo = Find-ZtpGitWorkTree -Path $p
                if ($repo) { $problems.Add("ztp.$k '$p' is inside the git working tree $repo; run data must stay out of repositories.") }
            }
        }
    }

    & $check $Environment 'azure_resources.location' 'azure_resources.location' 'text'
    & $check $Environment 'site.name' 'site.name' 'text'
    foreach ($k in 'site_name', 'time_zone', 'provisioning_iso', 'os_version', 'share_name') { & $check $Environment "ztp.$k" "ztp.$k" 'text' }
    $shareHost = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.share_host'
    $shareAdapter = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.share_host_adapter'
    if (-not $shareHost -and -not $shareAdapter) { $problems.Add('ztp.share_host or ztp.share_host_adapter is required: the address the BMCs reach this server on.') }
    elseif ($shareHost) { & $check $Environment 'ztp.share_host' 'ztp.share_host' 'ip' }
    & $check $Environment 'ztp.admin_secret.resource_group' 'ztp.admin_secret.resource_group' 'text'
    # The BMC login (hardware.bmc): the password is a secret reference, the user name a secret reference or the name itself.
    # The toolkit's resolver reads them at run time; a reference's exact form is its check.
    & $check $Environment 'ztp.bmc_secret.username' 'ztp.bmc_secret.username' 'text'
    & $check $Environment 'ztp.bmc_secret.password' 'ztp.bmc_secret.password' 'text'
    $bmcPassword = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.bmc_secret.password'
    if ((& $isText $bmcPassword) -and -not (Test-ZtpSecretReferenceForm -Value $bmcPassword)) { $problems.Add('ztp.bmc_secret.password must be a secret reference (keyvault://<vault>/<secret>, env://<VARIABLE>, file://<name> or command://<name>), never the password itself.') }
    & $check $Environment 'ztp.azl_rp_object_id' 'ztp.azl_rp_object_id' 'guid' -Optional
    $tags = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.tags'
    if ($null -ne $tags -and $tags -isnot [System.Collections.IDictionary]) { $problems.Add('ztp.tags must be a mapping of tag names to values.') }
    # The maintenance environment's edgeuser password: preset in the image and used by the Device stage. Default Password1.
    $edge = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.maintenance_password_secret'
    if ($null -ne $edge -and "$edge" -ne '' -and -not (Test-ZtpSecretReferenceForm -Value $edge)) { $problems.Add('ztp.maintenance_password_secret must be a secret reference (keyvault://<vault>/<secret>, env://<VARIABLE>, file://<name> or command://<name>).') }
    return $problems.ToArray()
}

function Test-ZtpSecretReferenceForm {
    <#
    .SYNOPSIS
    True when a value is written as a secret reference of one of the toolkit resolver's four providers (keyvault://, env://,
    file://, command://). Only the scheme is checked here; the resolver checks the rest when it reads the secret.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$Value)
    return ($Value -is [string] -and $Value -match '^(?i)(keyvault|env|file|command)://\S+$')
}

function Assert-ZtpEnvironment {
    <#
    .SYNOPSIS
    Throws one message naming every problem in the infrastructure file, in the schema 5 key paths the operator wrote.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment,
        [string]$Source = 'The infrastructure file'
    )
    # The validator's findings (Read-ZtpInfrastructure) first, then ZTP's key check, in schema 5 paths.
    $problems = @(Test-ZtpEnvironment -Environment $Environment | ForEach-Object { ConvertTo-ZtpSchema5Message -Message $_ })
    $warnings = @(Get-ZtpEnvironmentWarning -Environment $Environment | ForEach-Object { ConvertTo-ZtpSchema5Message -Message $_ })
    $origin = $Environment['_source']
    if ($origin -is [System.Collections.IDictionary]) {
        $problems = @(@($origin['problems']) + $problems | Where-Object { $_ } | Select-Object -Unique)
        $warnings = @(@($origin['warnings']) + $warnings | Where-Object { $_ })
        $Source = "$Source (schema $($origin['schema_version']), checked by $($origin['validator']))"
    }
    else { $problems = @($problems | Select-Object -Unique) }
    if ($problems.Count) {
        throw "$Source is invalid ($($problems.Count) problem$(if ($problems.Count -ne 1) { 's' })):`n  - $($problems -join "`n  - ")"
    }
    foreach ($w in $warnings) { Write-Warning $w }
    foreach ($n in @(Get-ZtpEnvironmentNote -Environment $Environment)) { Write-Information -MessageData "Note: $n" -InformationAction Continue }
}

function Get-ZtpEnvironmentNote {
    <#
    .SYNOPSIS
    One line per setting a file carries that provisioning accepts and ignores, because a later phase owns it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    # Read-ZtpInfrastructure records the keys it ignores in _source.ignored.
    $origin = $Environment['_source']
    if ($origin -isnot [System.Collections.IDictionary]) { return }
    foreach ($k in @($origin['ignored'])) { if ($k) { "$k ignored: read by a later phase." } }
}

function Get-ZtpEnvironmentPort {
    <#
    .SYNOPSIS
    A node's ports from the file, one ordered dictionary each { name, mac_address, roles, ip_assignment, ip_address }:
    cluster_nodes[].network_adapters (mapped from a schema 5 file), else the one management port cluster_nodes[] describes
    (mac_address, adapter_name, ip_address). For the handoff's per-port detail. Nothing assumes a make or a slot: the
    management port is the one with role management.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Node, [System.Collections.IDictionary]$Environment)
    $listed = Get-ZtpEnvValue -Environment $Node -Path 'network_adapters'
    if ($listed) {
        foreach ($p in @($listed)) {
            if ($p -isnot [System.Collections.IDictionary]) { continue }
            $port = [ordered]@{ name = [string]$p['name']; mac_address = [string]$p['mac_address']; roles = @(@($p['roles']) | Where-Object { $_ } | ForEach-Object { [string]$_ }); ip_assignment = [string]$p['ip_assignment']; ip_address = [string]$p['ip_address'] }
            # Where the port is (Embedded, Slot 3): the BIOS plan reads it; nothing else does.
            if ($p['slot']) { $port['slot'] = [string]$p['slot'] }
            if ($p['model']) { $port['model'] = [string]$p['model'] }
            $port
        }
        return
    }
    if (-not $Node['mac_address']) { return }
    $mode = if ($Environment) { Get-ZtpManagementAssignment -Environment $Environment -Node $Node } elseif ($Node['ip_assignment']) { [string]$Node['ip_assignment'] } else { 'static' }
    [ordered]@{ name = [string]$Node['adapter_name']; mac_address = [string]$Node['mac_address']; roles = @('management'); ip_assignment = $mode; ip_address = [string]$Node['ip_address'] }
}

function Test-ZtpProvisioningDhcpPort {
    # True when the node has a port with role provisioning, other than the management port, whose ip_assignment gives it
    # DHCP (dhcp or dhcp_reservation): the maintenance environment's way to Azure in Mode C (no DHCP on the management
    # network). Reads schema 5 network_adapters, raw or mapped (cluster_nodes[].network_adapters).
    param([System.Collections.IDictionary]$Node)
    if (-not $Node) { return $false }
    foreach ($p in @($Node['network_adapters'])) {
        if ($p -isnot [System.Collections.IDictionary]) { continue }
        $roles = @(@($p['roles']) | ForEach-Object { [string]$_ })
        if ('provisioning' -in $roles -and 'management' -notin $roles -and [string]$p['ip_assignment'] -in 'dhcp', 'dhcp_reservation') { return $true }
    }
    return $false
}

function Get-ZtpManagementDhcp {
    <#
    .SYNOPSIS
    Does the node's management port (role management, found by its MAC) take DHCP while the machine is provisioned? That
    tells Mode B (Static with DHCP) from Mode C (Static without management DHCP) for a static address. True when
    network_intents.management.provisioning_network is dhcp (the default) and the management port also has role
    provisioning, or the file lists no ports for the node (one management port, the maintenance environment's way to Azure).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment, [Parameter(Mandatory)][System.Collections.IDictionary]$Node)
    if ([string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.provisioning_network') -eq 'static') { return $false }
    $ports = @(@($Node['network_adapters']) | Where-Object { $_ -is [System.Collections.IDictionary] })
    $owner = @($ports | Where-Object { 'management' -in @($_['roles']) -and [string]$_['ip_assignment'] -notin '', 'none' }) | Select-Object -First 1
    if (-not $owner) { return $true }
    return ('provisioning' -in @($owner['roles']))
}

function Test-ZtpV5ManagementReach {
    <#
    .SYNOPSIS
    Mode C without a way to Azure, in a schema 5 file: a static management port, no DHCP on the management network
    (networking.management.provisioning_network static), and no other port with role provisioning on DHCP. The
    maintenance environment then can't reach Azure (G23). The toolkit's AZL-024 is the same rule; this one runs only when
    the toolkit isn't there, so the run still stops before it touches the hardware.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Data)
    if ([string](Get-ZtpEnvValue -Environment $Data -Path 'networking.management.provisioning_network') -ne 'static') { return }
    $i = 0
    $nodeValue = Get-ZtpEnvValue -Environment $Data -Path 'nodes'
    foreach ($n in @($nodeValue)) {
        if ($n -is [System.Collections.IDictionary]) {
            $port = Get-ZtpV5ManagementPort -Data $Data -Node $n
            if ($port.Count -eq 1 -and $port.Mode -eq 'static' -and -not (Test-ZtpProvisioningDhcpPort -Node $n)) {
                "nodes[$i] ($($n['name'])): Mode C (Static without management DHCP): the maintenance environment can't reach Azure: no DHCP anywhere (G23); give a provisioning port with DHCP (a port with role provisioning and ip_assignment dhcp or dhcp_reservation)."
            }
        }
        $i++
    }
}

function Get-ZtpEnvironmentWarning {
    <#
    .SYNOPSIS
    What in a valid infrastructure file deserves a warning, one string each: settings ZTP accepts but doesn't act on.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $nodeValue = Get-ZtpEnvValue -Environment $Environment -Path 'cluster_nodes'
    $nodes = @(@($nodeValue) | Where-Object { $_ -is [System.Collections.IDictionary] })
    # A static design (networking.management.use_dhcp false) that leaves provisioning_network at its default: ZTP assumes DHCP
    # on the management network while the machines are provisioned (Mode B), so the maintenance environment's way to Azure is
    # a DHCP server the design does not have. Not when every node has a separate provisioning port on DHCP (Mode C).
    $useDhcp = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.use_dhcp'
    $staticDesign = $false
    if ($null -ne $useDhcp -and "$useDhcp" -ne '') { try { $staticDesign = -not (ConvertTo-ZtpBoolean $useDhcp 'networking.management.use_dhcp') } catch { Write-Verbose $_.Exception.Message } }
    if ($staticDesign -and -not [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.provisioning_network') -and
        -not ($nodes.Count -and @($nodes | Where-Object { -not (Test-ZtpProvisioningDhcpPort -Node $_) }).Count -eq 0)) {
        'networking.management.use_dhcp is false (a static design) but networking.management.provisioning_network is not set, so ZTP assumes DHCP on the management network while the machines are provisioned (the default, dhcp). If the site has no DHCP there, set provisioning_network to static and give each node a provisioning port with DHCP; otherwise set it to dhcp to say so.'
    }
    # The toolkit warns about the file itself (AZL-024), for the same reason.
    $origin = $Environment['_source']
    if ($origin -is [System.Collections.IDictionary] -and @($origin['warnings'] | Where-Object { $_ -like 'AZL-024 *' }).Count) { return }
    # Mode C: no DHCP on the management network, but every node has another port with role provisioning on DHCP, which the
    # maintenance environment reaches Azure through. Nothing to warn about.
    if ($nodes.Count -and @($nodes | Where-Object { -not (Test-ZtpProvisioningDhcpPort -Node $_) }).Count -eq 0) { return }
    if ([string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.provisioning_network') -eq 'static') {
        'network_intents.management.provisioning_network is static: the maintenance environment needs a static address to reach Azure before the machine is claimed. Learn documents only the Configurator app for that, and whether the USB image can carry a preset address is an open research item, so ZTP sets nothing for it. Without DHCP on a provisioning port, the machine never reaches Azure and no voucher is written.'
    }
}

function ConvertTo-ZtpIpNumber {
    # 192.0.2.1 -> its 32-bit value, for comparisons. Unsigned arithmetic only.
    param([Parameter(Mandatory)][string]$Address)
    $b = [ipaddress]::Parse($Address).GetAddressBytes()
    return [uint64]$b[0] * 16777216 + [uint64]$b[1] * 65536 + [uint64]$b[2] * 256 + [uint64]$b[3]
}

function Test-ZtpAddressInSubnet {
    # Is 192.0.2.11 inside 192.0.2.0/24?
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Subnet)
    $network, $bits = $Subnet -split '/'
    $size = [uint64]1 -shl (32 - [int]$bits)
    $start = (ConvertTo-ZtpIpNumber $network) - ((ConvertTo-ZtpIpNumber $network) % $size)
    $value = ConvertTo-ZtpIpNumber $Address
    return ($value -ge $start -and $value -lt $start + $size)
}

function Get-ZtpSiteNetwork {
    <#
    .SYNOPSIS
    The site's network setting for simplified provisioning (Microsoft.Edge/configurations/networkConfigurations), from
    the management mode.
    .DESCRIPTION
    static with static_method device (the default): Automatic. The Device stage sets the static address on the port with
    the management MAC before the claim, and the claim carries no Manual adapter: a Manual site makes Microsoft's OS
    install put the static address on the first ready port and ignore the MAC (seen live on a Dell AX-760: a ConnectX
    port), so with Automatic the only static is ZTP's. The Network stage checks it after the install.
    static with static_method site: Manual, with ipv4 { addressRange { startIp, endIp }, defaultGateway, dnsServers,
    subnetMask, vLanId }. The range is network_intents.management.site_ip_range, else the lowest to the highest node
    address. Each edge machine also gets a Manual adapter keyed by MAC in the claim. For environments without the Device
    stage; the Network stage moves the address to the right port after the install.
    dhcp: Automatic. preconfigured: Automatic too: ZTP doesn't manage the address, and the freshly installed OS takes DHCP
    until whatever preconfigures the port does so.
    .OUTPUTS
    IpAssignmentType (Manual or Automatic), Ipv4 (the object for the template's ipv4 parameter; empty for Automatic),
    Range (start-end text, or '').
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $nodeValue = Get-ZtpEnvValue -Environment $Environment -Path 'cluster_nodes'
    $static = @(@($nodeValue) | Where-Object { $_ -is [System.Collections.IDictionary] -and (Get-ZtpManagementAssignment -Environment $Environment -Node $_) -eq 'static' })
    if ($static.Count -eq 0 -or (Get-ZtpStaticMethod -Environment $Environment) -eq 'device') {
        return [pscustomobject]@{ IpAssignmentType = 'Automatic'; Ipv4 = [ordered]@{}; Range = '' }
    }
    $mgmt = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management'
    $range = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.site_ip_range'
    if ($range -is [System.Collections.IDictionary] -and $range['start'] -and $range['end']) { $start = [string]$range['start']; $end = [string]$range['end'] }
    else {
        $addresses = @($static | ForEach-Object { [string]$_['ip_address'] } | Sort-Object { ConvertTo-ZtpIpNumber $_ })
        $start = $addresses[0]; $end = $addresses[-1]
    }
    $vlan = Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.vlan_id'
    $ipv4 = [ordered]@{
        addressRange   = [ordered]@{ startIp = $start; endIp = $end }
        defaultGateway = [string]$mgmt['gateway']
        dnsServers     = @($mgmt['dns_servers'] | ForEach-Object { [string]$_ })
        subnetMask     = ConvertTo-ZtpSubnetMask -PrefixLength ([int](([string]$mgmt['subnet']) -split '/')[1])
        vLanId         = $(if ($null -ne $vlan -and "$vlan" -ne '') { [int]$vlan } else { 0 })
    }
    return [pscustomobject]@{ IpAssignmentType = 'Manual'; Ipv4 = $ipv4; Range = "$start-$end" }
}

function Get-ZtpStaticMethod {
    <#
    .SYNOPSIS
    Who sets a static management address: device (the default; the Device stage, by MAC, before the claim, with the site
    Automatic and no Manual adapter in the claim) or site (Microsoft's OS install, from the site's Manual setting and the
    claim's Manual adapter). network_intents.management.static_method.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $method = [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.static_method')
    if ($method) { return $method.ToLowerInvariant() }
    return 'device'
}

function Get-ZtpOutbound {
    <#
    .SYNOPSIS
    How the machines reach Azure, from network_intents.outbound (schema 5: scenario.outbound_path,
    networking.outbound.proxy, .arc_gateway and .private_path): Path (direct, proxy, arc_gateway, proxy_arc_gateway or
    private_path), the site's ConnectivityType (Public, or Proxy when the path has a proxy), the ProxyUrl and ProxyBypass
    list the Device stage sends to each maintenance environment, and ArcGatewayName and ArcGatewayResourceGroup (empty
    without a gateway; Get-ZtpArcGatewayResourceId builds the resource ID). For private_path the proxy is the Azure Firewall
    explicit proxy, http://<firewall_private_ip>:<firewall_port>. Test-ZtpEnvironment checks the values first; this only reads them.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $path = [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.path')
    if (-not $path) { $path = 'direct' }
    $clean = { param($list) @($list | Where-Object { $null -ne $_ -and ([string]$_).Trim() } | ForEach-Object { ([string]$_).Trim() }) }
    $url = ''
    $bypass = @()
    if ($path -cin 'proxy', 'proxy_arc_gateway') {
        $url = [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.proxy.url')
        $bypass = & $clean (Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.proxy.bypass')
    }
    elseif ($path -ceq 'private_path') {
        $url = "http://$([string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.firewall_private_ip')):$([string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.firewall_port'))"
        $bypass = & $clean (Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.private_path.proxy_bypass')
    }
    $withGateway = $path -cin 'arc_gateway', 'proxy_arc_gateway', 'private_path'
    [pscustomobject]@{
        Path                   = $path
        ConnectivityType       = $(if ($url) { 'Proxy' } else { 'Public' })
        ProxyUrl               = $url
        ProxyBypass            = $bypass
        ArcGatewayName         = $(if ($withGateway) { [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.arc_gateway.name') } else { '' })
        ArcGatewayResourceGroup = $(if ($withGateway) { [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.outbound.arc_gateway.resource_group') } else { '' })
    }
}

function Get-ZtpArcGatewayResourceId {
    <#
    .SYNOPSIS
    The Arc gateway's resource ID, built from the infrastructure file's gateway name and resource group and the subscription
    the machines are provisioned in (Learn: the Arc gateway is in the same subscription used to deploy Azure Local). Empty
    when the outbound path names no gateway. Nothing is hardcoded: the subscription and the default resource group are
    parameters.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment,
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$DefaultResourceGroup
    )
    $outbound = Get-ZtpOutbound -Environment $Environment
    if (-not $outbound.ArcGatewayName) { return '' }
    $group = if ($outbound.ArcGatewayResourceGroup) { $outbound.ArcGatewayResourceGroup } else { $DefaultResourceGroup }
    return "/subscriptions/$SubscriptionId/resourceGroups/$group/providers/Microsoft.HybridCompute/gateways/$($outbound.ArcGatewayName)"
}
function Get-ZtpManagementAssignment {
    <#
    .SYNOPSIS
    How each node's management address is set: static (Mode B or C: the Device stage sets ip_address on the port with
    mac_address, OS configuration again after the install), dhcp_reservation (Mode A: stays DHCP, the DHCP server reserves
    ip_address for the MAC), dhcp (stays DHCP, no reservation) or preconfigured (ZTP doesn't
    change the port). Default static. With -Node, the node's own cluster_nodes[].ip_assignment wins (the schema 5 reader sets
    it from each node's management port).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment, [System.Collections.IDictionary]$Node)
    if ($Node) { $own = [string](Get-ZtpEnvValue -Environment $Node -Path 'ip_assignment'); if ($own) { return $own.ToLowerInvariant() } }
    $mode = [string](Get-ZtpEnvValue -Environment $Environment -Path 'network_intents.management.ip_assignment')
    if ($mode) { return $mode.ToLowerInvariant() }
    return 'static'
}

function Get-ZtpEnvironmentBios {
    <#
    .SYNOPSIS
    A node's BIOS attributes from the infrastructure file: hardware.bios with cluster_nodes[].bios merged over it (the node
    wins). An ordered dictionary of strings; empty when neither is set.
    .PARAMETER Kind
    final (default): hardware.bios and cluster_nodes[].bios, the machine's final state. provisioning:
    hardware.bios_during_provisioning and cluster_nodes[].bios_during_provisioning, the temporary values for the install
    only (the Boot stage applies them over the final ones; the Restore stage undoes them). boot: what the Boot stage
    applies, final with provisioning merged over it.
    The values ZTP derives from the inventory (Get-ZtpDerivedBios) sit under the explicit ones: an explicit key always wins.
    .PARAMETER ExplicitOnly
    Only what the file writes in hardware.bios, cluster_nodes[].bios and their bios_during_provisioning twins.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'BIOS is an acronym, not a plural.')]
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Node,
        [ValidateSet('final', 'provisioning', 'boot')][string]$Kind = 'final',
        [switch]$ExplicitOnly
    )
    $sources = [System.Collections.Generic.List[object]]::new()
    $derived = if ($ExplicitOnly) { $null } else { Get-ZtpDerivedBios -Environment $Environment -Node $Node }
    # Order, later wins: derived final, explicit final, derived during, explicit during. During beats final, and explicit
    # beats derived within each.
    if ($Kind -ne 'provisioning') {
        if ($derived) { $sources.Add($derived.Final) }
        $sources.Add((Get-ZtpEnvValue -Environment $Environment -Path 'hardware.bios')); $sources.Add((Get-ZtpEnvValue -Environment $Node -Path 'bios'))
    }
    if ($Kind -ne 'final') {
        if ($derived) { $sources.Add($derived.During) }
        $sources.Add((Get-ZtpEnvValue -Environment $Environment -Path 'hardware.bios_during_provisioning')); $sources.Add((Get-ZtpEnvValue -Environment $Node -Path 'bios_during_provisioning'))
    }
    $merged = [ordered]@{}
    foreach ($source in $sources) {
        if ($source -is [System.Collections.IDictionary]) { foreach ($k in $source.Keys) { $merged[[string]$k] = [string]$source[$k] } }
    }
    return $merged
}

function Get-ZtpSetting {
    <#
    .SYNOPSIS
    A setting of the environment with its default: Get-ZtpSetting $env 'ztp.timeouts.ready_minutes' 180. A missing or empty
    key gives the default, so a file written before the key existed behaves as it always did.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Environment, [Parameter(Mandatory)][string]$Path, [AllowNull()][object]$Default = $null)
    $v = Get-ZtpEnvValue -Environment $Environment -Path $Path
    if ($null -eq $v -or ($v -is [string] -and -not $v.Trim())) { return $Default }
    return $v
}

function ConvertTo-ZtpSlotNumber {
    <#
    .SYNOPSIS
    The PCIe slot number in a slot label ('Slot 2', 'Slot2', 'slot-2', 'PCIe Slot 2' give 2), or $null for any other label
    (Embedded, OCP 1, a typo).
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Label)
    if (([string]$Label) -match '^\s*(?:pcie\s*)?slot[\s_-]*(\d{1,3})\s*$') { return [int]$Matches[1] }
    return $null
}

function Read-ZtpOemFile {
    <#
    .SYNOPSIS
    config/oem/<vendor>.json as a hashtable, or $null when the vendor has no file. -ConfigRoot defaults to this repository's
    config/oem.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Vendor, [string]$ConfigRoot = (Join-Path $PSScriptRoot '..\..\config\oem'))
    if (-not $Vendor -or $Vendor -notmatch '^[A-Za-z0-9_-]{1,40}$') { return $null }
    $path = Join-Path $ConfigRoot "$($Vendor.ToLowerInvariant()).json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 20)
}

function ConvertTo-ZtpBoolean {
    <#
    .SYNOPSIS
    A switch from the file as a real boolean. Accepts a boolean, or the strings true and false in any case; anything else
    (0, yes, an empty list) throws, because [bool]'false' is true and a misread switch would act on hardware.
    .PARAMETER Name
    The key, in the message.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$Value, [string]$Name = 'the value')
    if ($Value -is [bool]) { return $Value }
    if ($Value -is [string]) {
        if ($Value.Trim() -ieq 'true') { return $true }
        if ($Value.Trim() -ieq 'false') { return $false }
    }
    throw "$Name must be true or false, not '$Value'."
}

function Get-ZtpLooseSlotNumber {
    <#
    .SYNOPSIS
    The first slot number anywhere in a label ('Slot 2 Port 1', 'PCIe Slot 2', 'Riser 1 Slot 2' give 2), or $null. For the
    comparison of a network port's slot with a SAN adapter's, where missing a shared slot would cut the port.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Label)
    if (([string]$Label) -match '(?i)slot\s*[_-]?\s*(\d+)') { return [int]$Matches[1] }
    return $null
}

function Get-ZtpDerivedBios {
    <#
    .SYNOPSIS
    The BIOS values ZTP derives for one node from the inventory, with the reason for each, so nobody has to write a vendor's
    attribute names. Final and During are attribute -> value maps (Get-ZtpEnvironmentBios puts them under the explicit
    keys, which win), Fallback says what Restore does when the value it saved is the isolating one, Plan holds one 'PLAN:'
    line per decision, Problems what stops the run before it touches the hardware.
    .DESCRIPTION
    1. Isolate this node's SAN adapters (ztp.isolate_san_adapters, schema provisioning.simplified.isolate_san_adapters;
       default true when THIS node lists san.hbas): for every cluster_nodes[].san.hbas[], During gets the BIOS attribute of
       its slot set to the disabled value, so the maintenance environment can't install onto a SAN LUN. The attribute is the
       HBA's own bios_attribute, else the vendor's slot_attribute for a 'Slot 2' label. Final does NOT get the enabled value:
       Restore puts back the value Boot found (the saved original), except that a slot Boot found already disabled (a crashed
       earlier run) goes back to the vendor's enabled value (Fallback). An explicit hardware.bios key for it wins.
    2. Enable the embedded NICs (ztp.enable_embedded_nics, default true): when a management or provisioning port has slot
       Embedded, Final gets the vendor's embedded-NIC attribute enabled (Dell ships them as DisabledOs).
    The vendor's attribute names are data: config/oem/<vendor>.json, section bios (slot_attribute with {n}, disabled, enabled,
    embedded_nic_attribute, embedded_enabled, verified_models). Without that section there is no guessed mapping: an HBA then
    needs its own bios_attribute, or it is a problem. An unknown slot label, a slot that also holds a network port (found by
    a loose reading of the port's label), or two derivations that target one attribute with different values, is a problem.
    A slot that doesn't exist in the BMC's BIOS, or a value the BMC doesn't allow, is caught by the Boot stage before it
    changes any node (Set-ZtpBios.ps1 reads the attributes and the registry first).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'BIOS is an acronym, not a plural.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Node,
        [int]$Index = -1,
        [string]$ConfigRoot
    )
    $final = [ordered]@{}; $during = [ordered]@{}; $reasons = [ordered]@{}; $fallback = [ordered]@{}
    $plan = [System.Collections.Generic.List[string]]::new(); $problems = [System.Collections.Generic.List[string]]::new()
    $result = { [pscustomobject]@{ Final = $final; During = $during; Reasons = $reasons; Fallback = $fallback; Plan = $plan.ToArray(); Problems = $problems.ToArray() } }
    $name = [string]$Node['name']
    if ($Index -lt 0) {
        $names = @(@($Environment['cluster_nodes']) | ForEach-Object { if ($_ -is [System.Collections.IDictionary]) { [string]$_['name'] } })
        $Index = [array]::IndexOf($names, $name)
    }
    $at = if ($Index -ge 0) { "nodes[$Index] ($name)" } else { "nodes ($name)" }
    $path = if ($Index -ge 0) { "nodes[$Index]" } else { 'nodes[]' }

    $ports = @(@($Node['network_adapters']) | Where-Object { $_ -is [System.Collections.IDictionary] })
    $hbas = @(if ($Node['san'] -is [System.Collections.IDictionary]) { @($Node['san']['hbas']) | Where-Object { $_ -is [System.Collections.IDictionary] } })
    $embedded = @($ports | Where-Object { [string]$_['slot'] -match '^\s*embedded\b' -and (@($_['roles']) -contains 'management' -or @($_['roles']) -contains 'provisioning') })
    if (-not $hbas.Count -and -not $embedded.Count) { return (& $result) }

    # A switch that isn't a boolean is reported by the key check; here it falls back to its default.
    $isolateSwitch = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.isolate_san_adapters'
    $isolate = $hbas.Count -gt 0
    if ($null -ne $isolateSwitch) { try { $isolate = ConvertTo-ZtpBoolean $isolateSwitch 'provisioning.simplified.isolate_san_adapters' } catch { Write-Verbose $_.Exception.Message } }
    $embedSwitch = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.enable_embedded_nics'
    $embedOn = $true
    if ($null -ne $embedSwitch) { try { $embedOn = ConvertTo-ZtpBoolean $embedSwitch 'provisioning.simplified.enable_embedded_nics' } catch { Write-Verbose $_.Exception.Message } }

    $vendor = [string](Get-ZtpEnvValue -Environment $Environment -Path 'hardware.vendor')
    $model = [string](Get-ZtpEnvValue -Environment $Environment -Path 'hardware.model')
    $oemArgs = @{ Vendor = $vendor }
    if ($ConfigRoot) { $oemArgs.ConfigRoot = $ConfigRoot }
    $oem = Read-ZtpOemFile @oemArgs
    $mapping = if ($oem -and $oem['bios'] -is [System.Collections.IDictionary]) { $oem['bios'] } else { $null }
    $slotMapped = $mapping -and "$($mapping['slot_attribute'])" -match '\{n\}' -and $mapping['disabled'] -and $mapping['enabled']
    $explicitFinal = Get-ZtpEnvironmentBios -Environment $Environment -Node $Node -Kind final -ExplicitOnly
    $explicitDuring = Get-ZtpEnvironmentBios -Environment $Environment -Node $Node -Kind provisioning -ExplicitOnly
    $noMapping = "config/oem/$(if ($vendor) { $vendor.ToLowerInvariant() } else { '<vendor>' }).json has no bios section"
    $fromMapping = [System.Collections.Generic.List[string]]::new()   # attributes whose name came from the vendor mapping

    if ($isolate) {
        $seen = @{}
        $j = -1
        foreach ($hba in $hbas) {
            $j++
            $label = [string]$hba['slot']
            $where = "$path.san.hbas[$j]"
            $ownAttribute = [string]$hba['bios_attribute']
            $number = ConvertTo-ZtpSlotNumber $label
            if (-not $ownAttribute -and $null -eq $number) {
                $problems.Add("$at.san.hbas[$j].slot '$label' isn't a PCIe slot label such as 'Slot 2', so ZTP can't derive the BIOS attribute that turns it off for the OS install. Use 'Slot <n>', give the HBA its own bios_attribute, or set provisioning.simplified.isolate_san_adapters to false and write the vendor's attribute in hardware.bios_during_provisioning.")
                continue
            }
            if ($null -ne $number) {
                $shared = @($ports | Where-Object { (Get-ZtpLooseSlotNumber $_['slot']) -eq $number -and @(@($_['roles']) | Where-Object { $_ -and $_ -ne 'unused' }).Count })
                if ($shared.Count) {
                    $problems.Add("$at.san.hbas[$j] is in $label, which also holds the network port '$($shared[0]['name'])' (slot '$($shared[0]['slot'])', roles $(@($shared[0]['roles']) -join ', ')). Turning the slot off for the OS install would cut that port. Correct the slot of one of them, or set provisioning.simplified.isolate_san_adapters to false.")
                    continue
                }
            }
            if ($ownAttribute) {
                $attribute = $ownAttribute
                $off = if ($hba['bios_disabled_value']) { [string]$hba['bios_disabled_value'] } elseif ($slotMapped) { [string]$mapping['disabled'] } else { 'Disabled' }
                $on = if ($hba['bios_enabled_value']) { [string]$hba['bios_enabled_value'] } elseif ($slotMapped) { [string]$mapping['enabled'] } else { 'Enabled' }
            }
            elseif ($slotMapped) {
                $attribute = ([string]$mapping['slot_attribute']).Replace('{n}', [string]$number)
                $off = [string]$mapping['disabled']; $on = [string]$mapping['enabled']
                $fromMapping.Add($attribute)
            }
            else {
                $problems.Add("$at.san.hbas[$j] is in $label and must be turned off for the OS install, but ZTP has no BIOS slot mapping for vendor '$vendor' ($noMapping), and it won't guess an attribute name. Give the HBA its own bios_attribute (nodes[].san.hbas[].bios_attribute, the vendor's BIOS attribute for that slot), or set provisioning.simplified.isolate_san_adapters to false.")
                continue
            }
            if ($seen.ContainsKey($attribute)) {
                if ($seen[$attribute] -ceq $off) { $plan.Add("PLAN: $name BIOS warning: $where ($label) targets $attribute, which an earlier adapter already isolates; the duplicate row is ignored.") }
                else { $problems.Add("$at.san.hbas[$j] and an earlier adapter both target the BIOS attribute $attribute, with different values ($off and $($seen[$attribute])). Correct the slots or the bios_disabled_value.") }
                continue
            }
            $seen[$attribute] = $off
            $back = if ($explicitFinal.Contains($attribute)) { "$($explicitFinal[$attribute]) from hardware.bios" } else { "its original value, or $on if it was already $off" }
            if ($explicitDuring.Contains($attribute)) {
                $plan.Add("PLAN: $name BIOS $attribute $($explicitDuring[$attribute]) for the install, from hardware.bios_during_provisioning (explicit; it replaces the derived $off for $where in $label); the Restore stage sets it back to $back")
            }
            else {
                $during[$attribute] = $off
                $plan.Add("PLAN: $name BIOS $attribute $off for the install because $where is in $label (the Restore stage sets it back to $back)")
                # Restore puts back what Boot found, unless that is the isolating value itself (a crashed earlier run left it).
                if (-not $explicitFinal.Contains($attribute)) { $fallback[$attribute] = [ordered]@{ when_found = $off; restore = $on } }
            }
            $reasons[$attribute] = "derived: $where is in $label, so ZTP looked for the BIOS attribute $attribute; check the slot label"
        }
        foreach ($port in @($ports | Where-Object { [string]$_['slot'] -match '(?i)^\s*(ocp|riser)' -and $null -eq (Get-ZtpLooseSlotNumber $_['slot']) -and @(@($_['roles']) | Where-Object { $_ -and $_ -ne 'unused' }).Count })) {
            if ($during.Count) { $plan.Add("PLAN: $name BIOS warning: the network port '$($port['name'])' is in '$($port['slot'])', which has no slot number, so ZTP can't tell whether it shares a slot with an adapter it turns off.") }
        }
    }

    if ($embedOn -and $embedded.Count) {
        $port = @(@($embedded | Where-Object { @($_['roles']) -contains 'management' } | Select-Object -First 1) + @($embedded)) | Select-Object -First 1
        $role = if (@($port['roles']) -contains 'management') { 'management' } else { 'provisioning' }
        $attribute = if ($mapping) { [string]$mapping['embedded_nic_attribute'] } else { '' }
        if (-not $attribute -or -not $mapping['embedded_enabled']) {
            if ($null -ne $embedSwitch) {
                $problems.Add("$at has the $role port '$($port['name'])' in slot Embedded and provisioning.simplified.enable_embedded_nics is true, but ZTP has no embedded-NIC BIOS attribute for vendor '$vendor' ($noMapping), and it won't guess one. Write it in hardware.bios, or set enable_embedded_nics to false.")
            }
            else {
                $plan.Add("PLAN: $name BIOS: the $role port '$($port['name'])' is in slot Embedded; ZTP has no embedded-NIC attribute for vendor '$vendor' ($noMapping), so it leaves the embedded NICs as they are. Write the attribute in hardware.bios if they ship disabled.")
            }
        }
        elseif ($explicitFinal.Contains($attribute) -or $explicitDuring.Contains($attribute)) {
            $v = if ($explicitDuring.Contains($attribute)) { $explicitDuring[$attribute] } else { $explicitFinal[$attribute] }
            $plan.Add("PLAN: $name BIOS $attribute $v, as hardware.bios says (explicit; the $role port '$($port['name'])' is in slot Embedded)")
        }
        elseif ($during.Contains($attribute) -and $during[$attribute] -cne [string]$mapping['embedded_enabled']) {
            $problems.Add("${at}: the vendor mapping gives one BIOS attribute, $attribute, both to the slot of a SAN adapter (value $($during[$attribute]) for the install) and to the embedded NICs (value $($mapping['embedded_enabled'])). Check config/oem/$($vendor.ToLowerInvariant()).json.")
        }
        else {
            $final[$attribute] = [string]$mapping['embedded_enabled']
            $fromMapping.Add($attribute)
            $reasons[$attribute] = "derived: the $role port '$($port['name'])' is in slot Embedded, so ZTP looked for the embedded-NIC BIOS attribute $attribute"
            $plan.Add("PLAN: $name BIOS $attribute $($mapping['embedded_enabled']) because the $role port '$($port['name'])' of $path is in slot Embedded (the OS can't see disabled embedded NICs)")
        }
    }

    # A mapping verified on some models only: say so, and don't block.
    if ($fromMapping.Count -and $mapping -and $mapping['verified_models']) {
        $verified = @($mapping['verified_models'] | ForEach-Object { [string]$_ })
        if ($verified.Count -and $model -notin $verified) {
            $plan.Add("PLAN: $name BIOS warning: slot mapping verified on: $($verified -join ', '); for $(if ($model) { $model } else { 'an unspecified model (hardware.model)' }) confirm that attribute $(($fromMapping | Select-Object -Unique) -join ', ') controls the adapter's slot before running.")
        }
    }
    return (& $result)
}

function Get-ZtpDerivedBiosPlan {
    <#
    .SYNOPSIS
    The 'PLAN:' lines of the derived BIOS plan for the nodes of a run, one per decision, in node order.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment, [string[]]$Node)
    $i = 0
    foreach ($n in @($Environment['cluster_nodes'])) {
        if ($n -is [System.Collections.IDictionary] -and (-not $Node -or [string]$n['name'] -in $Node)) { (Get-ZtpDerivedBios -Environment $Environment -Node $n -Index $i).Plan }
        $i++
    }
}

function Get-ZtpRfsWriteAttribute {
    <#
    .SYNOPSIS
    Does the Boot stage also set the BMC's Remote File Share write attribute? ztp.rfs_write_attribute when the file sets it
    (schema hardware.bmc.rfs_write_attribute), else the vendor's config/oem/<vendor>.json bmc.rfsWriteAttribute (Dell true,
    the others false), else true: what ZTP always did.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment, [string]$ConfigRoot)
    $own = Get-ZtpEnvValue -Environment $Environment -Path 'ztp.rfs_write_attribute'
    if ($null -ne $own) { return (ConvertTo-ZtpBoolean $own 'hardware.bmc.rfs_write_attribute') }
    $oemArgs = @{ Vendor = [string](Get-ZtpEnvValue -Environment $Environment -Path 'hardware.vendor') }
    if ($ConfigRoot) { $oemArgs.ConfigRoot = $ConfigRoot }
    $oem = Read-ZtpOemFile @oemArgs
    if ($oem -and $oem['bmc'] -is [System.Collections.IDictionary] -and $oem['bmc'].Contains('rfsWriteAttribute')) { return (ConvertTo-ZtpBoolean $oem['bmc']['rfsWriteAttribute'] 'bmc.rfsWriteAttribute') }
    return $true
}

function Find-ZtpGitWorkTree {
    <#
    .SYNOPSIS
    The git working tree that holds a path (the nearest folder above it with a .git folder or file), or $null. The path
    doesn't have to exist yet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)
    $dir = [IO.Path]::GetFullPath($Path)
    while ($dir) {
        if (Test-Path -LiteralPath (Join-Path $dir '.git')) { return $dir }
        $parent = [IO.Path]::GetDirectoryName($dir)
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}

function Resolve-ZtpDataPath {
    <#
    .SYNOPSIS
    The folder for a run's media (downloads, images, vouchers, state) or evidence (event log, change logs, run logs), created
    when missing. Refuses a folder inside a git working tree: 4 GB images and one-time vouchers never belong in a repository.
    .DESCRIPTION
    Order: -Override (the script's -MediaPath or -EvidencePath), then ztp.media_path or ztp.evidence_path, then
    %ProgramData%\AzureLocalZtp\<ztp.site_name>\<media|evidence> (site 'default' when the file names none).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment,
        [Parameter(Mandatory)][ValidateSet('media', 'evidence')][string]$Kind,
        [string]$Override
    )
    $key = "ztp.$($Kind)_path"
    $parameter = if ($Kind -eq 'media') { '-MediaPath' } else { '-EvidencePath' }
    $from = if ($Override) { $parameter } else { $key }
    $path = if ($Override) { $Override } else { [string](Get-ZtpEnvValue -Environment $Environment -Path $key) }
    if (-not $path) {
        $root = if ($env:ProgramData) { $env:ProgramData } else { [Environment]::GetFolderPath('CommonApplicationData') }
        $site = [string](Get-ZtpEnvValue -Environment $Environment -Path 'ztp.site_name')
        if ($site -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') { $site = 'default' }
        $path = Join-Path $root "AzureLocalZtp\$site\$Kind"
        $from = 'the default'
    }
    $full = [IO.Path]::GetFullPath($path)
    $repo = Find-ZtpGitWorkTree -Path $full
    if ($repo) {
        throw "The $Kind folder $full (from $from) is inside the git working tree $repo. Run data doesn't belong in a repository: set $key, or $parameter, to a folder outside it."
    }
    New-Item -ItemType Directory -Force -Path $full | Out-Null
    return $full
}

function ConvertTo-ZtpSubnetMask {
    # 24 -> 255.255.255.0
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateRange(0, 32)][int]$PrefixLength)
    # 4294967295, not 0xFFFFFFFF: PowerShell reads that literal as Int32 -1.
    $all = [uint64]4294967295
    $bits = if ($PrefixLength -eq 0) { [uint64]0 } else { ([uint64]($all -shl (32 - $PrefixLength))) -band $all }
    return (3, 2, 1, 0 | ForEach-Object { ($bits -shr (8 * $_)) -band 0xFF }) -join '.'
}

function Resolve-ZtpNodeSelection {
    <#
    .SYNOPSIS
    The node names a run covers: every node in the infrastructure file (nodes[]), or the ones named (each must be in it).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment, [string[]]$Node)
    $known = @(@($Environment['cluster_nodes']) | ForEach-Object { [string]$_['name'] })
    if (-not $Node) { return $known }
    foreach ($n in $Node) {
        if ($known -notcontains $n) { throw "Node $n isn't in the infrastructure file (nodes[].name). Nodes there: $($known -join ', ')." }
    }
    return @($Node | Select-Object -Unique)
}

# ======================================================================================================================
# Schema 5: the infrastructure.yml of azurelocal-toolkit (config/variables). Read-ZtpInfrastructure accepts nothing else,
# validates it (with the toolkit's AzlInfrastructure module when the toolkit is found, otherwise with the built-in
# checks here) and maps it onto the internal keys above, so every script reads one shape. The mapping is in
# docs/infrastructure-schema-5.md.
# ======================================================================================================================

# A schema 5 port's ip_assignment as ZTP's management mode: dhcp_reservation (Mode A) and dhcp stay apart, so the Network
# stage and the handoff can tell a reservation from a lease that can change.
$script:ZtpPortMode = @{ static = 'static'; dhcp_reservation = 'dhcp_reservation'; dhcp = 'dhcp'; preconfigured = 'preconfigured' }

# Where a file that isn't a schema 5 infrastructure.yml is sent.
$script:ZtpToolkitExample = 'azurelocal-toolkit config/variables/examples/infrastructure.example.yml (or infrastructure.ztp.example.yml for ZTP alone)'

function Get-ZtpToolkitRoot {
    <#
    .SYNOPSIS
    Where the toolkit is looked for: $env:AZL_TOOLKIT_ROOT when that is set (only there), else an azurelocal-toolkit clone
    next to this repository. The full path, whether it exists or not.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $root = if ($env:AZL_TOOLKIT_ROOT) { $env:AZL_TOOLKIT_ROOT } else { Join-Path $PSScriptRoot '..\..\..\azurelocal-toolkit' }
    return [IO.Path]::GetFullPath($root)
}

function Find-ZtpToolkitFile {
    # A file of the toolkit (Get-ZtpToolkitRoot), as a full path, or $null when it isn't there.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Relative)
    $candidate = [IO.Path]::GetFullPath((Join-Path (Get-ZtpToolkitRoot) $Relative))
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    return $null
}

function Find-ZtpToolkitModule {
    <#
    .SYNOPSIS
    The toolkit's AzlInfrastructure.psm1 (the validator), or $null when the toolkit isn't found (Get-ZtpToolkitRoot).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Find-ZtpToolkitFile -Relative 'scripts\common\infrastructure\AzlInfrastructure.psm1')
}

function Import-ZtpSecretResolver {
    <#
    .SYNOPSIS
    Loads the toolkit's one secret resolver, scripts/common/secrets/AzlSecret.psm1 (keyvault://, env://, file://,
    command://). Throws an input error (exit code 2) when the toolkit isn't found.
    #>
    [CmdletBinding()]
    param()
    $module = Find-ZtpToolkitFile -Relative 'scripts\common\secrets\AzlSecret.psm1'
    if (-not $module) {
        throw (New-ZtpInputError "The toolkit's secret resolver (scripts/common/secrets/AzlSecret.psm1) isn't found under $(Get-ZtpToolkitRoot). ZTP reads every secret reference of the infrastructure file through it. Set AZL_TOOLKIT_ROOT to an azurelocal-toolkit clone, or clone azurelocal-toolkit next to this repository.")
    }
    Import-Module $module -Force -Global -ErrorAction Stop
}

function Get-ZtpSecret {
    <#
    .SYNOPSIS
    The secret a reference points to, as a SecureString, read by the toolkit's resolver (Get-AzlSecretValue). The value is
    never written anywhere; the resolver's messages name the reference only.
    .PARAMETER Infrastructure
    The parsed infrastructure file (Read-ZtpInfrastructure keeps it in _source.infrastructure): key_vaults and secrets.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory)][string]$Reference, [Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure)
    if (-not (Get-Command Get-AzlSecretValue -ErrorAction SilentlyContinue)) { Import-ZtpSecretResolver }
    return (Get-AzlSecretValue -Reference $Reference -Infrastructure $Infrastructure)
}

function Get-ZtpBmcCredential {
    <#
    .SYNOPSIS
    The BMC login of hardware.bmc, read by the toolkit's resolver: the password as a SecureString, the user name from its
    reference or, when it isn't one, as written. Nothing is logged.
    #>
    [CmdletBinding()]
    [OutputType([pscredential])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Environment)
    $infrastructure = Get-ZtpEnvValue -Environment $Environment -Path '_source.infrastructure'
    if ($infrastructure -isnot [System.Collections.IDictionary]) { throw (New-ZtpInputError 'The BMC login is read from the infrastructure file; read it with Read-ZtpInfrastructure first.') }
    if (-not (Get-Command Get-AzlSecretValue -ErrorAction SilentlyContinue)) { Import-ZtpSecretResolver }
    $user = [string](Get-ZtpEnvValue -Environment $Environment -Path 'ztp.bmc_secret.username')
    if (Get-AzlSecretProvider -Reference $user) { $user = [string](Get-AzlSecretPlainText -Reference $user -Infrastructure $infrastructure) }
    if ([string]::IsNullOrWhiteSpace($user)) { throw (New-ZtpInputError 'hardware.bmc.username is empty (or its secret is empty). Set the BMC user name, or a secret reference to it, in the infrastructure file.') }
    $password = Get-AzlSecretValue -Reference ([string](Get-ZtpEnvValue -Environment $Environment -Path 'ztp.bmc_secret.password')) -Infrastructure $infrastructure
    return [pscredential]::new($user, $password)
}

function Get-ZtpV5ManagementPort {
    # The port that owns a schema 5 node's management address (nodes[].network_adapters, else nodes[].management), with the
    # VLAN the host tags. Count is how many ports claim it, so a caller can tell none from several.
    param([System.Collections.IDictionary]$Data, [System.Collections.IDictionary]$Node)
    $siteVlan = Get-ZtpEnvValue -Environment $Data -Path 'networking.management.vlan_id'
    $siteVlan = if ($null -ne $siteVlan -and "$siteVlan" -ne '') { [int]$siteVlan } else { 0 }
    if ($Node.Contains('network_adapters')) {
        $owners = @(@($Node['network_adapters']) | Where-Object { $_ -is [System.Collections.IDictionary] -and 'management' -in @($_['roles']) -and [string]$_['ip_assignment'] -in $script:ZtpPortMode.Keys })
        if ($owners.Count -ne 1) { return [pscustomobject]@{ Count = $owners.Count } }
        $o = $owners[0]
        $vlan = if ([string]$o['vlan_mode'] -eq 'access') { 0 } elseif ($null -ne $o['vlan_id']) { [int]$o['vlan_id'] } else { $siteVlan }
        return [pscustomobject]@{ Count = 1; Name = [string]$o['name']; Mac = [string]$o['mac_address']; Ip = [string]$o['ip_address']; Mode = $script:ZtpPortMode[[string]$o['ip_assignment']]; Vlan = $vlan; Listed = $true }
    }
    $m = $Node['management']
    if ($m -isnot [System.Collections.IDictionary]) { return [pscustomobject]@{ Count = 0 } }
    $site = [string](Get-ZtpEnvValue -Environment $Data -Path 'networking.management.ip_assignment')
    $mode = if ($site) { $site.ToLowerInvariant() } else { 'static' }
    return [pscustomobject]@{ Count = 1; Name = [string]$m['adapter_name']; Mac = [string]$m['mac_address']; Ip = [string]$m['ip_address']; Mode = $mode; Vlan = $siteVlan; Listed = $false }
}

function Split-ZtpKeyVaultReference([object]$Reference) {
    if ([string]$Reference -match '^keyvault://([^/]+)/(.+)$') { return [pscustomobject]@{ Vault = $Matches[1]; Secret = $Matches[2] } }
    return $null
}

function Test-ZtpInfrastructureV5 {
    <#
    .SYNOPSIS
    The problems in a schema 5 file that ZTP's own key check (run on the mapped keys) can't name: the scenario, each node's
    management port, and the vaults and BMC login ZTP can use. Messages use schema 5 key paths. Read-ZtpInfrastructure
    has already refused a file that isn't schema 5.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Data)
    if ([string](Get-ZtpEnvValue -Environment $Data -Path 'scenario.os_install') -ne 'simplified') {
        "scenario.os_install is '$(Get-ZtpEnvValue -Environment $Data -Path 'scenario.os_install')'; ZTP provisions with simplified machine provisioning (os_install: simplified)."
    }
    $nodeValue = Get-ZtpEnvValue -Environment $Data -Path 'nodes'
    $i = 0
    foreach ($n in @($nodeValue)) {
        if ($n -is [System.Collections.IDictionary]) {
            $port = Get-ZtpV5ManagementPort -Data $Data -Node $n
            if ($port.Count -ne 1) { "nodes[$i] ($($n['name'])): $($port.Count) ports own the management address; exactly one port with role management has an ip_assignment other than none." }
            if ($n['bmc'] -is [System.Collections.IDictionary] -and $n['bmc'].Contains('password')) {
                $hw = Get-ZtpEnvValue -Environment $Data -Path 'hardware.bmc'
                if ($hw -isnot [System.Collections.IDictionary] -or [string]$hw['username'] -ne [string]$n['bmc']['username'] -or [string]$hw['password'] -ne [string]$n['bmc']['password']) {
                    "nodes[$i] ($($n['name'])).bmc has its own login; ZTP uses one BMC login for every node (hardware.bmc)."
                }
            }
        }
        $i++
    }
    $vaults = @{}
    $vaultList = Get-ZtpEnvValue -Environment $Data -Path 'key_vaults'
    foreach ($kv in @($vaultList)) { if ($kv -is [System.Collections.IDictionary] -and $kv['name']) { $vaults[[string]$kv['name']] = $kv } }
    $adminPassword = Get-ZtpEnvValue -Environment $Data -Path 'provisioning.simplified.admin.password'
    $admin = Split-ZtpKeyVaultReference $adminPassword
    # Azure reads the provisioning administrator password from the vault itself (the template passes the vault and the
    # secret name, never a value), so this one secret is a keyvault:// reference. The others go through the resolver.
    if ($null -ne $adminPassword -and "$adminPassword" -ne '' -and -not $admin) { 'provisioning.simplified.admin.password must be a keyvault://<vault>/<secret> reference: Azure reads it from the vault when it provisions the machines.' }
    if ($admin -and -not $vaults.ContainsKey($admin.Vault)) { "provisioning.simplified.admin.password names vault '$($admin.Vault)', which isn't in key_vaults (ZTP needs its subscription_id and resource_group)." }
    elseif ($admin) {
        $sub = [string]$vaults[$admin.Vault]['subscription_id']
        foreach ($ref in @(
                @{ Path = 'hardware.bmc.password'; Value = (Get-ZtpEnvValue -Environment $Data -Path 'hardware.bmc.password') }
                @{ Path = 'hardware.bmc.username'; Value = (Get-ZtpEnvValue -Environment $Data -Path 'hardware.bmc.username') }
                @{ Path = 'provisioning.simplified.maintenance_password'; Value = (Get-ZtpEnvValue -Environment $Data -Path 'provisioning.simplified.maintenance_password') })) {
            $r = Split-ZtpKeyVaultReference $ref.Value
            if (-not $r) { continue }
            if (-not $vaults.ContainsKey($r.Vault)) { "$($ref.Path) names vault '$($r.Vault)', which isn't in key_vaults." }
            elseif ([string]$vaults[$r.Vault]['subscription_id'] -ne $sub) { "$($ref.Path) is in vault '$($r.Vault)', in another subscription than the provisioning admin's vault '$($admin.Vault)'. ZTP reads its secrets in one subscription." }
        }
    }
}

function ConvertFrom-ZtpInfrastructureV5 {
    <#
    .SYNOPSIS
    Maps a schema 5 infrastructure.yml onto the internal keys the ZTP scripts read (in memory only). Missing values stay missing,
    so the key check names them (in schema 5 paths, through Assert-ZtpEnvironment).
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Data)
    $v = { param($p) Get-ZtpEnvValue -Environment $Data -Path $p }
    $put = { param([System.Collections.IDictionary]$Into, [string]$Key, [object]$Value) if ($null -ne $Value -and "$Value" -ne '') { $Into[$Key] = $Value } }
    $simplified = & $v 'provisioning.simplified'
    if ($simplified -isnot [System.Collections.IDictionary]) { $simplified = [ordered]@{} }

    $nodes = [System.Collections.Generic.List[object]]::new()
    $modes = [System.Collections.Generic.List[string]]::new()
    $vlans = [System.Collections.Generic.List[int]]::new()
    $nodeValue = & $v 'nodes'
    foreach ($n in @($nodeValue)) {
        if ($n -isnot [System.Collections.IDictionary]) { $nodes.Add($n); continue }
        $port = Get-ZtpV5ManagementPort -Data $Data -Node $n
        $node = [ordered]@{}
        & $put $node 'name' $n['name']
        if ($port.Count -eq 1) {
            & $put $node 'ip_address' $port.Ip
            & $put $node 'mac_address' $port.Mac
            & $put $node 'adapter_name' $port.Name
            $node['ip_assignment'] = $port.Mode
            $modes.Add($port.Mode); $vlans.Add([int]$port.Vlan)
        }
        $arc = if ($n['arc_machine_name']) { $n['arc_machine_name'] } else { $n['arc_resource_name'] }
        & $put $node 'arc_machine_name' $arc
        & $put $node 'service_tag' $n['serial_number']
        if ($n['bmc'] -is [System.Collections.IDictionary]) { & $put $node 'idrac_ip' $n['bmc']['ip_address'] }
        # The maintenance environment's address (the Device stage): the ip_address of the node's port with role
        # provisioning that the file gives one (its DHCP reservation), when that port isn't the management port.
        $provisioning = @(@($n['network_adapters']) | Where-Object { $_ -is [System.Collections.IDictionary] -and 'provisioning' -in @($_['roles']) -and 'management' -notin @($_['roles']) -and $_['ip_address'] })
        if ($n['maintenance_address']) { & $put $node 'maintenance_address' ([string]$n['maintenance_address']) }
        elseif ($provisioning.Count -ge 1) { & $put $node 'maintenance_address' ([string]$provisioning[0]['ip_address']) }
        if ($n['rack_position']) { $node['rack_position'] = $n['rack_position'] }
        if ($n['bios'] -is [System.Collections.IDictionary]) { $node['bios'] = $n['bios'] }
        if ($n['bios_during_provisioning'] -is [System.Collections.IDictionary]) { $node['bios_during_provisioning'] = $n['bios_during_provisioning'] }
        # The node's ports, as the file lists them, for the handoff's per-port detail and the Mode C check. ZTP doesn't
        # set them up: DHCP and the gateway off on the other ports is OS configuration.
        if ($n['network_adapters']) { $node['network_adapters'] = @(Get-ZtpEnvironmentPort -Node $n) }
        # The SAN adapters (schema 5.4): their slots feed the BIOS plan (Get-ZtpDerivedBios).
        if ($n['san'] -is [System.Collections.IDictionary] -and $n['san']['hbas'] -and @($n['san']['hbas']).Count) {
            $node['san'] = [ordered]@{ hbas = @(@($n['san']['hbas']) | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object {
                        $h = [ordered]@{ slot = [string]$_['slot'] }
                        $h['type'] = $(if ($_['type']) { [string]$_['type'] } else { 'fibre_channel' })
                        if ($_['model']) { $h['model'] = [string]$_['model'] }
                        foreach ($k in 'bios_attribute', 'bios_disabled_value', 'bios_enabled_value') { if ($_[$k]) { $h[$k] = [string]$_[$k] } }
                        $h
                    }) }
        }
        $nodes.Add($node)
    }

    $mgmt = [ordered]@{}
    foreach ($k in 'subnet', 'gateway', 'dns_servers', 'site_ip_range', 'provisioning_network', 'static_method', 'provisioning_dhcp_range') { & $put $mgmt $k (& $v "networking.management.$k") }
    # Read for the plan's warning only (the deployment's useDhcp): a static design that leaves provisioning_network at dhcp.
    if ($null -ne (& $v 'networking.management.use_dhcp')) { $mgmt['use_dhcp'] = & $v 'networking.management.use_dhcp' }
    $distinct = @($modes | Select-Object -Unique)
    $mgmt['ip_assignment'] = if ($distinct.Count -eq 1) { $distinct[0] } else { 'static' }
    $siteVlan = & $v 'networking.management.vlan_id'
    $mgmt['vlan_id'] = if ($null -ne $siteVlan -and "$siteVlan" -ne '') { [int]$siteVlan } elseif ($vlans.Count) { $vlans[0] } else { 0 }

    $env_ = [ordered]@{}
    $env_['azure_identity'] = [ordered]@{}; & $put $env_.azure_identity 'azure_tenant_id' (& $v 'azure.tenant_id')
    $env_['azure_resources'] = [ordered]@{}; & $put $env_.azure_resources 'location' (& $v 'azure.location')
    $env_['site'] = [ordered]@{}; & $put $env_.site 'name' (& $v 'site.name'); & $put $env_.site 'code' (& $v 'site.code')
    $env_['hardware'] = [ordered]@{}
    foreach ($k in 'vendor', 'model') { & $put $env_.hardware $k (& $v "hardware.$k") }
    if ((& $v 'hardware.bios') -is [System.Collections.IDictionary]) { $env_.hardware['bios'] = & $v 'hardware.bios' }
    if ((& $v 'hardware.bios_during_provisioning') -is [System.Collections.IDictionary]) { $env_.hardware['bios_during_provisioning'] = & $v 'hardware.bios_during_provisioning' }
    # identity.local_admin (the deployment admin) and networking.ntp_servers aren't mapped: OS configuration and deployment read\n    # them; ZTP doesn't. hardware.sbe isn't mapped either: the last stage (Invoke-ZtpSbeAndDrivers.ps1) reads it from the parsed file.
    $env_['network_intents'] = [ordered]@{ management = $mgmt }
    # How the machines reach Azure: scenario.outbound_path, and the proxy of networking.outbound for the path proxy.
    $outbound = [ordered]@{}
    & $put $outbound 'path' (& $v 'scenario.outbound_path')
    if ((& $v 'networking.outbound.proxy') -is [System.Collections.IDictionary]) {
        $proxy = [ordered]@{}
        & $put $proxy 'url' (& $v 'networking.outbound.proxy.url')
        if ($null -ne (& $v 'networking.outbound.proxy.bypass')) { $proxy['bypass'] = & $v 'networking.outbound.proxy.bypass' }
        $outbound['proxy'] = $proxy
    }
    # The Arc gateway (name and resource group; the resource ID is built at run time) and the private path's firewall proxy.
    if ((& $v 'networking.outbound.arc_gateway') -is [System.Collections.IDictionary]) {
        $gateway = [ordered]@{}
        foreach ($k in 'name', 'resource_group') { & $put $gateway $k (& $v "networking.outbound.arc_gateway.$k") }
        if ($gateway.Count) { $outbound['arc_gateway'] = $gateway }
    }
    if ((& $v 'networking.outbound.private_path') -is [System.Collections.IDictionary]) {
        $private = [ordered]@{}
        foreach ($k in 'firewall_private_ip', 'firewall_port') { & $put $private $k (& $v "networking.outbound.private_path.$k") }
        if ($null -ne (& $v 'networking.outbound.private_path.proxy_bypass')) { $private['proxy_bypass'] = & $v 'networking.outbound.private_path.proxy_bypass' }
        if ($private.Count) { $outbound['private_path'] = $private }
    }
    if ($outbound.Count) { $env_.network_intents['outbound'] = $outbound }
    $env_['cluster_nodes'] = $nodes.ToArray()

    $ztp = [ordered]@{}
    & $put $ztp 'subscription_id' $(if ($simplified['subscription_id']) { $simplified['subscription_id'] } else { & $v 'azure.subscription_id' })
    & $put $ztp 'resource_group' $(if ($simplified['resource_group']) { $simplified['resource_group'] } else { & $v 'azure.resource_group' })
    & $put $ztp 'site_name' $simplified['site_name']
    & $put $ztp 'time_zone' (& $v 'site.time_zone')
    & $put $ztp 'provisioning_iso' $simplified['maintenance_iso']
    & $put $ztp 'os_version' (& $v 'provisioning.os_version')
    $share = $simplified['media_share']
    if ($share -is [System.Collections.IDictionary]) {
        & $put $ztp 'share_name' $share['name']; & $put $ztp 'share_host' $share['host']; & $put $ztp 'share_host_adapter' $share['host_adapter']
        & $put $ztp 'share_account_name' $share['account_name']; & $put $ztp 'keep_share' $share['keep']
    }
    # Schema 5.4: the other settings of provisioning.simplified and hardware.bmc, under the names they have there.
    foreach ($k in 'isolate_san_adapters', 'enable_embedded_nics', 'create_resource_group', 'configuration_name', 'managed_resource_group_name', 'apply_site_settings', 'use_key_vault_configuration', 'assign_provisioning_roles', 'assign_hci_rp_role', 'network_kind', 'site_mode', 'deployment_name', 'skip_azure_check', 'include_preview', 'max_train', 'retry_provision_os') {
        if ($simplified.Contains($k)) { & $put $ztp $k $simplified[$k] }
    }
    foreach ($k in 'ntp', 'usb_image', 'maintenance_environment', 'timeouts') {
        if ($simplified[$k] -is [System.Collections.IDictionary]) { $ztp[$k] = $simplified[$k] }
    }
    # Kept as the file wrote them: the key check reports a value that is not a boolean.
    if ($null -ne (& $v 'hardware.bmc.rfs_write_attribute')) { $ztp['rfs_write_attribute'] = & $v 'hardware.bmc.rfs_write_attribute' }
    if ($null -ne (& $v 'hardware.bmc.verify_certificate')) { $ztp['verify_bmc_certificate'] = & $v 'hardware.bmc.verify_certificate' }
    & $put $ztp 'media_path' $simplified['media_path']
    & $put $ztp 'evidence_path' $simplified['evidence_path']
    & $put $ztp 'azl_rp_object_id' (& $v 'azure.hci_resource_provider_object_id')
    if ((& $v 'tags') -is [System.Collections.IDictionary]) { $ztp['tags'] = & $v 'tags' }
    $vaults = @{}
    $vaultList = & $v 'key_vaults'
    foreach ($kv in @($vaultList)) { if ($kv -is [System.Collections.IDictionary] -and $kv['name']) { $vaults[[string]$kv['name']] = $kv } }
    $adminSecret = [ordered]@{}
    if ($simplified['admin'] -is [System.Collections.IDictionary]) { & $put $adminSecret 'username' $simplified['admin']['username'] }
    $adminRef = Split-ZtpKeyVaultReference (& $v 'provisioning.simplified.admin.password')
    if ($adminRef) {
        $adminSecret['vault'] = $adminRef.Vault; $adminSecret['name'] = $adminRef.Secret
        if ($vaults.ContainsKey($adminRef.Vault)) { & $put $adminSecret 'subscription_id' $vaults[$adminRef.Vault]['subscription_id']; & $put $adminSecret 'resource_group' $vaults[$adminRef.Vault]['resource_group'] }
    }
    $ztp['admin_secret'] = $adminSecret
    & $put $ztp 'maintenance_password_secret' $simplified['maintenance_password']
    # The BMC login as the file writes it: secret references (the user name may be the name itself), read at run time by
    # the toolkit's resolver (Get-ZtpBmcCredential).
    $bmcSecret = [ordered]@{}
    & $put $bmcSecret 'username' (& $v 'hardware.bmc.username')
    & $put $bmcSecret 'password' (& $v 'hardware.bmc.password')
    $ztp['bmc_secret'] = $bmcSecret
    $env_['ztp'] = $ztp
    return $env_
}

function ConvertTo-ZtpSchema5Message {
    # A key-check message in the internal key paths, rewritten in the schema 5 paths the operator wrote.
    param([Parameter(Mandatory)][string]$Message)
    $m = $Message
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.(ip_address|mac_address)', 'nodes[$1]$2 management port $3'
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.adapter_name', 'nodes[$1]$2 management port name'
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.service_tag', 'nodes[$1]$2.serial_number'
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.idrac_ip', 'nodes[$1]$2.bmc.ip_address'
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.ip_assignment', 'nodes[$1]$2 management port ip_assignment'
    $m = $m -replace 'cluster_nodes\[(\d+)\]( \([^)]*\))?\.maintenance_address', 'nodes[$1]$2 provisioning port ip_address'
    # Schema 5.4 keys keep their names under provisioning.simplified.
    $m = $m -replace '\bztp\.(isolate_san_adapters|enable_embedded_nics|create_resource_group|configuration_name|managed_resource_group_name|apply_site_settings|use_key_vault_configuration|assign_provisioning_roles|assign_hci_rp_role|network_kind|site_mode|deployment_name|skip_azure_check|include_preview|max_train|retry_provision_os|ntp|usb_image|maintenance_environment|timeouts)\b', 'provisioning.simplified.$1'
    $m = $m.Replace('ztp.share_account_name', 'provisioning.simplified.media_share.account_name').Replace('ztp.keep_share', 'provisioning.simplified.media_share.keep')
    $m = $m.Replace('ztp.rfs_write_attribute', 'hardware.bmc.rfs_write_attribute').Replace('ztp.verify_bmc_certificate', 'hardware.bmc.verify_certificate')
    $map = [ordered]@{
        'ztp.maintenance_password_secret'              = 'provisioning.simplified.maintenance_password'
        'cluster_nodes'                                = 'nodes'
        'azure_identity.azure_tenant_id'               = 'azure.tenant_id'
        'azure_resources.location'                     = 'azure.location'
        'network_intents.management.'                  = 'networking.management.'
        'network_intents.outbound.path'                = 'scenario.outbound_path'
        'network_intents.outbound.'                    = 'networking.outbound.'
        'ztp.subscription_id'                          = 'azure.subscription_id (or provisioning.simplified.subscription_id)'
        'ztp.resource_group'                           = 'azure.resource_group (or provisioning.simplified.resource_group)'
        'ztp.site_name'                                = 'provisioning.simplified.site_name'
        'ztp.time_zone'                                = 'site.time_zone'
        'ztp.provisioning_iso'                         = 'provisioning.simplified.maintenance_iso'
        'ztp.os_version'                               = 'provisioning.os_version'
        'ztp.share_name'                               = 'provisioning.simplified.media_share.name'
        'ztp.share_host or ztp.share_host_adapter'     = 'provisioning.simplified.media_share.host or host_adapter'
        'ztp.share_host_adapter'                       = 'provisioning.simplified.media_share.host_adapter'
        'ztp.share_host'                               = 'provisioning.simplified.media_share.host'
        'ztp.media_path'                               = 'provisioning.simplified.media_path'
        'ztp.evidence_path'                            = 'provisioning.simplified.evidence_path'
        'ztp.azl_rp_object_id'                         = 'azure.hci_resource_provider_object_id'
        'ztp.tags'                                     = 'tags'
        'ztp.admin_secret.username'                    = 'provisioning.simplified.admin.username'
        'ztp.admin_secret.vault'                       = 'provisioning.simplified.admin.password (keyvault://<vault>/<secret>)'
        'ztp.admin_secret.name'                        = 'provisioning.simplified.admin.password (keyvault://<vault>/<secret>)'
        'ztp.admin_secret.subscription_id'             = 'key_vaults[].subscription_id of the provisioning admin''s vault'
        'ztp.admin_secret.resource_group'              = 'key_vaults[].resource_group of the provisioning admin''s vault'
        'ztp.bmc_secret.username'                      = 'hardware.bmc.username'
        'ztp.bmc_secret.password'                      = 'hardware.bmc.password'
    }
    foreach ($k in $map.Keys) { $m = $m.Replace($k, $map[$k]) }
    return $m
}

function Read-ZtpInfrastructure {
    <#
    .SYNOPSIS
    Reads the file -InfrastructureFile names, the azurelocal-toolkit infrastructure.yml (schema 5), and returns the internal
    keys the scripts read.
    .DESCRIPTION
    Anything that isn't a schema 5 file (no _metadata.schema_version 5.x) is an input error (exit code 2) that names the
    file and points at the toolkit's example. The file is validated and mapped (ConvertFrom-ZtpInfrastructureV5); the
    result carries _source { format, schema_version, path, validator, problems, warnings, ignored, infrastructure },
    which Assert-ZtpEnvironment reports with the key check, in schema 5 paths. _source.infrastructure is the parsed file
    itself, for the secret resolver (key_vaults and secrets).
    Validation: the toolkit's Test-AzlInfrastructure when Find-ZtpToolkitModule finds the toolkit (its errors and warnings,
    with their rule IDs), always followed by Test-ZtpInfrastructureV5 for what ZTP itself needs.
    .PARAMETER ToolkitModulePath
    The toolkit's AzlInfrastructure.psm1. Default: Find-ZtpToolkitModule. 'none' skips the toolkit.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ToolkitModulePath
    )
    $data = Read-ZtpEnvironmentFile -Path $Path
    $full = (Resolve-Path -LiteralPath $Path).Path
    $version = [string](Get-ZtpEnvValue -Environment $data -Path '_metadata.schema_version')
    if ($version -notmatch '^5\.\d+\.\d+$') {
        $found = if ($version) { "_metadata.schema_version is '$version'" } else { 'it has no _metadata.schema_version' }
        throw (New-ZtpInputError "'$full' isn't an infrastructure file in schema 5 ($found). ZTP reads only the azurelocal-toolkit infrastructure.yml, schema 5.x; start from $($script:ZtpToolkitExample).")
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $module = if ($ToolkitModulePath -eq 'none') { $null } elseif ($ToolkitModulePath) { $ToolkitModulePath } else { Find-ZtpToolkitModule }
    $validator = 'built-in'
    if ($module) {
        if (-not (Test-Path -LiteralPath $module -PathType Leaf)) { throw "The toolkit module $module doesn't exist." }
        Import-Module $module -Force -ErrorAction Stop
        foreach ($finding in @(Test-AzlInfrastructure -Path $full)) {
            # The toolkit's AZL-016 still says the Arc gateway isn't supported with simplified machine provisioning. ZTP supports
            # it (Learn: Register Azure Local with Azure Arc using Arc gateway, 2506 and later; DC-025), so that one finding is
            # not a problem here. The government-cloud half of AZL-016 stays. Drop this when the toolkit rule is fixed.
            if ($finding.Id -eq 'AZL-016' -and [string]$finding.Message -like "*isn't supported with simplified machine provisioning*") { continue }
            $line = "$($finding.Id) $($finding.Path): $($finding.Message)"
            if ($finding.Severity -eq 'error') { $problems.Add($line) } elseif ($finding.Severity -eq 'warning') { $warnings.Add($line) }
        }
        $validator = "azurelocal-toolkit ($module)"
    }
    foreach ($p in @(Test-ZtpInfrastructureV5 -Data $data)) { $problems.Add($p) }
    # The toolkit's AZL-024 stops Mode C without a DHCP provisioning port; without the toolkit, ZTP's own check does.
    if (-not $module) { foreach ($p in @(Test-ZtpV5ManagementReach -Data $data)) { $problems.Add($p) } }
    $env_ = ConvertFrom-ZtpInfrastructureV5 -Data $data
    $env_['_source'] = [ordered]@{
        format = 'schema5'; schema_version = $version; path = $full; validator = $validator; problems = $problems.ToArray(); warnings = $warnings.ToArray()
        ignored = @()
        infrastructure = $data
    }
    return $env_
}
