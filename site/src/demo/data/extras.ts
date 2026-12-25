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
	/** TMDB's name of the show, when the anime is one season of several. */
	show: string | null;
}

/** Where an anime is at TMDB. */
export interface Place {
	path: string;
	/** Whether other seasons are there too, so that the pictures may be theirs. */
	isShared: boolean;
	/** The season at TVDB. */
	season: number | null;
	/** Its id at MyAnimeList. */
	mal: number | null;
}

/** TMDB's read access token, or its shorter API key. Without one, AniList's banners are used. */
const token = process.env.TMDB_TOKEN?.trim();

interface Image {
	file_path: string;
	iso_639_1: string | null;
	vote_average: number;
}

/** The list the app finds anime at TMDB with (KitaCore's `AnimeIDMap`), by AniList id. */
export async function tmdbPlaces(): Promise<Map<number, Place>> {
	const places = new Map<number, Place>();
	if (!token) return places;
	const list = await getJSON('https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json');
	const seasons = new Map<string, Set<number>>();
	for (const { anilist_id: anime, mal_id: mal, themoviedb_id: id, season, type } of list ?? []) {
		if (!anime || typeof id !== 'object' || !id || places.has(anime)) continue;
		const film = [id.movie].flat()[0];
		const path = id.tv ? `tv/${id.tv}` : film ? `movie/${film}` : null;
		if (!path) continue;
		places.set(anime, { path, isShared: false, season: season?.tvdb ?? null, mal: mal ?? null });
		if (id.tv && ['TV', 'ONA'].includes(type) && season?.tmdb !== 0) seasons.set(path, (seasons.get(path) ?? new Set()).add(anime));
	}
	for (const [anime, place] of places) place.isShared = [...(seasons.get(place.path) ?? [])].some((other) => other !== anime);
	return places;
}

/** Kitsu's banner, which is of one season (`KitsuClient`). */
async function banner(mal: number | null): Promise<string | null> {
	if (!mal) return null;
	const query = new URLSearchParams({ 'filter[externalSite]': 'myanimelist/anime', 'filter[externalId]': String(mal), include: 'item', 'fields[anime]': 'coverImage' });
	const answer = await getJSON(`https://kitsu.app/api/edge/mappings?${query}`, { headers: { accept: 'application/vnd.api+json' } });
	return answer?.included?.[0]?.attributes?.coverImage?.original ?? null;
}

/** The backdrop and logo the app would pick (`TMDBImages`): for one season of several, its own banner first. */
export async function artwork(place: Place | undefined, found: Zip | null): Promise<Artwork> {
	const id = found?.mappings?.themoviedb_id;
	const path = place?.path ?? (id ? `${found.mappings?.type?.toUpperCase() === 'MOVIE' ? 'movie' : 'tv'}/${id}` : undefined);
	if (!token || !path) return { backdrop: null, logo: null, show: null };
	const own = place?.isShared ? await banner(place.mal).catch(() => null) : null;
	const query = new URLSearchParams({ append_to_response: 'images', include_image_language: 'en,ja,null' });
	const isReadToken = token.includes('.');
	if (!isReadToken) query.set('api_key', token);
	const answer = await getJSON(`https://api.themoviedb.org/3/${path}?${query}`, {
		headers: { accept: 'application/json', ...(isReadToken ? { authorization: `Bearer ${token}` } : {}) },
	});
	const images = answer?.images;
	const best = (list: Image[] | undefined, languages: (string | null)[]) => {
		const sorted = [...(list ?? [])].sort((a, b) => b.vote_average - a.vote_average);
		// Logos also come as SVG, which `sharp` may not read.
		const usable = sorted.filter((image) => !image.file_path.endsWith('.svg'));
		return languages.map((language) => usable.find((image) => image.iso_639_1 === language)).find(Boolean) ?? null;
	};
	const url = (image: Image | null | undefined, size: string) => (image ? `https://image.tmdb.org/t/p/${size}${image.file_path}` : null);
	return {
		backdrop: own ?? url(best(images?.backdrops, [null, 'en', 'ja']), 'original'),
		logo: url(best(images?.logos, ['en', 'ja', null]), 'w500'),
		show: place?.isShared ? (answer?.name ?? null) : null,
	};
}
