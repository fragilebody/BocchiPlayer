/** Which season of its show an anime is, as the app names it (`SeasonName.swift`). */

const plain = (letter: string) =>
	/[\p{L}\p{N}]/u.test(letter) ? letter.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase() : '';

/** What follows `show` in `title`, however either is punctuated. */
function rest(title: string, show: string): string | null {
	const wanted = [...show].map(plain).filter(Boolean);
	const letters = [...title];
	let index = 0;
	for (; wanted.length > 0; index++) {
		if (index === letters.length) return null;
		const letter = plain(letters[index]);
		if (letter && letter !== wanted.shift()) return null;
	}
	return letters[index] && plain(letters[index]) ? null : letters.slice(index).join('');
}

const romans: Record<string, number> = { II: 2, III: 3, IV: 4, V: 5, VI: 6 };
const ordinals = ['first', 'second', 'third', 'fourth', 'fifth', 'sixth'];
const edges = '[\\s\\-–—―~〜～:：,.!?！？|/・\\[\\]「」"“”]+';
/** A longer one is a subtitle, and too much for one line. */
const longest = 45;

function tidy(text: string): string | null {
	const name = text
		.replace(/^\s*\([^)]*\)/, '')
		.replace(/\s+-([^-]+)-\s*$/, ': $1')
		.replace(new RegExp(`^${edges}|${edges}$`, 'g'), '');
	const number = /^\d+$/.test(name) ? Number(name) : romans[name];
	if (number) return number >= 2 && number <= 30 ? `Season ${number}` : name;
	return (
		name
			.replace(/^(\d{1,2})(?:st|nd|rd|th)\s+season\b/i, 'Season $1')
			.replace(/^(first|second|third|fourth|fifth|sixth)\s+season\b/i, (_, word) => `Season ${ordinals.indexOf(word.toLowerCase()) + 1}`) || null
	);
}

/** @param show TMDB's name of the show when it has other seasons too. @param number The season at TVDB. */
export function seasonName(titles: (string | null)[], show: string | null, number: number | null): string | null {
	const known = titles.filter((title): title is string => !!title);
	if (show) {
		const added = known.map((title) => rest(title, show)).find((text) => text !== null);
		const name = added ? tidy(added) : null;
		if (name && name.length <= longest) return name;
	}
	for (const title of known) {
		const match = title.match(/\bseason\s+(\d{1,2})\b/i) ?? title.match(/\b(\d{1,2})(?:st|nd|rd|th)\s+season\b/i);
		if (match) return `Season ${match[1]}`;
	}
	return show && number ? `Season ${number}` : null;
}
