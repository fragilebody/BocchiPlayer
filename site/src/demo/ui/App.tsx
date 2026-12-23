import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks';
import type { HomeData, ListStatus } from '../types';
import { History, Schedule } from './Days';
import { Detail } from './Detail';
import { noFilters } from './filters';
import { listStatuses, statusNames } from './format';
import { Home } from './Home';
import type { IconName } from './icons';
import { Files, Library, Torrents } from './Library';
import { List, Search } from './Lists';
import { Icon } from './parts';
import { loadDetails, StoreContext, type Note, type Route, type SearchState, type Section, type Store } from './store';

interface Props {
	data: HomeData;
	/** The account's picture. */
	avatar: string;
	download: string;
}

/** Where "Show All" and genres came from. */
interface Place {
	section: Section;
	path: Route[];
	search: SearchState;
}

const firstSearch: SearchState = { text: '', filters: noFilters, sort: 'popularity' };
const slideTime = 350;
/** The longest a page waits for its data before it slides in without. */
const waitTime = 250;
let lastKey = 0;

/** The app's window (`MainView`): a sidebar of pages, with anime pages sliding in over them. */
export default function App({ data, avatar, download }: Props) {
	const [now, setNow] = useState<number | null>(null);
	const [section, setSection] = useState<Section>('home');
	const [path, setPath] = useState<Route[]>([]);
	/** The page on its way out, above the ones that stay. */
	const [leaving, setLeaving] = useState<Route | null>(null);
	const [isSliding, setSliding] = useState(false);
	const [search, changeSearch] = useState(firstSearch);
	const [places, setPlaces] = useState<Place[]>([]);
	const [note, setNote] = useState<Note | null>(null);
	const [hasSidebar, setSidebar] = useState(true);
	const [isActive, setActive] = useState(false);
	const root = useRef<HTMLDivElement>(null);
	const opening = useRef(0);

	useEffect(() => {
		setNow(Date.now());
		const timer = setInterval(() => setNow(Date.now()), 60_000);
		return () => clearInterval(timer);
	}, []);

	// The website scrolls past the demo until it is clicked; then the demo does, until the pointer leaves it.
	useEffect(() => {
		if (!isActive) return;
		const outside = (event: Event) => !root.current?.contains(event.target as Node) && setActive(false);
		document.addEventListener('pointerdown', outside);
		return () => document.removeEventListener('pointerdown', outside);
	}, [isActive]);

	// Once it scrolls, a swipe to the side in it doesn't take the browser to another page (Safari).
	useEffect(() => {
		const current = root.current;
		if (!isActive || !current) return;
		const onWheel = (event: WheelEvent) => {
			const isInRow = (event.target as Element).closest('.row');
			if (!isInRow && Math.abs(event.deltaX) > Math.abs(event.deltaY)) event.preventDefault();
		};
		current.addEventListener('wheel', onWheel, { passive: false });
		return () => current.removeEventListener('wheel', onWheel);
	}, [isActive]);

	useEffect(() => {
		if (!isSliding) return;
		const timer = setTimeout(() => {
			setSliding(false);
			setLeaving(null);
		}, slideTime);
		return () => clearTimeout(timer);
	}, [isSliding, path, leaving]);

	const cards = useMemo(() => new Map(data.cards.map((card) => [card.id, card])), [data]);
	const place: Place = { section, path, search };
	const latest = useRef(place);
	latest.current = place;

	const show = useCallback(async (id: number, episode?: number) => {
		const turn = ++opening.current;
		await Promise.race([loadDetails(id).catch(() => {}), new Promise((done) => setTimeout(done, waitTime))]);
		// Something else was clicked meanwhile.
		if (turn === opening.current) push({ id, episode });
	}, []);
	const push = (route: Omit<Route, 'key'>) => {
		opening.current++;
		setLeaving(null);
		setPath((path) => [...path, { key: ++lastKey, ...route }]);
		setSliding(true);
	};
	const showFiles = useCallback((id: number) => push({ id, isFiles: true }), []);
	const go = useCallback((section: Section) => {
		opening.current++;
		setSection(section);
		setPath([]);
		setLeaving(null);
		setPlaces([]);
	}, []);
	const jump = useCallback((section: Section, search: SearchState = latest.current.search) => {
		opening.current++;
		const from = latest.current;
		setPlaces((places) => [...places, from]);
		setSection(section);
		setPath([]);
		setLeaving(null);
		changeSearch(search);
	}, []);
	const setSearch = useCallback((change: Partial<SearchState>) => changeSearch((search) => ({ ...search, ...change })), []);
	const openSearch = useCallback((search: Partial<SearchState>) => jump('search', { ...firstSearch, ...search }), [jump]);
	const openList = useCallback((status: ListStatus) => jump(status), [jump]);

	function goBack() {
		opening.current++;
		if (path.length > 0) {
			setLeaving(path.at(-1)!);
			setPath(path.slice(0, -1));
			setSliding(true);
			return;
		}
		const last = places.at(-1);
		if (!last) return;
		setPlaces(places.slice(0, -1));
		setSection(last.section);
		setPath(last.path);
		changeSearch(last.search);
	}

	const store = useMemo<Store>(
		() => ({ ...data, card: (id) => cards.get(id)!, now, section, go, show, showFiles, search, setSearch, openSearch, openList, note: setNote }),
		[data, cards, now, section, search, go, show, showFiles, setSearch, openSearch, openList],
	);

	const pages = leaving ? [...path, leaving] : path;
	const top = pages.length - 1;
	/** How each page stands: the lowest is the section's own, -1. */
	const stance = (index: number) =>
		index === top
			? leaving ? 'page leaving' : isSliding && index >= 0 ? 'page entering' : 'page'
			: index === top - 1 && isSliding ? (leaving ? 'page returning' : 'page drifting') : 'page covered';
	/** The page that takes clicks and the Tab key. */
	const isFront = (index: number) => index === path.length - 1 && !note;

	return (
		<StoreContext.Provider value={store}>
			<div
				class={hasSidebar ? 'app' : 'app no-sidebar'}
				data-active={isActive || undefined}
				ref={root}
				role="region"
				aria-label="Demo of BocchiPlayer"
				onPointerDown={() => setActive(true)}
				onPointerLeave={(event) => event.pointerType === 'mouse' && !(event.buttons & 1) && setActive(false)}
				onKeyDown={(event) => event.key === 'Tab' && setActive(true)}
			>
				<div class="stage" inert={!!note}>
					<div class={stance(-1)} inert={!isFront(-1)}>
						{section === 'home' ? (
							<Home isCovered={path.length > 0} />
						) : section === 'search' ? (
							<Search />
						) : section === 'schedule' ? (
							<Schedule />
						) : section === 'history' ? (
							<History />
						) : section === 'torrents' ? (
							<Torrents />
						) : section === 'library' ? (
							<Library />
						) : (
							<List key={section} status={section} />
						)}
					</div>
					{pages.map((route, index) => (
						<div key={route.key} class={stance(index)} inert={!isFront(index)}>
							{route.isFiles ? <Files id={route.id} /> : <Detail route={route} />}
						</div>
					))}
				</div>
				<Sidebar section={section} avatar={avatar} go={go} counts={countsOf(data)} isHidden={!hasSidebar} />
				<div class="window-buttons">
					<span class="lights" aria-hidden="true">
						<i />
						<i />
						<i />
					</span>
					<button type="button" class="round glass" title={hasSidebar ? 'Hide Sidebar' : 'Show Sidebar'} aria-label={hasSidebar ? 'Hide Sidebar' : 'Show Sidebar'} onClick={() => setSidebar(!hasSidebar)}>
						<Icon name="sidebar" size={17} />
					</button>
				</div>
				{(path.length > 0 || places.length > 0) && (
					<button type="button" class="back round glass" title="Back" aria-label="Back" onClick={goBack}>
						<Icon name="back" size={18} />
					</button>
				)}
				{note && <NoteSheet note={note} download={download} onClose={() => setNote(null)} />}
			</div>
		</StoreContext.Provider>
	);
}

