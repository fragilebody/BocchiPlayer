import { useState } from 'preact/hooks';
import type { Card, Episode } from '../types';
import { airingStatuses, formats, isFilm, minutesLabel, nameOf, seasonNames, statusNames } from './format';
import { noFilters } from './filters';
import { Icon, Page, Picture, PlayMark, Row } from './parts';
import { preloading, useDetails, useStore, type Route } from './store';

/** An anime's page (`AnimeDetailView`, `DetailHeroView`, `EpisodeStrip`). */
export function Detail({ route }: { route: Route }) {
	const store = useStore();
	const { card: find, continueWatching, note, now, openSearch } = store;
	const card = find(route.id);
	const details = useDetails(route.id);
	const [picked, setPicked] = useState(route.episode);
	const [isScrolled, setScrolled] = useState(false);
	const [isExpanded, setExpanded] = useState(false);

	const episodes = details?.episodeList ?? [];
	const progress = card.entry?.progress ?? 0;
	const isWatched = (n: number) => card.entry?.status === 'COMPLETED' || n <= progress;
	const wanted = picked ?? (card.entry?.status === 'COMPLETED' ? 1 : progress + 1);
	const focus = episodes.find(({ n }) => n === wanted) ?? (wanted > 1 ? episodes.at(-1) : episodes[0]);
	const position = (n: number) => continueWatching.find((viewing) => viewing.id === card.id && viewing.episode === n)?.position ?? 0;
	const left = focus ? position(focus.n) : 0;
	const isSeries = !isFilm(card);

	function pick(episode: Episode | undefined) {
		if (!episode) return;
		setPicked(episode.n);
		setExpanded(false);
	}
	function onKeyDown(event: KeyboardEvent) {
		const step = event.key === 'ArrowLeft' ? -1 : event.key === 'ArrowRight' ? 1 : 0;
		if (!step || !isSeries || !focus) return;
		event.preventDefault();
		const next = episodes[episodes.indexOf(focus) + step];
		pick(next);
		// The keyboard's place goes along when it was on an episode.
		if (next && document.activeElement?.closest('.episode')) {
			(event.currentTarget as HTMLElement).querySelector<HTMLElement>(`[data-card="${next.n}"] .episode-open`)?.focus({ preventScroll: true });
		}
	}

	const overview = (isSeries && focus?.overview) || details?.description;
	const minutes = focus?.minutes || details?.minutes || 0;
	// Can take the focus itself: Safari doesn't give it to a clicked button, and the arrow keys need it.
	return (
		<div class={isScrolled ? 'detail scrolled' : 'detail'} tabIndex={-1} onKeyDown={onKeyDown}>
			<header class="toolbar">
				<div class="toolbar-title">
					<strong>{card.title}</strong>
				</div>
			</header>
			<Page onScroll={(event) => setScrolled(event.currentTarget.scrollTop > 60)}>
				<div class="hero" style={{ '--tint': card.color ?? 'gray' }}>
					<div class="backdrop">{details?.backdrop && <img src={details.backdrop} alt="" decoding="async" draggable={false} />}</div>
					<div class="hero-text">
						{details?.logo ? (
							<img
								class="logo"
								src={details.logo.src}
								width={details.logo.width}
								height={details.logo.height}
								style={{ aspectRatio: `${details.logo.width} / ${details.logo.height}` }}
								alt={card.title}
								draggable={false}
							/>
						) : (
							<h3 class="name">{card.title}</h3>
						)}
						{isSeries && focus && (
							<div>
								<div class="eyebrow">{details?.seasonName ? `${details.seasonName} · ` : ''}Episode {focus.n}</div>
								<div class="episode-name">{focus.title}</div>
							</div>
						)}
						{!(isSeries && focus) && details?.seasonName && <div class="eyebrow">{details.seasonName}</div>}
						<div class="facts">
							{minutes > 0 && <span>{minutesLabel(minutes)}</span>}
							{card.year && <span>{card.year}</span>}
							{card.format && <span class="badge">{nameOf(card.format, formats)}</span>}
							{card.score && (
								<span class="rating">
									<Icon name="star" size={11} isFilled /> {(card.score / 10).toFixed(1)}
								</span>
							)}
							<span>{card.genres.slice(0, 3).join(', ')}</span>
						</div>
						{overview && (
							<p class={isExpanded ? 'overview expanded' : 'overview'} title={isExpanded ? 'Show less' : 'Show more'} onClick={() => setExpanded(!isExpanded)}>
								{overview}
							</p>
						)}
						<div class="hero-actions">
							<button type="button" class="play" disabled={!!details && !focus} onClick={() => note('play')}>
								<Icon name="play" size={14} isFilled />
								{left ? `Resume · ${minutesLabel(Math.max(1, Math.round(minutes * (1 - left))))} left` : 'Play'}
								{left > 0 && <span class="play-progress" style={{ width: `${left * 100}%` }} />}
							</button>
							<RoundButton icon="COMPLETED" isOn={!!focus && isWatched(focus.n)} kind="watched" label={focus && isWatched(focus.n) ? 'Mark as Unwatched' : 'Mark as Watched'} />
							<RoundButton icon="heart" isOn={!!details?.favourite} kind="favourite" label={details?.favourite ? 'Remove from Favorites' : 'Add to Favorites'} />
						</div>
					</div>
				</div>

				<div class="action-bar">
					<button type="button" class="pill" aria-disabled="true">
						<Icon name={card.entry?.status ?? 'plus'} size={14} />
						{card.entry ? statusNames[card.entry.status] : 'Add to List'}
						<Icon name="down" size={12} />
					</button>
					{card.entry && isSeries && (
						<span class="progress">
							Progress {progress}/{card.episodes ?? '?'}
						</span>
					)}
					<button type="button" class={card.entry?.score ? 'rate rated' : 'rate'} aria-disabled="true">
						<Icon name="star" size={13} isFilled={!!card.entry?.score} />
						{card.entry?.score || 'Rate'}
					</button>
					<button type="button" class="pill sources" onClick={() => note('sources')}>
						<Icon name="sources" size={14} /> Sources <Icon name="down" size={12} />
					</button>
				</div>

				{isSeries && episodes.length > 0 && (
					<section>
						<h3 class="section-title small">Episodes</h3>
						<Row class="episodes" centered={focus && String(focus.n)}>
							{episodes.map((episode) => (
								<EpisodeCard
									key={episode.n}
									episode={episode}
									fallback={details?.backdrop ?? card.cover}
									isSelected={episode === focus}
									isWatched={isWatched(episode.n)}
									position={position(episode.n)}
									onSelect={() => pick(episode)}
								/>
							))}
						</Row>
					</section>
				)}
				{details && episodes.length === 0 && (
					<p class="not-aired">
						<Icon name="PLANNING" size={14} /> {firstAiring(card, now)}
					</p>
				)}

				{details && (
					<>
						<section class="info">
							<h3 class="section-title">Details</h3>
							<dl>
								{facts(card, details.minutes, details.studios, details.source, now).map(([label, value]) => (
									<div key={label}>
										<dt>{label}</dt>
										<dd>{value}</dd>
									</div>
								))}
							</dl>
							<div class="tags">
								{card.genres.map((genre) => (
									<button key={genre} type="button" onClick={() => openSearch({ text: '', sort: 'popularity', filters: { ...noFilters, genres: [genre] } })}>
										{genre}
									</button>
								))}
							</div>
							<div class="tags secondary">
								{details.tags.map((tag) => (
									<span key={tag}>{tag}</span>
								))}
							</div>
						</section>
						<Summaries title="Related" entries={details.related.map(({ id, relation }) => [find(id), relation])} />
						<Summaries title="Recommended" entries={details.recommended.map((id) => [find(id)])} />
					</>
				)}
			</Page>
		</div>
	);
}

