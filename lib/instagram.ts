/**
 * Accept post / reel / tv links, strip tracking params, return a canonical URL.
 * Returns null for anything that isn't an Instagram post link.
 */
const IG_PATH = /^\/(?:[\w.]+\/)?(p|reel|reels|tv)\/([\w-]+)\/?$/;

export function normalizeInstagramUrl(input: string): string | null {
  if (instagramShareUrl(input)) return null; // its code isn't the post's: follow it first
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return null;
  }
  const host = url.hostname.replace(/^www\./, "");
  if (host !== "instagram.com" && host !== "instagr.am") return null;
  const m = url.pathname.match(IG_PATH);
  if (!m) return null;
  const kind = m[1] === "reels" ? "reel" : m[1];
  return `https://www.instagram.com/${kind}/${m[2]}/`;
}

/**
 * Instagram's share button hands over a short link since ~2026-12-10:
 * instagram.com/share/EJuskvOYO (also /share/reel/… and /share/p/…). Its code is not the
 * post's; the link redirects to the post. Same rule as `InstagramURL.share` in PostReader.swift.
 */
export function instagramShareUrl(input: string): string | null {
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return null;
  }
  const host = url.hostname.replace(/^(www|m)\./, "");
  if (host !== "instagram.com") return null;
  const m = url.pathname.match(/^\/share\/(?:(?:p|reel|reels|tv)\/)?([\w-]+)\/?$/);
  return m ? `https://www.instagram.com${url.pathname}` : null;
}

/** A share link → the post it redirects to (canonical), or null when it leads nowhere readable. */
export async function resolveInstagramShare(shareUrl: string): Promise<string | null> {
  const headers = { "user-agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148" };
  let at = shareUrl;
  for (let hop = 0; hop < 4; hop++) {
    const res = await fetch(at, { redirect: "manual", headers, signal: AbortSignal.timeout(8000) });
    const next = res.headers.get("location");
    if (!next) return normalizeInstagramUrl(at);
    at = new URL(next, at).toString();
    const post = normalizeInstagramUrl(at);
    if (post) return post;
  }
  return null;
}

// Paths that aren't accounts.
const NOT_HANDLES = new Set(["share", "p", "reel", "reels", "tv", "explore", "accounts", "stories", "direct", "about", "legal", "developer", "web"]);

/**
 * A profile link (instagram.com/restaurangvra/?hl=en) or a bare "@restaurangvra" →
 * https://www.instagram.com/restaurangvra/. A venue's own account is the venue
 * (Mert, 2026-10-14: "save places directly from the IG account"). Same rule in PostReader.swift.
 */
export function normalizeInstagramProfile(input: string): string | null {
  const s = input.trim();
  const at = s.match(/^@([\w.]{3,30})$/);
  if (at) return `https://www.instagram.com/${at[1].toLowerCase()}/`;
  let url: URL;
  try {
    url = new URL(s);
  } catch {
    return null;
  }
  const host = url.hostname.replace(/^(www|m)\./, "");
  if (host !== "instagram.com") return null;
  const m = url.pathname.match(/^\/([\w.]{2,30})\/?$/);
  if (!m || NOT_HANDLES.has(m[1].toLowerCase())) return null;
  return `https://www.instagram.com/${m[1].toLowerCase()}/`;
}