function countsOf({ cards }: HomeData): Partial<Record<ListStatus, number>> {
	const counts: Partial<Record<ListStatus, number>> = {};
	for (const { entry } of cards) if (entry) counts[entry.status] = (counts[entry.status] ?? 0) + 1;
	return counts;
}

interface SidebarProps {
	section: Section;
	avatar: string;
	go: (section: Section) => void;
	counts: Partial<Record<ListStatus, number>>;
	isHidden: boolean;
}

/** The sidebar (`SidebarView`). */
function Sidebar({ section, avatar, go, counts, isHidden }: SidebarProps) {
	const [isOpen, setOpen] = useState(true);
	const item = (own: Section, icon: IconName, label: string, badge?: number) => (
		<button key={own} type="button" class="item" aria-current={own === section ? 'page' : undefined} onClick={() => go(own)}>
			<Icon name={icon} size={17} />
			<span>{label}</span>
			{!!badge && <span class="count">{badge}</span>}
		</button>
	);
	return (
		<nav class="sidebar" aria-label="Demo pages" inert={isHidden}>
			<div class="items">
				{item('home', 'home', 'Home')}
				{item('search', 'search', 'Search')}
				{item('schedule', 'schedule', 'Schedule')}
				{item('history', 'history', 'History')}
				<button type="button" class={isOpen ? 'group open' : 'group'} aria-expanded={isOpen} onClick={() => setOpen(!isOpen)}>
					Watchlist <Icon name="next" size={11} />
				</button>
				{isOpen && listStatuses.map((status) => item(status, status, statusNames[status], counts[status]))}
				<div class="group">Downloads</div>
				{item('torrents', 'torrents', 'Torrents')}
				{item('library', 'library', 'Library')}
			</div>
			<div class="account">
				<img src={avatar} alt="" width="24" height="24" />
				<div>
					<strong>Bocchi</strong>
					<span>AniList</span>
				</div>
			</div>
		</nav>
	);
}

const notes: Record<Note, [title: string, text: string]> = {
	play: ['Playback needs the app', 'This is a demo in your browser. Download BocchiPlayer to play episodes.'],
	sources: ['Sources need the app', 'In the app, this is where you choose a torrent or an online stream.'],
};

function NoteSheet({ note, download, onClose }: { note: Note; download: string; onClose: () => void }) {
	const [title, text] = notes[note];
	const close = useRef<HTMLButtonElement>(null);
	useLayoutEffect(() => {
		const before = document.activeElement as HTMLElement | null;
		close.current?.focus({ preventScroll: true });
		return () => before?.focus({ preventScroll: true });
	}, []);
	useLayoutEffect(() => {
		const onKeyDown = (event: KeyboardEvent) => event.key === 'Escape' && onClose();
		document.addEventListener('keydown', onKeyDown);
		return () => document.removeEventListener('keydown', onKeyDown);
	}, [onClose]);
	return (
		<div class="sheet-place" onClick={(event) => event.target === event.currentTarget && onClose()}>
			<div class="sheet" role="dialog" aria-modal="true" aria-label={title}>
				<strong>{title}</strong>
				<p>{text}</p>
				<div class="sheet-buttons">
					<button type="button" ref={close} onClick={onClose}>
						Close
					</button>
					<a href={download} target="_blank" rel="noopener">
						Download
					</a>
				</div>
			</div>
		</div>
	);
}
