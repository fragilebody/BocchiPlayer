/** What the demo knows. Made at build time (`data/`), shown by `ui/`. */

export type ListStatus = 'CURRENT' | 'PLANNING' | 'COMPLETED' | 'DROPPED' | 'PAUSED' | 'REPEATING';

/** An airing: the episode, and when in seconds since 1970. */
export type Airing = [episode: number, at: number];

/** The made-up account's entry. Times are days before the visit. */
export interface ListEntry {
	status: ListStatus;
	progress: number;
	score: number;
	updated: number;
	started?: number;
	completed?: number;
}

/** An anime as cards, lists and Search need it. */
export interface Card {
	id: number;
	title: string;
	/** The other languages' titles, for searching and "Also Known As". */
	other: string[];
	format: string | null;
	status: string | null;
	/** How many episodes it will have. */
	episodes: number | null;
	/** How many can be played. */
	aired: number;
	score: number | null;
	popularity: number;
	favourites: number;
	/** Its place in the trending chart, from 0. */
	trending: number | null;
	genres: string[];
	season: string | null;
	year: number | null;
	/** YYYYMMDD */
	released: number;
	country: string | null;
	color: string | null;
	cover: string;
	/** From two weeks before the build to six weeks after it. */
	airings: Airing[];
	entry?: ListEntry;
}

export interface Episode {
	n: number;
	title: string;
	overview: string | null;
	minutes: number;
	image: string | null;
}

/** An anime's page. */
export interface Details {
	id: number;
	description: string | null;
	backdrop: string | null;
	/** "Season 4", for one season of several. */
	seasonName: string | null;
	logo: { src: string; width: number; height: number } | null;
	minutes: number;
	favourite: boolean;
	source: string | null;
	studios: string[];
	tags: string[];
	episodeList: Episode[];
	related: { id: number; relation: string }[];
	recommended: number[];
}

/** A started or finished episode of the made-up account. */
export interface Viewing {
	id: number;
	episode: number;
	title: string;
	image: string | null;
	minutes: number;
	/** Where it was left, 0…1; null once watched. */
	position: number | null;
	hoursAgo: number;
}

export interface Banner {
	id: number;
	description: string | null;
	picture: string;
}

export interface HomeData {
	cards: Card[];
	banner: Banner[];
	continueWatching: Viewing[];
	nextUp: Viewing[];
	history: Viewing[];
	charts: Record<Chart, number[]>;
	/** The season the site was built in, for "Show All". */
	season: { now: Season; next: Season };
}

export interface Season {
	season: string;
	year: number;
}

export type Chart = 'trending' | 'airingNow' | 'thisSeason' | 'nextSeason' | 'popular';
