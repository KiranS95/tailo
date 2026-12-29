import { neon } from '@neondatabase/serverless';
import { handleApi, type AboutContent } from './api';

interface Env {
  DATABASE_URL?: string;
  ASSETS: {fetch(request: Request): Promise<Response>};
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const path = new URL(request.url).pathname;
    if (path === '/api' || path.startsWith('/api/')) {
      return handleApi(request, {
        async readAbout(language) {
          if (!env.DATABASE_URL) return null;
          const sql = neon(env.DATABASE_URL);
          const [row] = await sql`SELECT company_name, tagline, language, heading, body
            FROM tailo.public_about WHERE language IN (${language}, 'en')
            ORDER BY (language = ${language}) DESC LIMIT 1`;
          return (row as AboutContent | undefined) ?? null;
        }
      });
    }
    return env.ASSETS.fetch(request);
  }
};
