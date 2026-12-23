/** What the made-up account keeps on disk, the last added first (the user's choice of anime). Always fetched, whatever the charts say. */
export interface OnDisk {
	/** AniList's. */
	id: number;
	quality: string;
	/** How many of its episodes, from the first. Each is 1 byte: nobody should take them for real files (the user's choice). */
	count: number;
}

export const onDisk: OnDisk[] = [
	// Frieren: Beyond Journey's End
	{ id: 154587, quality: '1080p', count: 3 },
	// BOCCHI THE ROCK!
	{ id: 130003, quality: '1080p', count: 5 },
];
