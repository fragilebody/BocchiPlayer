import { useEffect, useState } from 'preact/hooks';
import { formats, nameOf } from './format';
import { noFilters } from './filters';
import { Icon, Page, Poster, ResumeCard, Row } from './parts';
import { useStore } from './store';
import type { Card, ListStatus, Season, Viewing } from '../types';

/** Before the page runs, only the cards in sight are there: the rest would only make it larger. */
const cardsAtFirst = 7;

/** Home (`AnimeHomeView`), with its rows in the app's order. */
export function Home({ isCovered }: { isCovered: boolean }) {
	const store = useStore();
	const { cards, charts, season, continueWatching, nextUp, openList, openSearch, now } = store;
	const chart = (ids: number[]) => ids.map(store.card);
	const list = (...statuses: ListStatus[]) =>
		cards.filter((card) => card.entry && statuses.includes(card.entry.status)).sort((a, b) => a.entry!.updated - b.entry!.updated);
	const search = (sort: string, filters = {}) => openSearch({ text: '', sort, filters: { ...noFilters, ...filters } });
	const of = ({ season, year }: Season) => ({ season, year });

	const rows: [string, Card[], () => void][] = [
		['Watching', list('CURRENT', 'REPEATING'), () => openList('CURRENT')],
		['Planning', list('PLANNING'), () => openList('PLANNING')],
		['Airing Now', chart(charts.airingNow), () => search('popularity', { status: 'RELEASING' })],
		['Trending Now', chart(charts.trending), () => search('trending')],
		['Popular This Season', chart(charts.thisSeason), () => search('popularity', of(season.now))],
		['Upcoming Next Season', chart(charts.nextSeason), () => search('popularity', of(season.next))],
		['All Time Popular', chart(charts.popular), () => search('popularity')],
		['Completed', list('COMPLETED'), () => openList('COMPLETED')],
	];
	return (
		<Page>
			<Banner isCovered={isCovered} />
			<div class="shelves">
				<Resume title="Continue Watching" viewings={continueWatching} />
				<Resume title="Next Up" viewings={nextUp} />
				{rows.map(
					([title, cards, showAll]) =>
						cards.length > 0 && (
							<section key={title}>
								<button type="button" class="shelf-title" title="Show All" onClick={showAll}>
									{title} <Icon name="next" size={16} />
								</button>
								<Row>
									{(now ? cards : cards.slice(0, cardsAtFirst)).map((card) => (
										<Poster key={card.id} card={card} />
									))}
								</Row>
							</section>
						),
				)}
			</div>
		</Page>
	);
}

const Resume = ({ title, viewings }: { title: string; viewings: Viewing[] }) =>
	viewings.length > 0 ? (
		<section>
			<h3 class="shelf-title">{title}</h3>
			<Row>
				{viewings.map((viewing) => (
					<ResumeCard key={viewing.id} viewing={viewing} />
				))}
			</Row>
		</section>
	) : null;

/** Trending anime, one after the other (`HomeBanner`). */
function Banner({ isCovered }: { isCovered: boolean }) {
	const { banner, card, show, now } = useStore();
	const [index, setIndex] = useState(0);
	const [isHeld, setHeld] = useState(false);
	useEffect(() => {
		if (isCovered || isHeld || banner.length < 2 || matchMedia('(prefers-reduced-motion: reduce)').matches) return;
		const timer = setInterval(() => !document.hidden && setIndex((index) => (index + 1) % banner.length), 8000);
		return () => clearInterval(timer);
	}, [isCovered, isHeld, banner.length, index]);
	if (banner.length === 0) return <div class="no-banner" />;
	const current = banner[index];
	const anime = card(current.id);
	const facts = [nameOf(anime.format, formats), anime.year, anime.episodes && `${anime.episodes} episodes`, anime.genres.slice(0, 3).join(', ')];
	return (
		<div class="banner" style={{ background: `linear-gradient(${anime.color ?? '#000'} 80%, #111 80%)` }} onFocusCapture={() => setHeld(true)} onBlurCapture={() => setHeld(false)}>
			{banner.map(
				({ id, picture }, at) =>
					// The one shown, and once the page runs the next one, so that it is there in time.
					(at === index || (now && (at === (index + 1) % banner.length || at === (index + banner.length - 1) % banner.length))) && (
						<img key={id} class={at === index ? 'shown' : ''} src={picture} alt="" loading="lazy" decoding="async" draggable={false} />
					),
			)}
			<div class="banner-text">
				<strong>{anime.title}</strong>
				<span class="banner-facts">{facts.filter(Boolean).join('  ·  ')}</span>
				{current.description && <p>{current.description}</p>}
				<div class="banner-actions">
					<button type="button" class="prominent" onClick={() => show(current.id)}>
						<Icon name="info" size={14} /> View
					</button>
					<div class="dots">
						{banner.map(({ id }, at) => (
							<button key={id} type="button" aria-label={card(id).title} title={card(id).title} aria-current={at === index} onClick={() => setIndex(at)} />
						))}
					</div>
				</div>
			</div>
		</div>
	);
}
