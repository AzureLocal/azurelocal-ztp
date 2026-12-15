#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0'; MaximumVersion = '5.99.99' }
# Scope: Validate ZTP pipeline examples and documentation meet federated-identity, no-secret, and hand-off artifact requirements.
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'ZTP pipeline examples and hand-off' {
    BeforeAll {
        $script:examplesDir = Join-Path $PSScriptRoot '..' '..' 'examples' 'pipelines'
        $script:github      = Get-Content -Raw (Join-Path $script:examplesDir 'github-actions.yml')
        $script:gitlab      = Get-Content -Raw (Join-Path $script:examplesDir 'gitlab-ci.yml')
        $script:azureDevOps = Get-Content -Raw (Join-Path $script:examplesDir 'azure-pipelines.yml')

        $script:pipelinesDoc = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'docs' 'runbook' 'pipelines.md')
        $script:prereqDoc   = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'docs' 'prerequisites' 'index.md')

        $script:_oldInfraFile  = $env:INFRASTRUCTURE_FILE
        $script:_oldRunnerTemp = $env:RUNNER_TEMP
        $script:_oldGitlabToken = $env:AZURE_ID_TOKEN
    }

    AfterAll {
        if ($null -ne $script:_oldInfraFile) {
            $env:INFRASTRUCTURE_FILE = $script:_oldInfraFile
        }
        else {
            $env:INFRASTRUCTURE_FILE = $null
        }

        if ($null -ne $script:_oldRunnerTemp) {
            $env:RUNNER_TEMP = $script:_oldRunnerTemp
        }
        else {
            $env:RUNNER_TEMP = $null
        }

        if ($null -ne $script:_oldGitlabToken) {
            $env:AZURE_ID_TOKEN = $script:_oldGitlabToken
        }
        else {
            $env:AZURE_ID_TOKEN = $null
        }
    }

    Describe 'Cross-example secret and identity checks' {
        It 'Does not contain managed identity settings' {
            foreach ($content in @($script:github, $script:gitlab, $script:azureDevOps)) {
                $content | Should -Not -Match 'UseManagedIdentity'
                $content | Should -Not -Match 'ManagedIdentityId'
            }
        }

        It 'Does not contain password or client secret references' {
            foreach ($content in @($script:github, $script:gitlab, $script:azureDevOps)) {
                $content | Should -Not -Match 'ClientSecret|client-secret|AZURE_CLIENT_SECRET|ServicePrincipalSecret|-Password'
            }
        }

        It 'Does not contain literal GUIDs' {
            foreach ($content in @($script:github, $script:gitlab, $script:azureDevOps)) {
                $content | Should -Not -Match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
            }
        }
    }

    Describe 'github-actions.yml' {
        It 'Declares id-token: write at the top level' {
            $script:github | Should -Match '(?s)(?m)^permissions:\s*\r?\n.*id-token:\s*write'
        }

        It 'Uses azure/login@v2 exactly twice' {
            ([regex]::Matches($script:github, 'uses:\s+azure/login@v2')).Count | Should -Be 2
        }

        It 'Uses vars for Azure tenant, client and subscription IDs' {
            $script:github | Should -Match 'vars\.AZURE_CLIENT_ID'
            $script:github | Should -Match 'vars\.AZURE_TENANT_ID'
            $script:github | Should -Match 'vars\.AZURE_SUBSCRIPTION_ID'
        }

        It 'Uploads the hand-off artifact with expected settings' {
            $script:github | Should -Match 'uses:\s+actions/upload-artifact@v4'
            $script:github | Should -Match 'name:\s+ztp-handoff'
            $script:github | Should -Match 'path:\s+\$\{\{\s*runner\.temp\s*\}\}/ztp-handoff'
            $script:github | Should -Match 'retention-days:\s*7'
            $script:github | Should -Match 'if-no-files-found:\s*error'
        }

        It 'Copies *.ztp-handoff.json and uploads after the execute step' {
            $script:github | Should -Match 'Copy-Item.*\*\.ztp-handoff\.json'
            $executeIndex = $script:github.IndexOf('Invoke-ZtpEnvironment.ps1 -Execute')
            $uploadIndex  = $script:github.IndexOf('uses: actions/upload-artifact@v4')
            $executeIndex | Should -BeGreaterThan -1
            $uploadIndex  | Should -BeGreaterThan $executeIndex
        }
    }

    Describe 'gitlab-ci.yml' {
        It 'Declares id_tokens in both plan and execute jobs' {
            $script:gitlab | Should -Match '(?s)(?:^|\n)\s*\.?plan\s*:.*?id_tokens:\s*\r?\n\s+AZURE_ID_TOKEN:\s*\r?\n\s+aud:\s*api://AzureADTokenExchange'
            $script:gitlab | Should -Match '(?s)(?:^|\n)\s*\.?execute\s*:.*?id_tokens:\s*\r?\n\s+AZURE_ID_TOKEN:\s*\r?\n\s+aud:\s*api://AzureADTokenExchange'
        }

        It 'Connects with a federated token' {
            $script:gitlab | Should -Match 'Connect-AzAccount\s+-ServicePrincipal'
            $script:gitlab | Should -Match '-FederatedToken\s+\$env:AZURE_ID_TOKEN'
        }

        It 'Keeps execute job artifacts for 7 days with developer access' {
            $script:gitlab | Should -Match '(?s)(?:^|\n)\s*\.?execute\s*:.*?artifacts:.*?paths:.*?-\s+ztp-handoff/'
            $script:gitlab | Should -Match 'expire_in:\s*7\s+days'
            $script:gitlab | Should -Match 'access:\s*developer'
        }

        It 'Keeps the execute job manual' {
            $script:gitlab | Should -Match '(?s)(?:^|\n)\s*\.?execute\s*:.*?when:\s*manual'
        }
    }

    Describe 'azure-pipelines.yml' {
        It 'Uses AzurePowerShell@5 at least twice' {
            ([regex]::Matches($script:azureDevOps, 'AzurePowerShell@5')).Count | Should -BeGreaterOrEqual 2
        }

        It 'Uses azureSubscription with the serviceConnection parameter at least twice' {
            ([regex]::Matches($script:azureDevOps, 'azureSubscription:\s*\$\{\{\s*parameters\.serviceConnection\s*\}\}')).Count | Should -BeGreaterOrEqual 2
        }

        It 'Declares a serviceConnection parameter' {
            $script:azureDevOps | Should -Match '(?s)parameters:.*?-\s+name:\s+serviceConnection'
        }
    }

    Describe 'docs/runbook/pipelines.md' {
        It 'Mentions federated credentials and azure/login' {
            $script:pipelinesDoc | Should -Match 'federated credential'
            $script:pipelinesDoc | Should -Match 'azure/login'
        }

        It 'Does not recommend managed identity on the same line' {
            $script:pipelinesDoc -split '\r?\n' | Where-Object { $_ -match 'Managed identity' } | ForEach-Object {
                $_ | Should -Not -Match 'recommended'
            }
        }

        It 'Contains the hand-off artifact section' {
            $script:pipelinesDoc | Should -Match '## Hand-off artifact'
            $script:pipelinesDoc | Should -Match 'ztp-handoff'
        }
    }

    Describe 'docs/prerequisites/index.md' {
        It 'Does not mention the legacy switch' {
            $script:prereqDoc | Should -Not -Match 'without -UseManagedIdentity'
        }

        It 'Mentions federated identity' {
            $script:prereqDoc | Should -Match 'federated'
        }
    }

    Describe 'Hand-off staging behaviour (mocked)' {
        BeforeAll {
            function ConvertFrom-Yaml {}
            function Connect-AzAccount {}

            function Get-GitHubHandoffScript {
                $lines = $script:github -split '\r?\n'
                $start = -1
                for ($i = 0; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '-\s+name:\s*Stage the hand-off files') {
                        $start = $i
                        break
                    }
                }
                $start | Should -BeGreaterThan -1

                $runIdx = -1
                $runIndent = 0
                for ($i = $start; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '^(\s+)run:\s*\|') {
                        $runIdx = $i
                        $runIndent = $matches[1].Length
                        break
                    }
                }
                $runIdx | Should -BeGreaterThan -1

                $bodyLines = @()
                for ($i = $runIdx + 1; $i -lt $lines.Count; $i++) {
                    $line = $lines[$i]
                    if ($line -match '^\s*$') {
                        $bodyLines += ''
                        continue
                    }
                    $indent = ([regex]::Match($line, '^\s*')).Length
                    if ($indent -le $runIndent) {
                        break
                    }
                    $bodyLines += $line.TrimStart()
                }

                return ($bodyLines -join "`n")
            }

            function Get-GitLabExecuteScriptBlocks {
                $lines = $script:gitlab -split '\r?\n'
                $executeStart = -1
                for ($i = 0; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '^\s*\.?execute\s*:') {
                        $executeStart = $i
                        break
                    }
                }
                $executeStart | Should -BeGreaterThan -1

                $scriptIdx = -1
                $scriptIndent = 0
                for ($i = $executeStart; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '^(\s+)script\s*:') {
                        $scriptIdx = $i
                        $scriptIndent = $matches[1].Length
                        break
                    }
                }
                $scriptIdx | Should -BeGreaterThan -1

                $blocks = @()
                $current = @()
                $inBlock = $false
                for ($i = $scriptIdx + 1; $i -lt $lines.Count; $i++) {
                    $line = $lines[$i]
                    if ($line -match '^\s*$') {
                        if ($inBlock) { $current += '' }
                        continue
                    }

                    $indent = ([regex]::Match($line, '^\s*')).Length
                    if ($indent -le $scriptIndent) {
                        break
                    }

                    if ($line -match '^\s*-\s*\|\s*$') {
                        if ($inBlock) { $blocks += ($current -join "`n") }
                        $current = @()
                        $inBlock = $true
                        continue
                    }

                    if ($inBlock) {
                        $current += $line.TrimStart()
                    }
                }

                if ($inBlock) { $blocks += ($current -join "`n") }
                return $blocks
            }
        }

        It 'GitHub execute job stages only *.ztp-handoff.json from the media ztp-state' {
            $body = Get-GitHubHandoffScript
            $body | Should -Not -BeNullOrEmpty

            $infraFile = Join-Path $TestDrive 'infrastructure.yaml'
            $media = Join-Path $TestDrive 'media'
            $env:INFRASTRUCTURE_FILE = $infraFile
            $env:RUNNER_TEMP = Join-Path $TestDrive 'runner-temp'

            New-Item -ItemType File -Path $infraFile -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $media 'ztp-state') -Force | Out-Null
            New-Item -ItemType File -Path (Join-Path $media 'ztp-state' 'a.ztp-handoff.json') -Force | Out-Null
            New-Item -ItemType File -Path (Join-Path $media 'ztp-state' 'b.txt') -Force | Out-Null

            Mock ConvertFrom-Yaml {
                return [pscustomobject]@{
                    provisioning = [pscustomobject]@{
                        simplified = [pscustomobject]@{
                            media_path = $media
                        }
                    }
                }
            }

            Mock Connect-AzAccount {}

            $sb = [scriptblock]::Create($body)
            & $sb

            Join-Path $env:RUNNER_TEMP 'ztp-handoff' 'a.ztp-handoff.json' | Should -Exist
            Join-Path $env:RUNNER_TEMP 'ztp-handoff' 'b.txt' | Should -Not -Exist
        }

        It 'GitLab execute job stages only *.ztp-handoff.json from the media ztp-state' {
            $blocks = Get-GitLabExecuteScriptBlocks
            $blocks.Count | Should -BeGreaterOrEqual 2
            $body = $blocks[1]
            $body | Should -Not -BeNullOrEmpty

            $infraFile = Join-Path $TestDrive 'infrastructure.yaml'
            $media = Join-Path $TestDrive 'media'
            $env:INFRASTRUCTURE_FILE = $infraFile
            $env:AZURE_ID_TOKEN = 'mock-token'

            New-Item -ItemType File -Path $infraFile -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $media 'ztp-state') -Force | Out-Null
            New-Item -ItemType File -Path (Join-Path $media 'ztp-state' 'a.ztp-handoff.json') -Force | Out-Null
            New-Item -ItemType File -Path (Join-Path $media 'ztp-state' 'b.txt') -Force | Out-Null

            Mock ConvertFrom-Yaml {
                return [pscustomobject]@{
                    provisioning = [pscustomobject]@{
                        simplified = [pscustomobject]@{
                            media_path = $media
                        }
                    }
                }
            }

            Mock Connect-AzAccount {}

            $sb = [scriptblock]::Create($body)
            try {
                Push-Location $TestDrive
                & $sb

                Join-Path $TestDrive 'ztp-handoff' 'a.ztp-handoff.json' | Should -Exist
                Join-Path $TestDrive 'ztp-handoff' 'b.txt' | Should -Not -Exist
            }
            finally {
                Pop-Location
            }
        }
    }
}
