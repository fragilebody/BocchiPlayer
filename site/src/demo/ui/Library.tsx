import { useState } from 'preact/hooks';
import { onDisk, type OnDisk } from '../library';
import type { Card, Episode } from '../types';
import { formats, minutesLabel, nameOf, type Choice } from './format';
import { SortButton } from './Lists';
import { Empty, Icon, Page, SearchField, Toolbar } from './parts';
import { preloading, useDetails, useStore } from './store';

/* Torrents and the Library. */

/** An episode is 1 byte. */
const bytes = (count: number) => (count === 1 ? '1 byte' : `${count} bytes`);
const summary = ({ count }: OnDisk) => `${count} episodes · ${bytes(count)}`;
const facts = (card: Card) => [nameOf(card.format, formats), card.year, card.genres.slice(0, 3).join(', ')].filter(Boolean).join(' · ');
const watchedOf = (card: Card) => card.entry?.progress ?? 0;

const sorts: Choice[] = [
	['added', 'Date Added'],
	['title', 'Title'],
	['size', 'Size'],
];

/** What is on disk, as posters or as a list with every episode (`LibraryView`). */
export function Library() {
	const { card, cards, showFiles } = useStore();
	const [text, setText] = useState('');
	const [sort, setSort] = useState('added');
	const [isList, setList] = useState(true);
	const wanted = text.trim().toLowerCase();
	// An older copy of the data may lack one.
	const all = onDisk.filter(({ id }) => cards.some((card) => card.id === id));
	const shown = all.filter(({ id }) => [card(id).title, ...card(id).other].some((title) => title.toLowerCase().includes(wanted)));
	if (sort === 'title') shown.sort((a, b) => card(a.id).title.localeCompare(card(b.id).title));
	if (sort === 'size') shown.sort((a, b) => b.count - a.count);
	return (
		<>
			<Toolbar title="Library" detail={wanted ? `${shown.length} of ${all.length} anime` : `${all.length} anime · ${bytes(all.reduce((sum, { count }) => sum + count, 0))}`}>
				<div class="segments glass">
					<button type="button" title="Posters" aria-label="Posters" aria-pressed={!isList} onClick={() => setList(false)}>
						<Icon name="grid" size={16} />
					</button>
					<button type="button" title="List" aria-label="List" aria-pressed={isList} onClick={() => setList(true)}>
						<Icon name="rows" size={16} />
					</button>
				</div>
				<SortButton choices={sorts} sort={sort} onSort={setSort} />
				<button type="button" class="round glass" title="Add to Library…" aria-label="Add to Library…" aria-disabled="true">
					<Icon name="plus" size={17} />
				</button>
				<SearchField prompt="Filter by title" text={text} onText={setText} />
			</Toolbar>
			<Page class="padded library">
				{shown.length === 0 ? (
					<Empty icon="search" title={`No Results for “${text}”`}>
						Check the spelling or try a new search.
					</Empty>
				) : isList ? (
					shown.map((disk) => <Album key={disk.id} disk={disk} />)
				) : (
					<div class="grid">
						{shown.map((disk) => {
							const unwatched = disk.count - watchedOf(card(disk.id));
							return (
								<button key={disk.id} type="button" class="poster" onClick={() => showFiles(disk.id)} {...preloading(disk.id)}>
									<span class="picture">
										<img src={card(disk.id).cover} alt="" draggable={false} />
										{unwatched > 0 && (
											<span class="unwatched" title="Not watched yet">
												{unwatched}
											</span>
										)}
									</span>
									<span class="poster-title">{card(disk.id).title}</span>
									<span class="poster-detail">
										<span>{summary(disk).replace('episodes', 'ep')}</span>
									</span>
								</button>
							);
						})}
					</div>
				)}
			</Page>
		</>
	);
}

/** An anime's cover with a line for each episode on disk (`LibraryListGroup`). */
function Album({ disk }: { disk: OnDisk }) {
	const { card: find, showFiles } = useStore();
	const card = find(disk.id);
	return (
		<section class="album">
			<button type="button" class="album-cover picture" aria-label={card.title} onClick={() => showFiles(disk.id)}>
				<img src={card.cover} alt="" draggable={false} />
			</button>
			<div class="album-body">
				<h3>{card.title}</h3>
				<div class="album-facts">
					<span>{facts(card)}</span>
					<span>{summary(disk)}</span>
				</div>
				<FileLines disk={disk} />
			</div>
		</section>
	);
}

