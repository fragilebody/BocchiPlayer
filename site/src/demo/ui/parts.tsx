import type { ComponentChildren, TargetedEvent } from 'preact';
import { useEffect, useId, useRef, useState } from 'preact/hooks';
import type { Card, Viewing } from '../types';
import { airingLabel, statusNames, subtitle } from './format';
import { icons, type IconName } from './icons';
import { preloading, useStore } from './store';

export function Icon({ name, size = 16, isFilled }: { name: IconName; size?: number; isFilled?: boolean }) {
	return (
		<svg
			class={isFilled ? 'icon filled' : 'icon'}
			width={size}
			height={size}
			viewBox="0 0 24 24"
			aria-hidden="true"
			dangerouslySetInnerHTML={{ __html: icons[name] }}
		/>
	);
}

/** A page's bar: its title, and its buttons on the right. The Back button is the window's. */
export function Toolbar({ title, detail, middle, children }: { title: string; detail?: string; middle?: ComponentChildren; children?: ComponentChildren }) {
	return (
		<header class="toolbar">
			<div class="toolbar-title">
				<strong>{title}</strong>
				{detail && <span>{detail}</span>}
			</div>
			{middle}
			<div class="toolbar-items">{children}</div>
		</header>
	);
}

export function SearchField({ prompt, text, onText }: { prompt: string; text: string; onText: (text: string) => void }) {
	return (
		<label class="search-field glass">
			<Icon name="search" size={14} />
			<input
				type="search"
				placeholder={prompt}
				aria-label={prompt}
				value={text}
				autocomplete="off"
				spellcheck={false}
				onInput={(event) => onText(event.currentTarget.value)}
			/>
		</label>
	);
}

/** A toolbar button with a panel under it. */
export interface PopoverProps {
	label: string;
	icon: ComponentChildren;
	isWide?: boolean;
	children: (close: () => void) => ComponentChildren;
}

export function Popover({ label, icon, isWide, children }: PopoverProps) {
	const [isOpen, setOpen] = useState(false);
	const place = useRef<HTMLDivElement>(null);
	const id = useId();
	useEffect(() => {
		if (!isOpen) return;
		const outside = (event: Event) => !place.current?.contains(event.target as Node) && setOpen(false);
		const escape = (event: KeyboardEvent) => event.key === 'Escape' && setOpen(false);
		document.addEventListener('pointerdown', outside);
		document.addEventListener('keydown', escape);
		return () => {
			document.removeEventListener('pointerdown', outside);
			document.removeEventListener('keydown', escape);
		};
	}, [isOpen]);
	return (
		<div class="popover-place" ref={place}>
			<button type="button" class={isWide ? 'round wide glass' : 'round glass'} title={label} aria-label={label} aria-expanded={isOpen} aria-controls={id} onClick={() => setOpen(!isOpen)}>
				{icon}
			</button>
			{isOpen && (
				<div class="popover" id={id}>
					{children(() => setOpen(false))}
				</div>
			)}
		</div>
	);
}

/** Cards side by side. They can be dragged with the mouse, as in the app. */
export function Row({ children, class: name = '', centered }: { children: ComponentChildren; class?: string; centered?: string }) {
	const row = useRef<HTMLDivElement>(null);
	const drag = useRef<{ x: number; from: number; moved: boolean } | null>(null);
	useEffect(() => {
		const card = centered && row.current?.querySelector<HTMLElement>(`[data-card="${centered}"]`);
		if (!card || !row.current) return;
		const inset = parseFloat(getComputedStyle(row.current).paddingLeft);
		const wanted = card.offsetLeft + card.offsetWidth / 2 - inset - (row.current.clientWidth - inset) / 2;
		row.current.scrollTo({ left: wanted, behavior: row.current.dataset.centered ? 'smooth' : 'instant' });
		row.current.dataset.centered = 'yes';
	}, [centered]);
	useEffect(() => {
		// Safari goes a page back or forward once a row is at its end; `overscroll-behavior` alone doesn't always stop it.
		const onWheel = (event: WheelEvent) => {
			const { scrollLeft, clientWidth, scrollWidth } = row.current!;
			const isSideways = Math.abs(event.deltaX) > Math.abs(event.deltaY);
			const isAtEnd = event.deltaX < 0 ? scrollLeft <= 0 : scrollLeft + clientWidth >= scrollWidth - 1;
			if (isSideways && isAtEnd) event.preventDefault();
		};
		const current = row.current!;
		current.addEventListener('wheel', onWheel, { passive: false });
		return () => current.removeEventListener('wheel', onWheel);
	}, []);
	return (
		<div
			class={`row ${name}`}
			ref={row}
			onPointerDown={(event) => {
				if (event.pointerType === 'mouse' && event.button === 0) drag.current = { x: event.clientX, from: row.current!.scrollLeft, moved: false };
			}}
			onPointerMove={(event) => {
				const start = drag.current;
				if (!start) return;
				if (!(event.buttons & 1)) return void (drag.current = null);
				const distance = event.clientX - start.x;
				if (!start.moved && Math.abs(distance) < 4) return;
				start.moved = true;
				row.current!.setPointerCapture(event.pointerId);
				row.current!.scrollLeft = start.from - distance;
			}}
			onPointerCancel={() => (drag.current = null)}
			// The click that ends a drag opens nothing. It comes after `pointerup`.
			onClickCapture={(event) => {
				if (drag.current?.moved) event.stopPropagation();
				drag.current = null;
			}}
			onDragStart={(event) => event.preventDefault()}
		>
			{children}
		</div>
	);
}

