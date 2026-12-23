import { defineConfig } from 'cf/config';

export default defineConfig({
	worker: {
		name: 'bocchiplayer',
		compatibilityDate: '2026-12-22',
		domains: ['bocchiplayer.holo.ovh'],
		assets: { notFoundHandling: '404-page' },
	},
});
