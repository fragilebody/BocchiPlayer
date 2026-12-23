import { createHash } from 'node:crypto';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import path from 'node:path';
import sharp from 'sharp';
import { mapLimited } from './http';

/** Kept between builds, also by Cloudflare (its build cache). */
export const cacheFolder = path.resolve('node_modules/.astro/demo');
const folder = path.join(cacheFolder, 'pictures');

/** Pixels wide, for screens with two pixels per point. */
const kinds = {
	cover: { width: 300, quality: 76 },
	episode: { width: 480, quality: 70 },
	backdrop: { width: 1600, quality: 70 },
	logo: { width: 640, quality: 85 },
};
export type PictureKind = keyof typeof kinds;

export interface Picture {
	src: string;
	width: number;
	height: number;
}

/** Copies pictures to the site, so that visitors never fetch any from elsewhere. */
export class Pictures {
	private wanted = new Map<string, { url: string; kind: PictureKind }>();
	private found = new Map<string, Picture>();

	private static file(url: string, kind: PictureKind) {
		const { width, quality } = kinds[kind];
		return `${createHash('sha256').update(`${url} ${width} ${quality}`).digest('hex').slice(0, 16)}.webp`;
	}

	want(url: string | null | undefined, kind: PictureKind) {
		if (url) this.wanted.set(Pictures.file(url, kind), { url, kind });
	}

	/** Fetches what isn't here yet. One that can't be had is left out. */
	async collect() {
		await mkdir(folder, { recursive: true });
		let missing = 0;
		await mapLimited([...this.wanted], 12, async ([name, { url, kind }]) => {
			const picture = await this.fetch(name, url, kind).catch(() => null);
			if (picture) this.found.set(name, picture);
			else missing++;
		});
		return { count: this.found.size, missing };
	}

	private async fetch(name: string, url: string, kind: PictureKind): Promise<Picture | null> {
		const file = path.join(folder, name);
		let data = await readFile(file).catch(() => null);
		if (!data) {
			let response: Response | undefined;
			for (let attempt = 0; attempt < 3 && !response?.ok; attempt++) {
				response = await fetch(url, { signal: AbortSignal.timeout(30_000) }).catch(() => undefined);
				if (response && response.status >= 400 && response.status < 500) return null;
			}
			if (!response?.ok) return null;
			const { width, quality } = kinds[kind];
			let image = sharp(Buffer.from(await response.arrayBuffer()));
			// Logos come with empty space around them.
			if (kind === 'logo') image = image.trim();
			data = await image.resize({ width, withoutEnlargement: true }).webp({ quality }).toBuffer();
			await writeFile(`${file}.part`, data);
			await rename(`${file}.part`, file);
		}
		const { width, height } = await sharp(data).metadata();
		return { src: `/demo/pictures/${name}`, width: width!, height: height! };
	}

	get(url: string | null | undefined, kind: PictureKind): Picture | null {
		return url ? (this.found.get(Pictures.file(url, kind)) ?? null) : null;
	}

	names = () => [...this.found.keys()];

	static read = (name: string) => readFile(path.join(folder, name));
}
