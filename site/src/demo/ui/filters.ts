import type { Card } from '../types';
import { airingStatuses, countries, formats, nameOf, seasonNames, type Choice } from './format';

/** The filters of Search and of the list pages (`SearchFilters`, `WatchlistFilters`). */
export interface Filters {
	genres: string[];
	season?: string;
	year?: number;
	format?: string;
	status?: string;
	country?: string;
	onList?: boolean;
}

export const noFilters: Filters = { genres: [] };

export interface Chip {
	label: string;
	/** The filters without this one. */
	without: Filters;
}

export function chips(filters: Filters): Chip[] {
	const { genres, season, year, format, status, country, onList } = filters;
	const chip = (label: string | null, key: keyof Filters) => ({ label: label ?? '', without: { ...filters, [key]: undefined } });
	return [
		...genres.map((genre) => ({ label: genre, without: { ...filters, genres: genres.filter((other) => other !== genre) } })),
		...(season ? [chip(nameOf(season, seasonNames), 'season')] : []),
		...(year ? [chip(String(year), 'year')] : []),
		...(format ? [chip(nameOf(format, formats), 'format')] : []),
		...(status ? [chip(nameOf(status, airingStatuses), 'status')] : []),
		...(country ? [chip(nameOf(country, countries), 'country')] : []),
		...(onList ? [chip('On My Lists', 'onList')] : []),
	];
}

const simple = (text: string) => text.toLowerCase().normalize('NFKD').replace(/\p{M}/gu, '');

/** Every word must be in one of the titles. */
export function matchesText(card: Card, text: string): boolean {
	const words = simple(text).split(/\s+/).filter(Boolean);
	return words.length === 0 || [card.title, ...card.other].map(simple).some((title) => words.every((word) => title.includes(word)));
}

export function matches(card: Card, { genres, season, year, format, status, country, onList }: Filters): boolean {
	return (
		genres.every((genre) => card.genres.includes(genre)) &&
		(!season || card.season === season) &&
		(!year || card.year === year) &&
		(!format || card.format === format) &&
		(!status || card.status === status) &&
		(!country || card.country === country) &&
		(!onList || !!card.entry)
	);
}

export const searchSorts: Choice[] = [
	['popularity', 'Popularity'],
	['trending', 'Trending'],
	['score', 'Score'],
	['newest', 'Newest'],
	['favourites', 'Favourites'],
	['title', 'Title'],
];

export const listSorts: Choice[] = [
	['title', 'Title'],
	['ownScore', 'Score'],
	['progress', 'Progress'],
	['updated', 'Last Updated'],
	['started', 'Start Date'],
	['completed', 'Completed Date'],
	['newest', 'Release Date'],
	['score', 'Average Score'],
	['popularity', 'Popularity'],
];

/** What `key` sorts by, larger first; null comes last. */
function value(card: Card, key: string): number | null {
	const ago = (days?: number) => (days === undefined ? null : -days);
	switch (key) {
		case 'popularity': return card.popularity;
		case 'favourites': return card.favourites;
		case 'trending': return card.trending === null ? null : -card.trending;
		case 'score': return card.score;
		case 'newest': return card.released || null;
		case 'ownScore': return card.entry?.score || null;
		case 'progress': return card.entry?.progress ?? null;
		case 'updated': return ago(card.entry?.updated);
		case 'started': return ago(card.entry?.started);
		case 'completed': return ago(card.entry?.completed);
		default: return null;
	}
}

export function sorted(cards: Card[], key: string, isAscending = key === 'title'): Card[] {
	const direction = isAscending ? 1 : -1;
	return [...cards].sort((a, b) => {
		const byTitle = a.title.localeCompare(b.title, 'en', { numeric: true });
		if (key === 'title') return byTitle * direction;
		const x = value(a, key);
		const y = value(b, key);
		if (x === y) return byTitle;
		if (x === null) return 1;
		if (y === null) return -1;
		return (x - y) * direction;
	});
}