export const Picture = ({ src, class: name }: { src: string | null; class?: string }) =>
	src ? <img class={name} src={src} alt="" loading="lazy" decoding="async" draggable={false} /> : <Icon name="film" size={22} />;

/** An anime's poster (`AnimePosterCard`). */
export function Poster({ card }: { card: Card }) {
	const { show, now } = useStore();
	const airing = airingLabel(card, now);
	const status = card.entry?.status;
	return (
		<button type="button" class="poster" onClick={() => show(card.id)} {...preloading(card.id)}>
			<span class="picture" style={{ background: card.color ?? undefined }}>
				<Picture src={card.cover} />
				{status && (
					<span class="list-mark" title={statusNames[status]}>
						<Icon name={status} size={14} />
					</span>
				)}
				{airing && <span class="airing">{airing}</span>}
			</span>
			<span class="poster-title">{card.title}</span>
			<span class="poster-detail">
				<span>{subtitle(card)}</span>
				{!!card.entry?.score && (
					<span class="own-score" title="Your rating">
						<Icon name="star" size={8} isFilled /> {card.entry.score}
					</span>
				)}
			</span>
		</button>
	);
}

export const Grid = ({ cards }: { cards: Card[] }) => (
	<div class="grid">
		{cards.map((card) => (
			<Poster key={card.id} card={card} />
		))}
	</div>
);

/** An episode to go on with (`ResumeRow`). A click opens its page, the button under the pointer plays. */
export function ResumeCard({ viewing }: { viewing: Viewing }) {
	const { card, show, note } = useStore();
	return (
		<div class="resume playable">
			<button type="button" class="resume-open" onClick={() => show(viewing.id, viewing.episode)} {...preloading(viewing.id)}>
				<span class="picture">
					<Picture src={viewing.image} />
					{viewing.position !== null && (
						<span class="resume-bar">
							<span style={{ width: `${viewing.position * 100}%` }} />
						</span>
					)}
				</span>
				<span class="resume-series">{card(viewing.id).title}</span>
				<span class="resume-title">
					{viewing.title === `Episode ${viewing.episode}` ? viewing.title : `EP${String(viewing.episode).padStart(2, '0')} - ${viewing.title}`}
				</span>
			</button>
			<PlayMark label={`Play episode ${viewing.episode} of ${card(viewing.id).title}`} onPlay={() => note('play')} />
		</div>
	);
}

export const PlayMark = ({ label, onPlay }: { label: string; onPlay: () => void }) => (
	<button type="button" class="play-mark" aria-label={label} title="Play" onClick={onPlay}>
		<Icon name="play" size={18} isFilled />
	</button>
);

export const Empty = ({ icon, title, children }: { icon: IconName; title: string; children: ComponentChildren }) => (
	<div class="empty">
		<Icon name={icon} size={40} />
		<strong>{title}</strong>
		<div>{children}</div>
	</div>
);

type TargetedHandler = (event: TargetedEvent<HTMLDivElement>) => void;

/** A page that scrolls, once the demo has been clicked. */
export function Page({ children, class: name = '', onScroll, place }: { children: ComponentChildren; class?: string; onScroll?: TargetedHandler; place?: { current: HTMLDivElement | null } }) {
	return (
		<div class={`scroll ${name}`} onScroll={onScroll} ref={place}>
			{children}
		</div>
	);
}
