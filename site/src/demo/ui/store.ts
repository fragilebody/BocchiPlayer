import { createContext } from 'preact';
import { useContext, useEffect, useState } from 'preact/hooks';
import type { Card, Details, HomeData, ListStatus } from '../types';
import type { Filters } from './filters';

export type Section = 'home' | 'search' | 'schedule' | 'history' | 'torrents' | 'library' | ListStatus;

/** An anime's page that is open, or its files in the Library. The same can be open twice, so each has its own key. */
export interface Route {
	key: number;
	id: number;
	episode?: number;
	isFiles?: boolean;
}

export interface SearchState {
	text: string;
	filters: Filters;
	sort: string;
}

/** Why something doesn't work here. What would change a list just does nothing (the user's choice). */
export type Note = 'play' | 'sources';

export interface Store extends HomeData {
	card: (id: number) => Card;
	/** The visitor's time; null until the page runs, as the build's would be wrong. */
	now: number | null;
	section: Section;
	go: (section: Section) => void;
	/** Opens an anime's page. */
	show: (id: number, episode?: number) => void;
	/** Opens an anime's files in the Library. */
	showFiles: (id: number) => void;
	search: SearchState;
	setSearch: (change: Partial<SearchState>) => void;
	/** Search with these filters, with a way back to here. */
	openSearch: (search: Partial<SearchState>) => void;
	/** A list, with a way back to here. */
	openList: (status: ListStatus) => void;
	note: (note: Note) => void;
}

export const StoreContext = createContext<Store>(null!);
export const useStore = () => useContext(StoreContext);

const loading = new Map<number, Promise<Details>>();
const loaded = new Map<number, Details>();

/** An anime's page from this site, fetched once. */
export function loadDetails(id: number): Promise<Details> {
	let request = loading.get(id);
	if (!request) {
		request = fetch(`/demo/anime/${id}.json`).then(async (response) => {
			if (!response.ok) throw new Error(`${response.status}`);
			const details: Details = await response.json();
			loaded.set(id, details);
			return details;
		});
		// The next one to ask tries again.
		request.catch(() => loading.delete(id));
		loading.set(id, request);
	}
	return request;
}

export function useDetails(id: number): Details | undefined {
	const [details, setDetails] = useState(loaded.get(id));
	useEffect(() => {
		let isShown = true;
		loadDetails(id).then((loaded) => isShown && setDetails(loaded), () => {});
		return () => void (isShown = false);
	}, [id]);
	return details;
}

/** Fetches a page while the pointer rests on its card, as the app does (`PagePreloader`). */
export function preloading(id: number) {
	let timer: number | undefined;
	return {
		onPointerEnter: () => void (timer = window.setTimeout(() => loadDetails(id).catch(() => {}), 100)),
		onPointerLeave: () => window.clearTimeout(timer),
	};
}
