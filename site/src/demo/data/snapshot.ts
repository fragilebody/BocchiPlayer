import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { onDisk } from '../library';
import type { Airing, Chart, Season } from '../types';
import * as anilist from './anilist';
import { artwork, tmdbPlaces, zip, zipTitle, type Artwork } from './extras';
import { mapLimited } from './http';
import { cacheFolder } from './pictures';
import { seasonName } from './season';

/** Goes up when the shape below changes: older copies are then left alone. */
const version = 3;
/** Builds within this time share one copy, and ask nobody. */
const maxAge = 24 * 3600 * 1000;
/** The most episodes shown of one anime, the newest. The Library's need their first. */
const maxEpisodes = 26;

export interface SnapshotEpisode {
	n: number;
	title: string;
	overview: string | null;
	minutes: number;
	image: string | null;
}

export interface SnapshotAnime extends Omit<Artwork, 'show'> {
	media: anilist.Media;
	/** "Season 4", for one season of several. */
	seasonName: string | null;
	aired: number;
	airings: Airing[];
	episodes: SnapshotEpisode[];
}

/** Everything the services said. It is published with the site: the next build starts from it when they are down. */
export interface Snapshot {
	version: number;
	fetched: number;
	season: { now: Season; next: Season };
	charts: Record<Chart, number[]>;
	anime: SnapshotAnime[];
}

/** How many episodes can be played (`ALMedia.playableEpisodeCount`). */
function playable(media: anilist.Media, airings: Airing[]): number {
	if (media.format === 'MOVIE' && (media.episodes ?? 1) <= 1) return media.status === 'NOT_YET_RELEASED' ? 0 : 1;
	if (media.nextAiringEpisode) return Math.max(0, media.nextAiringEpisode.episode - 1);
	if (media.status === 'NOT_YET_RELEASED') return 0;
	const now = Date.now() / 1000;
	return media.episodes ?? Math.max(0, ...airings.filter(([, at]) => at <= now).map(([episode]) => episode));
}

async function ask(): Promise<Snapshot> {
	const charts = await anilist.charts();
	const found = await anilist.media([...new Set([...Object.values(charts).flat(), ...onDisk.map(({ id }) => id)])]);
	if (found.length < 30) throw new Error(`AniList has only ${found.length} anime`);
	const airings = await anilist.airings(found.filter((media) => media.status !== 'FINISHED').map((media) => media.id));
	let failures = 0;
	const failed = () => (failures++, null);
	const places = await tmdbPlaces().catch(failed);
	const anime = await mapLimited(found, 4, async (media): Promise<SnapshotAnime> => {
		const more = await zip(media.id).catch(failed);
		const place = places?.get(media.id);
		const pictures = await artwork(place, more).catch(failed);
		const own = airings.get(media.id) ?? [];
		const aired = playable(media, own);
		const first = onDisk.some(({ id }) => id === media.id) ? 1 : Math.max(1, aired - maxEpisodes + 1);
		return {
			media,
			seasonName: media.format === 'MOVIE' ? null : seasonName([media.title.english, media.title.romaji], pictures?.show ?? null, place?.season ?? null),
			aired,
			airings: own,
			backdrop: pictures?.backdrop ?? null,
			logo: pictures?.logo ?? null,
			episodes: Array.from({ length: Math.max(0, aired - first + 1) }, (_, index) => {
				const n = first + index;
				const episode = more?.episodes?.[n];
				const isFilm = media.format === 'MOVIE';
				return {
					n,
					title: (isFilm ? null : zipTitle(episode)) ?? `Episode ${n}`,
					overview: (episode?.overview || episode?.summary)?.trim() || null,
					minutes: episode?.runtime || episode?.length || media.duration || 0,
					image: episode?.image || null,
				};
			}),
		};
	});
	console.log(`[demo] ${anime.length} anime from AniList${failures ? `, ${failures} answers of ani.zip or TMDB missing` : ''}`);
	return { version, fetched: Date.now(), season: anilist.seasons(), charts, anime };
}

const kept = path.join(cacheFolder, 'snapshot.json');
const isUsable = (copy: any): copy is Snapshot => copy?.version === version && Array.isArray(copy.anime) && copy.anime.length > 0;

/** The copy of the last build here, or the one on the site, whichever is newer. */
async function lastCopy(site: URL | undefined): Promise<Snapshot | null> {
	const copies = await Promise.all([
		readFile(kept, 'utf8').then(JSON.parse).catch(() => null),
		site &&
			fetch(new URL('/demo/snapshot.json', site), { signal: AbortSignal.timeout(15_000) })
				.then((response) => (response.ok ? response.json() : null))
				.catch(() => null),
	]);
	return copies.filter(isUsable).sort((a, b) => b.fetched - a.fetched)[0] ?? null;
}

/** A copy less than a day old, else a new one, else the last one there was. Null when there is none at all. */
export async function snapshot(site: URL | undefined): Promise<Snapshot | null> {
	const last = await lastCopy(site);
	let current = last;
	if (!last || Date.now() - last.fetched > maxAge) {
		try {
			current = await ask();
		} catch (error) {
			console.warn(`[demo] No new data (${error instanceof Error ? error.message : error}). ${last ? 'Using the last copy.' : 'Showing the picture instead.'}`);
		}
	}
	if (!current) return null;
	await mkdir(cacheFolder, { recursive: true });
	await writeFile(kept, JSON.stringify(current));
	return current;
}
