import { defineConfig } from 'vitepress'

// The sidebar is this site's only page navigation. The top bar carries site-wide links only
// (azurelocal.cloud, the sibling tools, GitHub), so it doesn't repeat the sidebar.
const tools = [
  {
    text: 'Plan and assess',
    items: [
      { text: 'Surveyor', link: 'https://azurelocal.cloud/azurelocal-surveyor/' },
      { text: 'Ranger', link: 'https://azurelocal.cloud/azurelocal-ranger/' }
    ]
  },
  {
    text: 'Deploy',
    items: [
      { text: 'Beacon', link: 'https://azurelocal.cloud/azurelocal-beacon/' },
      { text: 'Zero Touch Provisioning (ZTP)', link: 'https://azurelocal.cloud/azurelocal-ztp/' },
      { text: 'Sonar', link: 'https://azurelocal.cloud/azurelocal-sonar/' },
      { text: 'Toolkit', link: 'https://azurelocal.cloud/azurelocal-toolkit/' }
    ]
  },
  {
    text: 'Operate and test',
    items: [
      { text: 'Load Testing Framework', link: 'https://azurelocal.cloud/azurelocal-loadtools/' },
      { text: 'S2D Cartographer', link: 'https://azurelocal.cloud/azurelocal-s2d-cartographer/' }
    ]
  }
]

export default defineConfig({
  ignoreDeadLinks: false,
  base: '/azurelocal-ztp/',
  title: 'Azure Local ZTP',
  description: 'Zero-touch provisioning for Azure Local: from bare machines to provisioned, Arc-connected nodes.',
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/azurelocal-ztp/assets/images/azurelocal-ztp-icon.svg' }]
  ],
  themeConfig: {
    logo: '/assets/images/azurelocal-ztp-icon.svg',
    siteTitle: 'Azure Local ZTP',
    nav: [
      { text: 'azurelocal.cloud', link: 'https://azurelocal.cloud/' },
      { text: 'Tools', items: tools }
    ],
    sidebar: [
      {
        text: 'Start here',
        items: [
          { text: 'Overview', link: '/overview' }
        ]
      },
      {
        text: 'Concepts',
        items: [
          { text: 'Design and architecture', link: '/concepts/architecture' },
          { text: 'Bootstrap media', link: '/concepts/bootstrap-media' },
          { text: 'Virtual USB and vouchers', link: '/concepts/virtual-usb-and-vouchers' },
          { text: 'Azure provisioning from vouchers', link: '/concepts/azure-provisioning' }
        ]
      },
      {
        text: 'Prerequisites',
        items: [
          { text: 'Prerequisites', link: '/prerequisites/' },
          { text: 'Toolkit dependency', link: '/prerequisites/toolkit' },
          { text: 'Check the BMC to share path (TCP 445)', link: '/prerequisites/bmc-to-share-check' }
        ]
      },
      {
        text: 'Runbook',
        items: [
          { text: 'Operator guide', link: '/runbook/operator-guide' },
          { text: 'Monitoring a run', link: '/runbook/monitoring' },
          { text: 'Running from a pipeline', link: '/runbook/pipelines' }
        ]
      },
      {
        text: 'Reference',
        items: [
          { text: 'Stage reference', link: '/reference/stages/' },
          { text: 'SBE and network drivers (Sbe)', link: '/reference/stages/sbe-and-drivers' },
          { text: 'Orchestrator reference', link: '/reference/orchestrator' },
          { text: 'Script parameter reference', link: '/reference/script-parameters' },
          { text: 'Handoff schema', link: '/reference/handoff' },
          { text: 'Master infrastructure.yml (schema 5)', link: '/reference/infrastructure-schema-5' },
          { text: 'Infrastructure file reference', link: '/reference/environment-file' },
          { text: 'Variables audit', link: '/reference/variables-audit' }
        ]
      },
      {
        text: 'Troubleshooting',
        items: [
          { text: 'Troubleshooting and known issues', link: '/troubleshooting/' },
          { text: 'One node often fails the TO2 step', link: '/troubleshooting/to2-failures' }
        ]
      },
      {
        text: 'Appendix',
        items: [
          { text: 'Appendices', link: '/appendix/' },
          { text: 'A. API reference', link: '/appendix/api-reference' },
          { text: 'B. Configurator app API', link: '/appendix/configurator-app-api' }
        ]
      },
      {
        text: 'Legacy and other guides',
        collapsed: true,
        items: [
          { text: 'Azure portal provisioning (superseded)', link: '/legacy/azure-portal-provisioning' },
          { text: 'Single-node S2D deployment (out of ZTP scope, reference only)', link: '/legacy/single-node-s2d-deployment' }
        ]
      }
    ],
    outline: { level: [2, 3] },
    search: { provider: 'local' },
    socialLinks: [
      { icon: 'github', link: 'https://github.com/AzureLocal/azurelocal-ztp' }
    ],
    editLink: {
      pattern: 'https://github.com/AzureLocal/azurelocal-ztp/edit/main/docs/:path',
      text: 'Edit this page on GitHub'
    },
    footer: {
      message: 'Released under the MIT License.',
      copyright: 'Copyright © Hybrid Cloud Solutions & AzureLocal'
    }
  }
})
