import { defineConfig } from 'cf/config'

export default defineConfig({
  accountId: 'fbe814d4a37d3d3d7fcfeec0ab929ff6',
  worker: {
    name: 'ultrasoundstorage',
    compatibilityDate: '2026-12-08',
    workersDev: false,
    previewUrls: false,
    domains: ['ultrasoundstorage.filecoindataportal.xyz'],
  },
})
