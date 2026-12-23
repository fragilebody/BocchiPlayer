import { onDisk } from '../library';
import type { ListEntry, Viewing } from '../types';
import type { Snapshot, SnapshotAnime } from './snapshot';

/**
	The made-up account "Bocchi". What it watches is picked from the charts by each anime's id, so the
	account stays much the same from week to week.
*/
export interface Account {
	entries: Map<number, ListEntry>;
	favourites: Set<number>;
	continueWatching: Watched[];
	nextUp: Watched[];
	history: Watched[];
}

export type Watched = Pick<Viewing, 'id' | 'episode' | 'position' | 'hoursAgo'>;

/** The same number for the same id and purpose, 0…1. */
function chance(id: number, purpose: string): number {
	let hash = 2166136261;
	for (const char of `${id} ${purpose}`) hash = Math.imul(hash ^ char.charCodeAt(0), 16777619);
	hash = Math.imul(hash ^ (hash >>> 15), 2246822507);
	return ((hash ^ (hash >>> 13)) >>> 0) / 4294967296;
}

export function account({ charts, anime }: Snapshot): Account {
	const all = new Map(anime.map((one) => [one.media.id, one]));
	const entries = new Map<number, ListEntry>();
	// The Library's: the first is being watched and has its last episode on disk left, the others are done.
	onDisk.forEach(({ id, count }, index) => {
		const one = all.get(id);
		if (!one) return;
		if (index === 0) entries.set(id, { status: 'CURRENT', progress: count - 1, score: 0, updated: 0, started: 6 });
		else entries.set(id, { status: 'COMPLETED', progress: one.aired, score: 10, updated: 30, started: 60, completed: 30 });
	});

	function pick(ids: number[], count: number, isRight: (one: SnapshotAnime) => boolean, entry: (one: SnapshotAnime) => ListEntry) {
		ids.map((id) => all.get(id))
			.filter((one): one is SnapshotAnime => !!one && !entries.has(one.media.id) && isRight(one))
			.sort((a, b) => chance(a.media.id, 'pick') - chance(b.media.id, 'pick'))
			.slice(0, count)
			.forEach((one) => entries.set(one.media.id, entry(one)));
	}
	const score = ({ media }: SnapshotAnime, least = 7) =>
		Math.min(10, Math.max(least, Math.round((media.averageScore ?? 75) / 10 + chance(media.id, 'score') * 2 - 0.6)));
	const isSeries = (one: SnapshotAnime) => one.media.format !== 'MOVIE';
	const isFinished = (one: SnapshotAnime) => one.media.status === 'FINISHED';
	const hasPictures = (one: SnapshotAnime) => one.episodes.filter((episode) => episode.image).length >= 3;

	pick(charts.airingNow, 5, (one) => isSeries(one) && one.aired >= 3 && one.aired <= 60 && hasPictures(one), (one) => ({
		status: 'CURRENT',
		progress: Math.max(1, one.aired - Math.floor(chance(one.media.id, 'behind') * 3)),
		score: 0,
		updated: Math.floor(chance(one.media.id, 'updated') * 6),
		started: 40 + Math.floor(chance(one.media.id, 'started') * 30),
	}));
	pick(charts.popular, 2, (one) => isSeries(one) && isFinished(one) && one.aired >= 12 && hasPictures(one), (one) => ({
		status: 'REPEATING',
		progress: 3 + Math.floor(chance(one.media.id, 'progress') * 6),
		score: score(one, 9),
		updated: 1 + Math.floor(chance(one.media.id, 'updated') * 4),
		started: 500,
		completed: 420,
	}));
	pick(charts.popular, 9, isFinished, (one) => ({
		status: 'COMPLETED',
		progress: one.media.episodes ?? one.aired,
		score: score(one),
		updated: 20 + Math.floor(chance(one.media.id, 'updated') * 300),
		started: 400 + Math.floor(chance(one.media.id, 'started') * 100),
		completed: 20 + Math.floor(chance(one.media.id, 'updated') * 300),
	}));
	pick(charts.nextSeason, 7, () => true, (one) => ({ status: 'PLANNING', progress: 0, score: 0, updated: 5 + Math.floor(chance(one.media.id, 'updated') * 40) }));
	pick(charts.thisSeason, 3, () => true, (one) => ({ status: 'PLANNING', progress: 0, score: 0, updated: 5 + Math.floor(chance(one.media.id, 'updated') * 40) }));
	pick([...charts.airingNow, ...charts.popular], 2, (one) => isSeries(one) && one.aired >= 6, (one) => ({
		status: 'PAUSED',
		progress: 2 + Math.floor(chance(one.media.id, 'progress') * 3),
		score: 0,
		updated: 60 + Math.floor(chance(one.media.id, 'updated') * 60),
		started: 130,
	}));
	pick(charts.thisSeason, 1, (one) => isSeries(one) && one.aired >= 3, () => ({ status: 'DROPPED', progress: 2, score: 5, updated: 50, started: 60 }));

	const watching = [...entries].filter(([, entry]) => entry.status === 'CURRENT' || entry.status === 'REPEATING').map(([id]) => all.get(id)!);
	watching.sort((a, b) => entries.get(a.media.id)!.updated - entries.get(b.media.id)!.updated || a.media.id - b.media.id);
	/** The next episode of what is being watched, when it is out. */
	const next = watching
		.map((one) => ({ one, episode: entries.get(one.media.id)!.progress + 1 }))
		.filter(({ one, episode }) => episode <= one.aired && one.episodes.some((known) => known.n === episode));
	const continueWatching = next.slice(0, 3).map(({ one, episode }, index) => ({
		id: one.media.id,
		episode,
		position: 0.2 + chance(one.media.id, 'position') * 0.6,
		hoursAgo: 3 + index * 21,
	}));
	const nextUp = next.slice(3).map(({ one, episode }) => ({ id: one.media.id, episode, position: null, hoursAgo: 0 }));

	// Going back from the last episode watched of each, a day or more apart.
	const watched = watching.flatMap((one, index) => {
		const { progress } = entries.get(one.media.id)!;
		return [0, 1, 2, 3].map((back) => ({ id: one.media.id, episode: progress - back, position: null, hoursAgo: 26 + index * 9 + back * (31 + index * 7) }));
	});
	const history = [...continueWatching, ...watched]
		.filter(({ id, episode }) => all.get(id)!.episodes.some((known) => known.n === episode))
		.sort((a, b) => a.hoursAgo - b.hoursAgo)
		.slice(0, 22);

	const favourites = new Set([...entries].filter(([, entry]) => entry.score >= 9).map(([id]) => id));
	return { entries, favourites, continueWatching, nextUp, history };
}