function RoundButton({ icon, isOn, kind, label }: { icon: 'COMPLETED' | 'heart'; isOn: boolean; kind: string; label: string }) {
	return (
		<button type="button" class={`circle glass ${kind}${isOn ? ' on' : ''}`} title={label} aria-label={label} aria-disabled="true">
			<Icon name={icon} size={20} isFilled={isOn} />
		</button>
	);
}

interface EpisodeCardProps {
	episode: Episode;
	fallback: string;
	isSelected: boolean;
	isWatched: boolean;
	position: number;
	onSelect: () => void;
}

/** A click selects it; a double click or the button under the pointer plays it. */
function EpisodeCard({ episode, fallback, isSelected, isWatched, position, onSelect }: EpisodeCardProps) {
	const { note } = useStore();
	return (
		<div class={`episode playable${isSelected ? ' selected' : ''}${isWatched ? ' watched' : ''}`} data-card={episode.n}>
			<button type="button" class="episode-open" aria-pressed={isSelected} onClick={onSelect} onDblClick={() => note('play')}>
				<span class="picture">
					<Picture src={episode.image ?? fallback} />
					{isWatched && (
						<span class="watched-mark" title="Watched">
							<Icon name="check" size={10} />
						</span>
					)}
					{position > 0 && !isWatched && (
						<span class="episode-bar">
							<span style={{ width: `${position * 100}%` }} />
						</span>
					)}
				</span>
				<span class="episode-title">
					{episode.n}. {episode.title}
				</span>
				{episode.minutes > 0 && <span class="episode-length">{minutesLabel(episode.minutes)}</span>}
			</button>
			<PlayMark label={`Play episode ${episode.n}`} onPlay={() => note('play')} />
		</div>
	);
}

