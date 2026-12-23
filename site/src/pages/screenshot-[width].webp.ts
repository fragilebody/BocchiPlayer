import type { APIRoute } from 'astro';
import { screenshot, widths } from '../lib/screenshot';

export const getStaticPaths = () => widths.map((width) => ({ params: { width: String(width) } }));

export const GET: APIRoute = async ({ params }) => {
	const { data } = await screenshot(Number(params.width));
	return new Response(new Uint8Array(data), { headers: { 'Content-Type': 'image/webp' } });
};
