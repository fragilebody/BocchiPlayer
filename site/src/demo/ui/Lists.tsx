import { useMemo, useState } from 'preact/hooks';
import type { Card, ListStatus } from '../types';
import { chips, listSorts, matches, matchesText, noFilters, searchSorts, sorted, type Filters } from './filters';
import { airingStatuses, countries, formats, genres, seasonNames, statusNames, type Choice } from './format';
import { Empty, Grid, Icon, Page, Popover, SearchField, Toolbar } from './parts';
import { useStore } from './store';

/** Search (`AnimeSearchView`), over the anime in the demo. */
export function Search() {
	const { cards, search, setSearch } = useStore();
	const { text, filters, sort } = search;
	const found = useMemo(() => sorted(cards.filter((card) => matches(card, filters) && matchesText(card, text)), sort), [cards, filters, text, sort]);
	return (
		<>
			<Toolbar title="Search">
				<FilterButton filters={filters} onChange={(filters) => setSearch({ filters })} years={yearsOf(cards)} isSearch />
				<SortButton choices={searchSorts} sort={sort} onSort={(sort) => setSearch({ sort })} />
				<SearchField prompt="Search anime" text={text} onText={(text) => setSearch({ text })} />
			</Toolbar>
			<Page class="padded">
				<Chips filters={filters} onChange={(filters) => setSearch({ filters })} />
				{found.length > 0 ? (
					<Grid cards={found} />
				) : (
					<Empty icon="search" title={text ? `No Results for “${text}”` : 'No Results'}>
						The demo has {cards.length} anime. The app searches all of AniList.
					</Empty>
				)}
			</Page>
		</>
	);
}

/** One of the account's lists (`WatchlistView`). */
export function List({ status }: { status: ListStatus }) {
	const { cards } = useStore();
	const [filters, setFilters] = useState(noFilters);
	const [text, setText] = useState('');
	const [sort, setSort] = useState('updated');
	const [isAscending, setAscending] = useState(false);
	const all = useMemo(() => cards.filter((card) => card.entry?.status === status), [cards, status]);
	const shown = useMemo(() => sorted(all.filter((card) => matches(card, filters) && matchesText(card, text)), sort, isAscending), [all, filters, text, sort, isAscending]);
	const name = statusNames[status];
	return (
		<>
			<Toolbar title={name} detail={all.length === 0 ? undefined : shown.length === all.length ? `${all.length} anime` : `${shown.length} of ${all.length} anime`}>
				<FilterButton filters={filters} onChange={setFilters} years={yearsOf(all)} />
				<SortButton
					choices={listSorts}
					sort={sort}
					onSort={(sort) => {
						setSort(sort);
						setAscending(sort === 'title');
					}}
					order={[isAscending, setAscending]}
				/>
				<SearchField prompt="Filter by title" text={text} onText={setText} />
			</Toolbar>
			<Page class="padded">
				<Chips filters={filters} onChange={setFilters} />
				{shown.length > 0 ? (
					<Grid cards={shown} />
				) : all.length > 0 ? (
					<Empty icon="filter" title="No Matches">
						No anime in {name} matches these filters.
					</Empty>
				) : (
					<Empty icon={status} title="No Anime">
						Anime you set to {name} shows up here.
					</Empty>
				)}
			</Page>
		</>
	);
}

const yearsOf = (cards: Card[]) => [...new Set(cards.flatMap((card) => card.year ?? []))].sort((a, b) => b - a);

function Chips({ filters, onChange }: { filters: Filters; onChange: (filters: Filters) => void }) {
	const all = chips(filters);
	if (all.length === 0) return null;
	return (
		<div class="chips">
			{all.map(({ label, without }) => (
				<button key={label} type="button" class="chip" title="Remove this filter" aria-label={`Remove ${label}`} onClick={() => onChange(without)}>
					{label} <Icon name="close" size={10} />
				</button>
			))}
			<button type="button" class="link" onClick={() => onChange(noFilters)}>
				Clear All
			</button>
		</div>
	);
}

function FilterButton({ filters, onChange, years, isSearch }: { filters: Filters; onChange: (filters: Filters) => void; years: number[]; isSearch?: boolean }) {
	const field = (label: string, key: 'season' | 'format' | 'status' | 'country', choices: Choice[]) => (
		<Pick label={label} value={filters[key]} choices={choices} onPick={(value) => onChange({ ...filters, [key]: value })} />
	);
	const year = <Pick label="Year" value={filters.year?.toString()} choices={years.map((year) => [String(year), String(year)])} onPick={(value) => onChange({ ...filters, year: value ? Number(value) : undefined })} />;
	return (
		<Popover label="Filter" icon={<Icon name="filter" size={17} />}>
			{() => (
				<div class="filter-form">
					<div class="form-group">
						{isSearch && field('Season', 'season', seasonNames)}
						{isSearch && year}
						{field('Format', 'format', formats)}
						{field(isSearch ? 'Status' : 'Airing Status', 'status', airingStatuses)}
						{!isSearch && field('Country', 'country', countries)}
						{!isSearch && year}
						{isSearch && (
							<label class="field">
								On My Lists
								<input type="checkbox" class="switch" role="switch" checked={!!filters.onList} onChange={(event) => onChange({ ...filters, onList: event.currentTarget.checked || undefined })} />
							</label>
						)}
					</div>
					<div class="form-title">Genres</div>
					<div class="form-group genres">
						{genres.map((genre) => {
							const isOn = filters.genres.includes(genre);
							return (
								<button
									key={genre}
									type="button"
									aria-pressed={isOn}
									onClick={() => onChange({ ...filters, genres: isOn ? filters.genres.filter((other) => other !== genre) : [...filters.genres, genre] })}
								>
									{genre}
								</button>
							);
						})}
					</div>
				</div>
			)}
		</Popover>
	);
}

const Pick = ({ label, value, choices, onPick }: { label: string; value?: string; choices: Choice[]; onPick: (value: string | undefined) => void }) => (
	<label class="field">
		{label}
		<select value={value ?? ''} onChange={(event) => onPick(event.currentTarget.value || undefined)}>
			<option value="">Any</option>
			{choices.map(([value, label]) => (
				<option key={value} value={value}>
					{label}
				</option>
			))}
		</select>
	</label>
);

interface SortButtonProps {
	choices: Choice[];
	sort: string;
	onSort: (sort: string) => void;
	order?: [isAscending: boolean, setAscending: (isAscending: boolean) => void];
}

export function SortButton({ choices, sort, onSort, order }: SortButtonProps) {
	const item = (label: string, isOn: boolean, pick: () => void, close: () => void) => (
		<button
			key={label}
			type="button"
			class="menu-item"
			aria-pressed={isOn}
			onClick={() => {
				pick();
				close();
			}}
		>
			<span>{isOn && <Icon name="check" size={12} />}</span>
			{label}
		</button>
	);
	return (
		<Popover
			label="Sort"
			isWide
			icon={
				<>
					<Icon name="sort" size={16} />
					<Icon name="down" size={11} />
				</>
			}
		>
			{(close) => (
				<div class="menu">
					<div class="menu-title">Sort By</div>
					{choices.map(([value, label]) => item(label, value === sort, () => onSort(value), close))}
					{order && (
						<>
							<div class="menu-title">Order</div>
							{item('Ascending', order[0], () => order[1](true), close)}
							{item('Descending', !order[0], () => order[1](false), close)}
						</>
					)}
				</div>
			)}
		</Popover>
	);
}
