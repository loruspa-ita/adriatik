const API = 'https://www.googleapis.com/youtube/v3';

async function youtube(resource, params, key) {
 const url = new URL(API + '/' + resource);
 url.search = new URLSearchParams({...params, key});
 const response = await fetch(url, {signal: AbortSignal.timeout(6000)});
 if (!response.ok) throw new Error('YouTube API HTTP ' + response.status);
 return response.json();
}

function durationInSeconds(value) {
 const match = /^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$/.exec(value || '');
 if (!match) return null;
 const [, days, hours, minutes, seconds] = match;
 return Number(days || 0) * 86400 + Number(hours || 0) * 3600 +
  Number(minutes || 0) * 60 + Number(seconds || 0);
}

async function readPublicVideoDuration(id) {
 try {
  const url = new URL('https://www.youtube.com/watch');
  url.searchParams.set('v', id);
  const response = await fetch(url, {signal: AbortSignal.timeout(4500)});
  if (!response.ok) return null;
  const html = await response.text();
  const details = /"videoDetails"\s*:\s*\{\s*"videoId"\s*:\s*"([\w-]{11})"\s*,\s*"title"\s*:\s*"(?:[^"\\]|\\.)*"\s*,\s*"lengthSeconds"\s*:\s*"(\d+)"/.exec(html);
  return details?.[1] === id ? Number(details[2]) || null : null;
 } catch {
  return null;
 }
}

module.exports = async function handler(req, res) {
 if (req.method !== 'GET') return res.status(405).end();
 const {id, type = 'playlist'} = req.query;
 if (!['playlist', 'video'].includes(type)) return res.status(400).end();
 if (typeof id !== 'string') return res.status(400).end();
 const videoIds = type === 'video' ? id.split(',') : [];
 if (type === 'video'
  ? videoIds.length > 50 || !videoIds.every(value => /^[\w-]{11}$/.test(value))
  : !/^[\w-]{2,100}$/.test(id)) return res.status(400).end();
 const key = process.env.YOUTUBE_API_KEY;
 if (!key) return res.status(503).json({error: 'YouTube metadata is not configured'});
 try {
  const tracks = [];
  if (type === 'video') {
   tracks.push(...videoIds.map(id => ({id})));
  } else {
   let pageToken;
   do {
     const page = await youtube('playlistItems', {
      playlistId: id, part: 'snippet', maxResults: '50',
      fields: 'nextPageToken,items(snippet(title,resourceId/videoId))',
      ...(pageToken && {pageToken})
     }, key);
     for (const {snippet} of page.items) {
      tracks.push({id: snippet.resourceId.videoId, title: snippet.title});
     }
     pageToken = page.nextPageToken;
   } while (pageToken);
  }

  const ids = [...new Set(tracks.map(track => track.id))];
  const durations = new Map();
  for (let offset = 0; offset < ids.length; offset += 50) {
   const page = await youtube('videos', {
    id: ids.slice(offset, offset + 50).join(','), part: 'contentDetails',
    fields: 'items(id,contentDetails/duration)'
   }, key);
   for (const video of page.items) {
    durations.set(video.id, durationInSeconds(video.contentDetails.duration) || null);
   }
  }
  res.setHeader('Cache-Control', 'public, s-maxage=900, stale-while-revalidate=3600');
  return res.json({tracks: tracks.map(track => ({...track, duration: durations.get(track.id) ?? null}))});
 } catch (error) {
  console.warn('YouTube metadata lookup failed:', error.message);
  if (type === 'video' && videoIds.length <= 6) {
   const tracks = await Promise.all(videoIds.map(async id => ({id, duration: await readPublicVideoDuration(id)})));
   if (tracks.some(track => track.duration !== null)) return res.json({tracks});
  }
  return res.status(502).json({error: 'YouTube metadata unavailable'});
 }
};
