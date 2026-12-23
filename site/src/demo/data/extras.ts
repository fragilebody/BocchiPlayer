import { getJSON } from './http';

interface ZipEpisode {
	title?: Record<string, string | null>;
	overview?: string;
	summary?: string;
	image?: string;
	runtime?: number;
	length?: number;
}

/** ani.zip: episode titles and pictures, and the anime's id at TMDB. */
export interface Zip {
	episodes?: Record<string, ZipEpisode>;
	mappings?: { type?: string; themoviedb_id?: string | number | null };
}

export const zip = (id: number): Promise<Zip | null> => getJSON(`https://api.ani.zip/mappings?anilist_id=${id}`);

/** The order the app takes titles in (`AniZipEpisode.bestTitle`). ani.zip writes apostrophes as backticks. */
export const zipTitle = (episode?: ZipEpisode) =>
	(episode?.title?.en || episode?.title?.['x-jat'] || episode?.title?.ja || null)?.replaceAll('`', "'") ?? null;

export interface Artwork {
	backdrop: string | null;
	logo: string | null;
}

/** TMDB's read access token, or its shorter API key. Without one, AniList's banners are used. */
const token = process.env.TMDB_TOKEN?.trim();

interface Image {
	file_path: string;
	iso_639_1: string | null;
	vote_average: number;
}

/** The list the app finds anime at TMDB with (KitaCore's `AnimeIDMap`), by AniList id. */
export async function tmdbPlaces(): Promise<Map<number, string>> {
	const places = new Map<number, string>();
	if (!token) return places;
	const list = await getJSON('https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json');
	for (const { anilist_id: anime, themoviedb_id: id } of list ?? []) {
		if (!anime || typeof id !== 'object' || !id) continue;
		const film = [id.movie].flat()[0];
		if (id.tv) places.set(anime, `tv/${id.tv}`);
		else if (film) places.set(anime, `movie/${film}`);
	}
	return places;
}

/** The backdrop and logo the app would pick (`TMDBImages`). */
export async function artwork(place: string | undefined, found: Zip | null): Promise<Artwork> {
	const id = found?.mappings?.themoviedb_id;
	place ??= id ? `${found.mappings?.type?.toUpperCase() === 'MOVIE' ? 'movie' : 'tv'}/${id}` : undefined;
	if (!token || !place) return { backdrop: null, logo: null };
	const query = new URLSearchParams({ include_image_language: 'en,ja,null' });
	const isReadToken = token.includes('.');
	if (!isReadToken) query.set('api_key', token);
	const images = await getJSON(`https://api.themoviedb.org/3/${place}/images?${query}`, {
		headers: { accept: 'application/json', ...(isReadToken ? { authorization: `Bearer ${token}` } : {}) },
	});
	const best = (list: Image[] | undefined, languages: (string | null)[]) => {
		const sorted = [...(list ?? [])].sort((a, b) => b.vote_average - a.vote_average);
		// Logos also come as SVG, which `sharp` may not read.
		const usable = sorted.filter((image) => !image.file_path.endsWith('.svg'));
		return languages.map((language) => usable.find((image) => image.iso_639_1 === language)).find(Boolean) ?? null;
	};
	const url = (image: Image | null | undefined, size: string) => (image ? `https://image.tmdb.org/t/p/${size}${image.file_path}` : null);
	return {
		backdrop: url(best(images?.backdrops, [null, 'en', 'ja']), 'original'),
		logo: url(best(images?.logos, ['en', 'ja', null]), 'w500'),
	};
}
