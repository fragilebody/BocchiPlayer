import type { ComponentChildren } from 'preact';
import { useEffect, useMemo, useRef, useState } from 'preact/hooks';
import type { Card, Viewing } from '../types';
import { matchesText } from './filters';
import { addDays, dayStart, episodeLabel, statusNames, time } from './format';
import { Empty, Icon, Page, Picture, SearchField, Toolbar } from './parts';
import { preloading, useStore } from './store';

const weekday = (day: Date) => day.toLocaleDateString('en-US', { weekday: 'short' });
const monthAndDay = (day: Date) => day.toLocaleDateString('en-US', { month: 'short', day: 'numeric' });

interface Slot {
	card: Card;
	episode: number;
	date: Date;
}

/** What airs in a week, day by day (`ScheduleView`). */
export function Schedule() {
	const { cards, now, note, show } = useStore();
	const [week, setWeek] = useState(0);
	const [onListOnly, setOnListOnly] = useState(false);
	const [inView, setInView] = useState(0);
	const page = useRef<HTMLDivElement>(null);
	// Known to be there: this page only opens on a click.
	const today = dayStart(new Date(now ?? 0));
	const start = addDays(today, 7 * week - today.getDay());
	const days = Array.from({ length: 7 }, (_, index) => addDays(start, index));

	const byDay = useMemo(() => {
		const slots = cards
			.filter((card) => !onListOnly || card.entry)
			.flatMap((card) => card.airings.map(([episode, at]): Slot => ({ card, episode, date: new Date(at * 1000) })))
			.sort((a, b) => a.date.getTime() - b.date.getTime());
		return days.map((day) => slots.filter(({ date }) => dayStart(date).getTime() === day.getTime()));
	}, [cards, onListOnly, start.getTime()]);
	const isToday = (day: Date) => day.getTime() === today.getTime();
	const listed = days.map((day, index) => ({ day, index, slots: byDay[index] })).filter(({ day, slots }) => slots.length > 0 || isToday(day));

	function scrollTo(index: number, behavior: ScrollBehavior) {
		const day = page.current?.querySelector<HTMLElement>(`[data-day="${index}"]`);
		if (!day) return;
		setInView(index);
		page.current!.scrollTo({ top: day.offsetTop - topInset, behavior });
	}
	// This week opens at today, any other at its start.
	useEffect(() => {
		if (week === 0) scrollTo(today.getDay(), 'instant');
		else {
			setInView(listed[0]?.index ?? 0);
			page.current?.scrollTo({ top: 0 });
		}
	}, [week, onListOnly]);

	function onScroll() {
		const top = page.current!.scrollTop + topInset + 40;
		const rows = [...page.current!.querySelectorAll<HTMLElement>('[data-day]')];
		const current = rows.findLast((row) => row.offsetTop <= top) ?? rows[0];
		if (current) setInView(Number(current.dataset.day));
	}

	return (
		<>
			<Toolbar
				title="Schedule"
				detail={`${monthAndDay(days[0])} – ${monthAndDay(days[6])}`}
				middle={
					<div class="weeks glass">
						<button type="button" aria-label="Previous Week" title="Previous Week" disabled={week <= -1} onClick={() => setWeek(week - 1)}>
							<Icon name="back" size={16} />
						</button>
						<button type="button" title="Go to Today" onClick={() => (week === 0 ? scrollTo(today.getDay(), 'smooth') : setWeek(0))}>
							This Week
						</button>
						<button type="button" aria-label="Next Week" title="Next Week" disabled={week >= 4} onClick={() => setWeek(week + 1)}>
							<Icon name="next" size={16} />
						</button>
					</div>
				}
			>
				<button type="button" class={onListOnly ? 'on-lists glass on' : 'on-lists glass'} aria-pressed={onListOnly} onClick={() => setOnListOnly(!onListOnly)}>
					<Icon name="onLists" size={15} /> On My Lists
				</button>
				<div class="segments glass">
					<button type="button" aria-pressed="true">
						Subbed
					</button>
					<button type="button" aria-pressed="false" onClick={() => note('dub')}>
						Dubbed
					</button>
				</div>
			</Toolbar>
			<div class="day-strip">
				{days.map((day, index) => (
					<button
						key={index}
						type="button"
						class={`${isToday(day) ? 'today' : ''}${index === inView ? ' in-view' : ''}`}
						disabled={byDay[index].length === 0 && !isToday(day)}
						onClick={() => scrollTo(index, 'smooth')}
					>
						{weekday(day)} {day.getDate()}
					</button>
				))}
			</div>
			<Page class="days with-strip" place={page} onScroll={onScroll}>
				{listed.map(({ day, index, slots }) => (
					<DayRow key={index} day={day} index={index} isToday={isToday(day)}>
						{slots.length > 0 ? (
							slots.map(({ card, episode, date }) => {
								const isOut = date.getTime() <= now!;
								const isWatched = card.entry?.status === 'COMPLETED' || episode <= (card.entry?.progress ?? 0);
								const detail = [episodeLabel(card, episode), time(date), isWatched ? 'Watched' : isOut && 'Aired'];
								return (
									<DayCard
										key={`${card.id} ${episode}`}
										card={card}
										detail={detail.filter(Boolean).join(' · ')}
										status={card.entry && statusNames[card.entry.status]}
										isDimmed={isWatched || (isOut && !card.entry)}
										onOpen={() => show(card.id, isOut ? episode : undefined)}
									/>
								);
							})
						) : (
							<span class="no-episodes">No episodes today</span>
						)}
					</DayRow>
				))}
				{listed.length === 0 && (
					<Empty icon="schedule" title="Nothing airing">
						{onListOnly ? 'Nothing on your lists airs this week.' : 'Nothing in the demo airs this week.'}
					</Empty>
				)}
			</Page>
		</>
	);
}

