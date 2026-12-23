/** Answers as JSON; null for a 404. Tries again when the service is busy, and throws when that doesn't help. */
export async function getJSON(url: string, init: RequestInit = {}, tries = 3): Promise<any> {
	for (let attempt = 1; ; attempt++) {
		let wait = attempt * 2;
		try {
			const response = await fetch(url, { ...init, signal: AbortSignal.timeout(20_000) });
			if (response.ok) return await response.json();
			if (response.status === 404) return null;
			const { host } = new URL(url);
			if (attempt === tries || (response.status < 500 && response.status !== 429)) throw new Refused(`${host} answered ${response.status}`);
			wait = Math.min(Number(response.headers.get('retry-after')) || wait, 65);
		} catch (error) {
			if (error instanceof Refused || attempt === tries) throw error;
		}
		await new Promise((done) => setTimeout(done, wait * 1000));
	}
}

class Refused extends Error {}

/** `work` for each item, `limit` at a time. */
export async function mapLimited<Item, Result>(items: Item[], limit: number, work: (item: Item) => Promise<Result>): Promise<Result[]> {
	const results = new Array<Result>(items.length);
	let next = 0;
	await Promise.all(
		Array.from({ length: Math.min(limit, items.length) }, async () => {
			while (next < items.length) {
				const index = next++;
				results[index] = await work(items[index]);
			}
		}),
	);
	return results;
}