/** One anime's files, laid out like an album (`LibraryFilesView`). */
export function Files({ id }: { id: number }) {
	const { card: find, continueWatching, note, show } = useStore();
	const card = find(id);
	const disk = onDisk.find((disk) => disk.id === id)!;
	const details = useDetails(id);
	const watched = watchedOf(card);
	const next = watched < disk.count ? watched + 1 : 1;
	const isStarted = continueWatching.some((viewing) => viewing.id === id && viewing.episode === next);
	return (
		<Page class="files">
			<div class="files-header">
				<span class="files-cover picture">
					<img src={card.cover} alt="" draggable={false} />
				</span>
				<div class="files-text">
					<h3>{card.title}</h3>
					<p>{facts(card)}</p>
					<p>{summary(disk)}</p>
					<p class="files-overview">{details?.description}</p>
					<div class="files-actions">
						<button type="button" class="prominent" onClick={() => note('play')}>
							<Icon name="play" size={12} isFilled />
							{isStarted ? 'Resume' : 'Play'} Episode {next}
						</button>
						<button type="button" class="bordered" onClick={() => show(id)}>
							Show Anime
						</button>
					</div>
				</div>
			</div>
			<FileLines disk={disk} isLarge />
		</Page>
	);
}

/** The episodes on disk, each with its picture, which plays it, as a double click does. */
function FileLines({ disk, isLarge }: { disk: OnDisk; isLarge?: boolean }) {
	const { card, continueWatching, note } = useStore();
	const details = useDetails(disk.id);
	const watched = watchedOf(card(disk.id));
	return (
		<>
			{Array.from({ length: disk.count }, (_, index) => {
				const n = index + 1;
				const episode: Episode | undefined = details?.episodeList.find((episode) => episode.n === n);
				const title = episode && episode.title !== `Episode ${n}` ? `${n}. ${episode.title}` : `Episode ${n}`;
				const position = continueWatching.find((viewing) => viewing.id === disk.id && viewing.episode === n)?.position;
				return (
					<div key={n} class={isLarge ? 'file large' : 'file'} onDblClick={() => note('play')}>
						<button type="button" class="still picture" aria-label={`Play ${title}`} onClick={() => note('play')}>
							{episode?.image && <img src={episode.image} alt="" draggable={false} />}
							<span class="still-play">
								<Icon name="play" size={isLarge ? 22 : 13} isFilled />
							</span>
							{position && <span class="still-bar" style={{ width: `${position * 100}%` }} />}
						</button>
						<div class="file-text">
							<div class="file-title">{title}</div>
							<div class="file-overview">{episode?.overview}</div>
						</div>
						<div class="file-facts">
							{position && episode ? (
								<span>{minutesLabel(Math.max(1, Math.round(episode.minutes * (1 - position))))} left</span>
							) : (
								n <= watched && <Icon name="check" size={12} />
							)}
							<span>{disk.quality}</span>
							<span class="file-size">{bytes(1)}</span>
						</div>
					</div>
				);
			})}
		</>
	);
}

const columns = ['Name', 'Status', 'Size', 'Down', 'Up', 'Peers', 'Ratio'];

/** The torrents (`TorrentsView`): the table with nothing in it. */
export function Torrents() {
	return (
		<>
			<Toolbar title="Torrents">
				<button type="button" class="round glass" title="Open Magnet Link…" aria-label="Open Magnet Link…" aria-disabled="true">
					<Icon name="plus" size={17} />
				</button>
				<div class="segments glass">
					<button type="button" title="Pause" aria-label="Pause" disabled>
						<Icon name="pause" size={16} />
					</button>
					<button type="button" title="Remove…" aria-label="Remove…" disabled>
						<Icon name="trash" size={16} />
					</button>
				</div>
			</Toolbar>
			<div class="torrents">
				<div class="torrent-columns">
					{columns.map((column) => (
						<span key={column}>{column}</span>
					))}
				</div>
				<div class="torrent-rows" />
			</div>
		</>
	);
}
