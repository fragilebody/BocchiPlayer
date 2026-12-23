import type { APIRoute } from 'astro';
import { glowWidth, screenshot, widths } from '../lib/screenshot';

export const getStaticPaths = () => [glowWidth, ...widths].map((width) => ({ params: { width: String(width) } }));

export const GET: APIRoute = async ({ params }) => {
	const data = await screenshot(Number(params.width));
	return new Response(new Uint8Array(data), { headers: { 'Content-Type': 'image/webp' } });
};
