// @ts-check
import { defineConfig } from 'astro/config';
import preact from '@astrojs/preact';
import starlight from '@astrojs/starlight';
import starlightAeo from 'astro-aeo/starlight';

// The site's address, for shared links and the sitemap. Also in cloudflare.config.ts (`domains`).
const site = 'https://bocchiplayer.holo.ovh';

const repository = 'https://github.com/fragilebody/BocchiPlayer';

const description =
	'A native anime player for macOS, iPhone and iPad, with BitTorrent and online streaming, and AniList.';

export default defineConfig({
	site,
	integrations: [
		preact(),
		starlight({
			title: 'BocchiPlayer',
			description,
			logo: { src: '../Sources/AppIcon.icon/Assets/Bocchi.svg', alt: '' },
			social: [{ icon: 'github', label: 'GitHub', href: repository }],
			editLink: { baseUrl: `${repository}/edit/main/site/` },
			customCss: ['./src/styles/custom.css'],
			components: { Search: './src/components/Search.astro' },
			plugins: [
				starlightAeo({
					aeo: {
						site: {
							profile: {
								enabled: true,
								entityType: 'SoftwareApplication',
								name: 'BocchiPlayer',
								description,
								logo: `${site}/favicon.svg`,
								sameAs: [repository],
							},
						},
						discovery: {
							robots: {
								enabled: true,
								policy: 'open',
							},
						},
					},
				}),
			],
			head: [
				{ tag: 'meta', attrs: { property: 'og:image', content: `${site}/social.png` } },
				{ tag: 'meta', attrs: { property: 'og:image:width', content: '1200' } },
				{ tag: 'meta', attrs: { property: 'og:image:height', content: '630' } },
				{ tag: 'meta', attrs: { property: 'og:image:alt', content: 'BocchiPlayer — native anime player for macOS, iPhone and iPad' } },
				{ tag: 'meta', attrs: { name: 'twitter:image', content: `${site}/social.png` } },
				{ tag: 'meta', attrs: { name: 'twitter:image:alt', content: 'BocchiPlayer — native anime player for macOS, iPhone and iPad' } },
			],
			sidebar: ['install', 'first-steps', 'sources', 'player', 'devices', 'shortcuts', 'troubleshooting', 'privacy', 'credits'],
		}),
	],
});
