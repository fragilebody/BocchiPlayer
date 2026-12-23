import type { Card, ListStatus } from '../types';

/** The app's words for AniList's values (`AniListMapper`, `ALListStatus`). */
export const statusNames: Record<ListStatus, string> = {
	CURRENT: 'Watching',
	PLANNING: 'Planning',
	COMPLETED: 'Completed',
	DROPPED: 'Dropped',
	PAUSED: 'Paused',
	REPEATING: 'Rewatching',
};
export const listStatuses = Object.keys(statusNames) as ListStatus[];

export type Choice = [value: string, label: string];
export const formats: Choice[] = [
	['TV', 'TV'],
	['TV_SHORT', 'TV Short'],
	['MOVIE', 'Movie'],
	['SPECIAL', 'Special'],
	['OVA', 'OVA'],
	['ONA', 'ONA'],
];
export const airingStatuses: Choice[] = [
	['RELEASING', 'Airing'],
	['FINISHED', 'Finished'],
	['NOT_YET_RELEASED', 'Upcoming'],
	['HIATUS', 'Hiatus'],
];
export const seasonNames: Choice[] = [
	['WINTER', 'Winter'],
	['SPRING', 'Spring'],
	['SUMMER', 'Summer'],
	['FALL', 'Fall'],
];
export const countries: Choice[] = [
	['JP', 'Japan'],
	['KR', 'South Korea'],
	['CN', 'China'],
	['TW', 'Taiwan'],
];
/** The app's genres, without the ones the demo leaves out. */
export const genres = [
	'Action', 'Adventure', 'Comedy', 'Drama', 'Fantasy', 'Horror', 'Mahou Shoujo', 'Mecha', 'Music',
	'Mystery', 'Psychological', 'Romance', 'Sci-Fi', 'Slice of Life', 'Sports', 'Supernatural', 'Thriller',
];

export const nameOf = (value: string | null, choices: Choice[]) => choices.find(([own]) => own === value)?.[1] ?? value;
export const isFilm = (card: Card) => card.format === 'MOVIE';

/** "TV · 3/12 · ★ 8.4" (`AnimePosterCard.subtitle`) */
export function subtitle(card: Card): string {
	const parts = [nameOf(card.format, formats)];
	if (card.entry?.progress && !isFilm(card)) parts.push(`${card.entry.progress}/${card.episodes ?? '?'}`);
	else if (card.episodes && !isFilm(card)) parts.push(`${card.episodes} ep`);
	else if (card.year) parts.push(String(card.year));
	if (card.score) parts.push(`★ ${(card.score / 10).toFixed(1)}`);
	return parts.filter(Boolean).join(' · ');
}

/** "Ep 12 in 3d", once the visitor's time is known. */
export function airingLabel(card: Card, now: number | null): string | null {
	const next = now && card.airings.find(([, at]) => at * 1000 > now);
	if (!next) return null;
	const seconds = next[1] - now / 1000;
	const left = seconds >= 86_400 ? `${Math.floor(seconds / 86_400)}d` : seconds >= 3600 ? `${Math.floor(seconds / 3600)}h` : `${Math.max(1, Math.floor(seconds / 60))}m`;
	return `Ep ${next[0]} in ${left}`;
}

export const minutesLabel = (minutes: number) => (minutes >= 60 ? `${Math.floor(minutes / 60)}h ${minutes % 60}m` : `${minutes}m`);

/** "Ep 11 of 12"; nothing for a film. */
export const episodeLabel = (card: Card, episode: number) =>
	isFilm(card) ? null : card.episodes ? `Ep ${episode} of ${card.episodes}` : `Ep ${episode}`;

export const time = (date: Date) => date.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
export const dayStart = (date: Date) => new Date(date.getFullYear(), date.getMonth(), date.getDate());
export const addDays = (date: Date, days: number) => new Date(date.getFullYear(), date.getMonth(), date.getDate() + days);
