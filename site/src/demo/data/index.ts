import type { Card, Details, HomeData, Viewing } from '../types';
import { account, type Watched } from './account';
import { Pictures, type Picture } from './pictures';
import { snapshot, type Snapshot, type SnapshotAnime } from './snapshot';

export interface Demo {
	home: HomeData;
	details: Details[];
	pictures: string[];
	snapshot: Snapshot;
}

let made: Promise<Demo | null> | undefined;

/** The demo's data, made once per build. Null when no service answers and there is no older copy. */
export const demo = (site: URL | undefined) => (made ??= make(site));

const titleOf = ({ media: { title } }: SnapshotAnime) => title.english || title.romaji || title.native || 'Untitled';

/** AniList's descriptions without their HTML, and without where they are from. */
function plain(text: string | null): string | null {
	if (!text) return null;
	const entities: Record<string, string> = { '&amp;': '&', '&quot;': '"', '&#039;': "'", '&lt;': '<', '&gt;': '>', '&mdash;': '—' };
	return (
		text
			.replace(/<br\s*\/?>/gi, '\n')
			.replace(/<[^>]+>/g, '')
			.replace(/&(amp|quot|#039|lt|gt|mdash);/g, (entity) => entities[entity])
			.replace(/\n\s*\(Source:[\s\S]*$/i, '')
			.replace(/\n\s*Notes?:[\s\S]*$/i, '')
			.replace(/\s*\n\s*/g, '\n')
			.trim() || null
	);
}

const relationNames = ['PREQUEL', 'SEQUEL', 'PARENT', 'SIDE_STORY', 'ALTERNATIVE', 'SPIN_OFF', 'SUMMARY'];
/** "SIDE_STORY" → "Side Story" */
const readable = (name: string) => name.toLowerCase().replace(/_/g, ' ').replace(/\b\w/g, (letter) => letter.toUpperCase());

async function make(site: URL | undefined): Promise<Demo | null> {
	const data = await snapshot(site);
	if (!data) return null;
	const { entries, favourites, continueWatching, nextUp, history } = account(data);

	const pictures = new Pictures();
	for (const one of data.anime) {
		pictures.want(one.media.coverImage.extraLarge, 'cover');
		pictures.want(one.backdrop ?? one.media.bannerImage, 'backdrop');
		pictures.want(one.logo, 'logo');
		for (const episode of one.episodes) pictures.want(episode.image, 'episode');
	}
	const { count, missing } = await pictures.collect();
	console.log(`[demo] ${count} pictures${missing ? `, ${missing} missing` : ''}`);

	// A card without a cover is left out, everywhere.
	const shown = new Map<number, { one: SnapshotAnime; cover: Picture }>();
	for (const one of data.anime) {
		const cover = pictures.get(one.media.coverImage.extraLarge, 'cover');
		if (cover) shown.set(one.media.id, { one, cover });
	}
	const backdropOf = (one: SnapshotAnime) => pictures.get(one.backdrop ?? one.media.bannerImage, 'backdrop')?.src ?? null;
	const known = (ids: number[]) => ids.filter((id) => shown.has(id));

	const cards = [...shown.values()].map(({ one, cover }): Card => {
		const { media } = one;
		const title = titleOf(one);
		const { year, month, day } = media.startDate;
		const trending = data.charts.trending.indexOf(media.id);
		return {
			id: media.id,
			title,
			other: [...new Set([media.title.romaji, media.title.english, media.title.native])].filter((other): other is string => !!other && other !== title),
			format: media.format,
			status: media.status,
			episodes: media.episodes,
			aired: one.aired,
			score: media.averageScore,
			popularity: media.popularity ?? 0,
			favourites: media.favourites ?? 0,
			trending: trending < 0 ? null : trending,
			genres: media.genres,
			season: media.season,
			year: media.seasonYear ?? year,
			released: (year ?? 0) * 10000 + (month ?? 0) * 100 + (day ?? 0),
			country: media.countryOfOrigin,
			color: media.coverImage.color,
			cover: cover.src,
			airings: one.airings,
			entry: entries.get(media.id),
		};
	});

	const details = [...shown.values()].map(({ one }): Details => {
		const { media } = one;
		const logo = pictures.get(one.logo, 'logo');
		return {
			id: media.id,
			description: plain(media.description),
			backdrop: backdropOf(one),
			seasonName: one.seasonName,
			logo,
			minutes: media.duration ?? 0,
			favourite: favourites.has(media.id),
			source: media.source && readable(media.source),
			studios: media.studios.nodes.map((studio) => studio.name),
			tags: media.tags.filter((tag) => !tag.isGeneralSpoiler && !tag.isMediaSpoiler).slice(0, 16).map((tag) => tag.name),
			episodeList: one.episodes.map((episode) => ({ ...episode, image: pictures.get(episode.image, 'episode')?.src ?? null })),
			related: media.relations.edges
				.filter(({ node }) => node.type === 'ANIME' && shown.has(node.id))
				.sort((a, b) => order(a.relationType) - order(b.relationType))
				.map(({ node, relationType }) => ({ id: node.id, relation: readable(relationType) })),
			recommended: known(media.recommendations.nodes.flatMap((node) => node.mediaRecommendation?.id ?? [])),
		};
	});

	const viewing = ({ id, episode, position, hoursAgo }: Watched): Viewing => {
		const { one } = shown.get(id)!;
		const its = one.episodes.find((known) => known.n === episode)!;
		return { id, episode, position, hoursAgo, title: its.title, minutes: its.minutes, image: pictures.get(its.image, 'episode')?.src ?? backdropOf(one) };
	};
	const viewings = (watched: Watched[]) => watched.filter(({ id }) => shown.has(id)).map(viewing);

	return {
		snapshot: data,
		pictures: pictures.names(),
		details,
		home: {
			cards,
			banner: known(data.charts.trending)
				.flatMap((id) => {
					const { one } = shown.get(id)!;
					const picture = backdropOf(one);
					// Two lines of it are shown.
					return picture ? [{ id, picture, description: plain(one.media.description)?.replace(/\n/g, ' ').slice(0, 260) ?? null }] : [];
				})
				.slice(0, 8),
			continueWatching: viewings(continueWatching),
			nextUp: viewings(nextUp),
			history: viewings(history),
			charts: Object.fromEntries(Object.entries(data.charts).map(([chart, ids]) => [chart, known(ids)])) as HomeData['charts'],
			season: data.season,
		},
	};
}

const order = (relation: string) => (relationNames.indexOf(relation) + 100) % 100;
