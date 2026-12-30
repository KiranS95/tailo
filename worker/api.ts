export interface AboutContent {
  company_name: string;
  tagline: string;
  heading: string;
  body: string;
  language: string;
  website?:string; contact_email?:string; contact_phone?:string; vision?:string; mission?:string; services?:string;
}
export interface Services {
  readAbout(language: 'en'|'kn'): Promise<AboutContent | null>;
}
function json(data: unknown, status = 200) {
  return Response.json(data, {
    status,
    headers: {'Cache-Control':'no-store', 'X-Content-Type-Options':'nosniff'}
  });
}
// No private data or mutation endpoints are exposed by this starter.
export async function handleApi(request: Request, services: Services): Promise<Response> {
  const url = new URL(request.url);
  if (request.method !== 'GET') return json({error:'Method not allowed'},405);
  if (url.pathname === '/api/health') return json({status:'ok',release:'V108.1-subscriptions-notifications'});
  if (url.pathname === '/api/about') {
    const language = url.searchParams.get('lang') === 'kn' ? 'kn' : 'en';
    try {
      const about = await services.readAbout(language);
      return about ? json(about) : json({error:'Published company information unavailable'},503);
    } catch {
      return json({error:'Company information temporarily unavailable'},503);
    }
  }
  return json({error:'Not found'},404);
}
