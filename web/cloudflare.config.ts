import { defineConfig } from 'cf/config'

const targets = {
  preview: {
    name: 'filecoindataportal-preview',
    workersDev: true,
  },
  production: {
    name: 'filecoindataportal',
    workersDev: false,
    domains: ['filecoindataportal.xyz'],
  },
  'foc-preview': {
    name: 'filecoindataportal-foc-preview',
    workersDev: true,
  },
  'foc-production': {
    name: 'filecoindataportal-foc',
    workersDev: false,
    domains: ['foc.filecoindataportal.xyz'],
  },
}

type Target = keyof typeof targets

export default defineConfig(({ mode }) => {
  const key = (mode ?? 'preview') as Target
  if (!(key in targets)) throw new Error(`Unknown deploy mode: ${mode}`)
  return {
    accountId: 'fbe814d4a37d3d3d7fcfeec0ab929ff6',
    worker: {
      compatibilityDate: '2026-12-08',
      previewUrls: false,
      assets: {
        htmlHandling: 'drop-trailing-slash',
        notFoundHandling: '404-page',
      },
      ...targets[key],
    },
  }
})