/** Related or recommended anime. Only those in the demo are listed, so each one opens. */
function Summaries({ title, entries }: { title: string; entries: [card: Card, caption?: string][] }) {
	const { show } = useStore();
	if (entries.length === 0) return null;
	return (
		<section>
			<h3 class="section-title">{title}</h3>
			<Row class="summaries">
				{entries.map(([card, caption]) => (
					<button key={card.id} type="button" class="summary" onClick={() => show(card.id)} {...preloading(card.id)}>
						<span class="picture" style={{ background: card.color ?? undefined }}>
							<Picture src={card.cover} />
						</span>
						{caption && <span class="summary-caption">{caption}</span>}
						<span class="summary-title">{card.title}</span>
						<span class="summary-detail">{[nameOf(card.format, formats), card.year].filter(Boolean).join(' · ')}</span>
					</button>
				))}
			</Row>
		</section>
	);
}

const nextAiring = (card: Card, now: number | null) => (now ? card.airings.find(([, at]) => at * 1000 > now) : undefined);
const dateAndTime = (at: number) => new Date(at * 1000).toLocaleString('en-US', { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });

function firstAiring(card: Card, now: number | null): string {
	const next = nextAiring(card, now);
	return next ? `Episode ${next[0]} airs ${dateAndTime(next[1])}.` : 'Nothing has aired yet.';
}

/** The rows of Details (`AnimeInfoSection`). */
function facts(card: Card, minutes: number, studios: string[], source: string | null, now: number | null): [string, string][] {
	const next = nextAiring(card, now);
	const all: [string, string | null | undefined | false][] = [
		['Format', nameOf(card.format, formats)],
		['Episodes', !!card.episodes && `${card.episodes}${minutes ? ` · ${minutes} min` : ''}`],
		['Status', nameOf(card.status, airingStatuses)],
		['Next Episode', next && `Episode ${next[0]}, ${dateAndTime(next[1])}`],
		['Season', !!card.season && !!card.year && `${nameOf(card.season, seasonNames)} ${card.year}`],
		['Studio', studios.join(', ')],
		['Source', source],
		['Score', !!card.score && `${card.score}%`],
		['Also Known As', card.other.join('\n')],
	];
	return all.filter((row): row is [string, string] => !!row[1]);
}
