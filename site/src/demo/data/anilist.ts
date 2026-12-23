import type { Airing, Chart, Season } from '../types';
import { excluded, excludedGenres } from './exclude';
import { getJSON } from './http';

export interface Media {
	id: number;
	title: { romaji: string | null; english: string | null; native: string | null };
	synonyms: string[];
	description: string | null;
	startDate: { year: number | null; month: number | null; day: number | null };
	season: string | null;
	seasonYear: number | null;
	format: string | null;
	status: string | null;
	episodes: number | null;
	duration: number | null;
	averageScore: number | null;
	popularity: number | null;
	favourites: number | null;
	genres: string[];
	source: string | null;
	countryOfOrigin: string | null;
	isAdult: boolean;
	coverImage: { extraLarge: string | null; color: string | null };
	bannerImage: string | null;
	nextAiringEpisode: { episode: number; airingAt: number } | null;
	tags: { name: string; rank: number; isGeneralSpoiler: boolean; isMediaSpoiler: boolean }[];
	studios: { nodes: { name: string }[] };
	relations: { edges: { relationType: string; node: { id: number; type: string } }[] };
	recommendations: { nodes: { mediaRecommendation: { id: number } | null }[] };
}

/** Each chart's length. */
const perChart = 20;
const names = ['WINTER', 'SPRING', 'SUMMER', 'FALL'];

/** The app's seasons (`AnimeSeason`). */
export function seasons(date = new Date()): { now: Season; next: Season } {
	const index = Math.floor(date.getUTCMonth() / 3);
	const year = date.getUTCFullYear();
	return {
		now: { season: names[index], year },
		next: { season: names[(index + 1) % 4], year: index === 3 ? year + 1 : year },
	};
}

/** AniList allows 30 requests a minute. */
const pause = 2200;
let last = 0;

async function ask(query: string, variables: object): Promise<any> {
	await new Promise((done) => setTimeout(done, Math.max(0, last + pause - Date.now())));
	last = Date.now();
	const answer = await getJSON('https://graphql.anilist.co', {
		method: 'POST',
		headers: { 'content-type': 'application/json', accept: 'application/json' },
		body: JSON.stringify({ query, variables }),
	});
	if (!answer?.data) throw new Error('AniList gave no data');
	return answer.data;
}

const chartQuery = `
query($sort: [MediaSort], $status: MediaStatus, $season: MediaSeason, $year: Int, $without: [String]) {
	Page(perPage: 40) {
		media(type: ANIME, isAdult: false, sort: $sort, status: $status, season: $season, seasonYear: $year, genre_not_in: $without) {
			id
			coverImage { extraLarge }
		}
	}
}`;

/** Home's charts, sorted as the app asks for them (`AnimeHomeFeed.search`), without anime that have no cover yet. */
export async function charts(): Promise<Record<Chart, number[]>> {
	const { now, next } = seasons();
	const searches: Record<Chart, object> = {
		trending: { sort: ['TRENDING_DESC', 'POPULARITY_DESC'] },
		airingNow: { sort: ['POPULARITY_DESC'], status: 'RELEASING' },
		thisSeason: { sort: ['POPULARITY_DESC'], season: now.season, year: now.year },
		nextSeason: { sort: ['POPULARITY_DESC'], season: next.season, year: next.year },
		popular: { sort: ['POPULARITY_DESC'] },
	};
	const found = {} as Record<Chart, number[]>;
	for (const [chart, search] of Object.entries(searches)) {
		const { Page } = await ask(chartQuery, { ...search, without: excludedGenres });
		found[chart as Chart] = (Page.media as Media[])
			.filter((media) => hasCover(media) && !excluded.has(media.id))
			.slice(0, perChart)
			.map((media) => media.id);
	}
	return found;
}

/** AniList's stand-in for a missing cover says "No image". */
const hasCover = (media: Pick<Media, 'coverImage'>) => !!media.coverImage.extraLarge && !media.coverImage.extraLarge.includes('/default.');

const mediaQuery = `
query($ids: [Int]) {
	Page(perPage: 50) {
		media(id_in: $ids, type: ANIME) {
			id
			title { romaji english native }
			synonyms
			description(asHtml: false)
			startDate { year month day }
			season seasonYear format status episodes duration
			averageScore popularity favourites genres source countryOfOrigin isAdult
			coverImage { extraLarge color }
			bannerImage
			nextAiringEpisode { episode airingAt }
			tags { name rank isGeneralSpoiler isMediaSpoiler }
			studios(sort: NAME, isMain: true) { nodes { name } }
			relations { edges { relationType(version: 2) node { id type } } }
			recommendations(page: 1, perPage: 16, sort: RATING_DESC) { nodes { mediaRecommendation { id } } }
		}
	}
}`;

export async function media(ids: number[]): Promise<Media[]> {
	const found: Media[] = [];
	for (let start = 0; start < ids.length; start += 50) {
		const { Page } = await ask(mediaQuery, { ids: ids.slice(start, start + 50) });
		found.push(...Page.media);
	}
	// Asked for already, but this is the front page: once more on what came.
	return found.filter((media) => !media.isAdult && !media.genres.some((genre) => excludedGenres.includes(genre)));
}

const airingQuery = `
query($ids: [Int], $from: Int, $to: Int, $page: Int) {
	Page(page: $page, perPage: 50) {
		pageInfo { hasNextPage }
		airingSchedules(mediaId_in: $ids, airingAt_greater: $from, airingAt_lesser: $to, sort: TIME) { mediaId episode airingAt }
	}
}`;

/** When their episodes air, from two weeks ago to in six weeks: the schedule stays right if a refresh is missed. */
export async function airings(ids: number[]): Promise<Map<number, Airing[]>> {
	const day = 86_400;
	const now = Math.floor(Date.now() / 1000);
	const found = new Map<number, Airing[]>();
	for (let page = 1; page <= 12; page++) {
		const { Page } = await ask(airingQuery, { ids, from: now - 14 * day, to: now + 42 * day, page });
		for (const { mediaId, episode, airingAt } of Page.airingSchedules) {
			found.set(mediaId, [...(found.get(mediaId) ?? []), [episode, airingAt]]);
		}
		if (!Page.pageInfo.hasNextPage) break;
	}
	return found;
}
