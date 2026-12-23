import type { APIRoute, GetStaticPaths } from 'astro';
import { demo } from '../../../demo/data';

/** An anime's page, fetched when it is opened. */
export const getStaticPaths = (async () => {
	const details = (await demo(import.meta.env.SITE ? new URL(import.meta.env.SITE) : undefined))?.details ?? [];
	return details.map((one) => ({ params: { id: String(one.id) }, props: { one } }));
}) satisfies GetStaticPaths;

export const GET: APIRoute = ({ props }) => Response.json(props.one);
