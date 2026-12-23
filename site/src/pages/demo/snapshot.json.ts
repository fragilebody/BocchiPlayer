import type { APIRoute } from 'astro';
import { demo } from '../../demo/data';

/** What the services said, for the next build (`demo/data/snapshot.ts`). */
export const GET: APIRoute = async ({ site }) => Response.json((await demo(site))?.snapshot ?? {});