/** What the title bar and the row of days cover, with the gap above a day. */
const topInset = 88;

/** What was played, latest first (`HistoryView`). */
export function History() {
	const { history, card, now, note, show } = useStore();
	const [text, setText] = useState('');
	const today = dayStart(new Date(now ?? 0));
	const shown = history.filter((viewing) => matchesText(card(viewing.id), text));
	const days: { day: Date; viewings: (Viewing & { at: Date })[] }[] = [];
	for (const viewing of shown) {
		const at = new Date((now ?? 0) - viewing.hoursAgo * 3_600_000);
		const day = dayStart(at);
		if (days.at(-1)?.day.getTime() !== day.getTime()) days.push({ day, viewings: [] });
		days.at(-1)!.viewings.push({ ...viewing, at });
	}
	const name = (day: Date) => (day.getTime() === today.getTime() ? 'Today' : day.getTime() === addDays(today, -1).getTime() ? 'Yesterday' : undefined);
	return (
		<>
			<Toolbar title="History" detail={shown.length === history.length ? `${history.length} episodes` : `${shown.length} of ${history.length} episodes`}>
				<button type="button" class="round glass" title="Clear History…" aria-label="Clear History…" onClick={() => note('list')}>
					<Icon name="trash" size={16} />
				</button>
				<SearchField prompt="Filter by title" text={text} onText={setText} />
			</Toolbar>
			<Page class="days">
				{days.map(({ day, viewings }) => (
					<DayRow key={day.getTime()} day={day} name={name(day)} isToday={name(day) === 'Today'}>
						{viewings.map((viewing) => {
							const anime = card(viewing.id);
							const left = viewing.position !== null && `${Math.max(1, Math.round(viewing.minutes * (1 - viewing.position)))}m left`;
							return (
								<DayCard
									key={`${viewing.id} ${viewing.episode}`}
									card={anime}
									detail={[episodeLabel(anime, viewing.episode), time(viewing.at), left || 'Watched'].filter(Boolean).join(' · ')}
									position={viewing.position ?? undefined}
									onOpen={() => show(viewing.id, viewing.episode)}
								/>
							);
						})}
					</DayRow>
				))}
				{days.length === 0 && (
					<Empty icon="search" title={`No Results for “${text}”`}>
						Check the spelling or try a new search.
					</Empty>
				)}
			</Page>
		</>
	);
}

/** A day and its cards (`DayRow`). */
const DayRow = ({ day, index, name, isToday, children }: { day: Date; index?: number; name?: string; isToday: boolean; children: ComponentChildren }) => (
	<section class={isToday ? 'day today' : 'day'} data-day={index}>
		<h3 class="date" aria-label={day.toLocaleDateString('en-US', { weekday: 'long', month: 'long', day: 'numeric' })}>
			<span>{name ?? weekday(day)}</span>
			<strong>{day.getDate()}</strong>
		</h3>
		<div class="day-cards">{children}</div>
	</section>
);

function DayCard({ card, detail, status, position, isDimmed, onOpen }: { card: Card; detail: string; status?: string; position?: number; isDimmed?: boolean; onOpen: () => void }) {
	return (
		<button type="button" class={isDimmed ? 'day-card dimmed' : 'day-card'} onClick={onOpen} {...preloading(card.id)}>
			<span class="picture" style={{ background: card.color ?? undefined }}>
				<Picture src={card.cover} />
			</span>
			<span class="day-text">
				<span class="day-title">{card.title}</span>
				<span class="day-detail">{detail}</span>
				{status && (
					<span class="day-status">
						<Icon name={card.entry!.status} size={11} /> {status}
					</span>
				)}
				{position !== undefined && (
					<span class="day-bar">
						<span style={{ width: `${position * 100}%` }} />
					</span>
				)}
			</span>
		</button>
	);
}
