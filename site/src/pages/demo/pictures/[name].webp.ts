import type { APIRoute, GetStaticPaths } from 'astro';
import { demo } from '../../../demo/data';
import { Pictures } from '../../../demo/data/pictures';

export const getStaticPaths = (async () => {
	const names = (await demo(import.meta.env.SITE ? new URL(import.meta.env.SITE) : undefined))?.pictures ?? [];
	return names.map((name) => ({ params: { name: name.replace('.webp', '') } }));
}) satisfies GetStaticPaths;

export const GET: APIRoute = async ({ params }) =>
	new Response(new Uint8Array(await Pictures.read(`${params.name}.webp`)), { headers: { 'content-type': 'image/webp' } });
