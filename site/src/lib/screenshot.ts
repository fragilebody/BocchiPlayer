import path from 'node:path';
import sharp from 'sharp';

/** The README's screenshot. It is a slideshow several megabytes large: the site shows its first picture. */
const file = path.resolve('../example.webp');

/** The smallest one is only for the glow behind the window. */
export const glowWidth = 96;
export const widths = [720, 1200, 1774];

/** Where the window is in the picture: without the empty border and the shadow around it. */
async function findWindow() {
	const { data, info } = await sharp(file, { page: 0 }).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
	const isSolid = (x: number, y: number) => data[(y * info.width + x) * 4 + 3] > 250;
	const middleX = info.width >> 1;
	const middleY = info.height >> 1;
	let left = 0;
	let right = info.width - 1;
	let top = 0;
	let bottom = info.height - 1;
	while (left < middleX && !isSolid(left, middleY)) left++;
	while (right > middleX && !isSolid(right, middleY)) right--;
	while (top < middleY && !isSolid(middleX, top)) top++;
	while (bottom > middleY && !isSolid(middleX, bottom)) bottom--;
	// The top edge starts where the rounded corner ends.
	let corner = left;
	while (corner < middleX && !isSolid(corner, top + 1)) corner++;
	return { left, top, width: right - left + 1, height: bottom - top + 1, radius: corner - left };
}

export const appWindow = await findWindow();

export function screenshot(width: number) {
	const { left, top, width: w, height: h } = appWindow;
	return sharp(file, { page: 0 })
		.extract({ left, top, width: w, height: h })
		.resize({ width, withoutEnlargement: true })
		.webp({ quality: 82 })
		.toBuffer();
}
