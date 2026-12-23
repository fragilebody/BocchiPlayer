// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// The site's address. Shared links and the sitemap need it; also set `domains` in cloudflare.config.ts.
/** @type {string | undefined} */
const site = undefined;

const repository = 'https://github.com/fragilebody/BocchiPlayer';

export default defineConfig({
	site,
	integrations: [
		starlight({
			title: 'BocchiPlayer',
			description: 'A native macOS player for anime, with BitTorrent and online streaming, and AniList.',
			logo: { src: '../Sources/AppIcon.icon/Assets/Bocchi.svg', alt: '' },
			social: [{ icon: 'github', label: 'GitHub', href: repository }],
			editLink: { baseUrl: `${repository}/edit/main/site/` },
			customCss: ['./src/styles/custom.css'],
			components: { Search: './src/components/Search.astro' },
			head: site
				? [
						{ tag: 'meta', attrs: { property: 'og:image', content: `${site}/social.png` } },
						{ tag: 'meta', attrs: { name: 'twitter:image', content: `${site}/social.png` } },
					]
				: [],
			sidebar: ['install', 'first-steps', 'sources', 'player', 'shortcuts', 'troubleshooting'],
		}),
	],
});
