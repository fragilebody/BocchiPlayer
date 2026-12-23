import path from 'node:path';
import sharp from 'sharp';

/** The README's screenshot. It is a slideshow several megabytes large: the site shows its first picture. */
const file = path.resolve('../example.webp');

export const widths = [720, 1200, 1800];

/** The first picture without the empty border around the window. */
export async function screenshot(width: number) {
	const trimmed = await sharp(file, { page: 0 }).trim().toBuffer();
	return sharp(trimmed).resize({ width }).webp({ quality: 82 }).toBuffer({ resolveWithObject: true });
}
