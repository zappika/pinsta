/** The map opens on your town when a saved place is within this many km of you. */
export const NEAR_KM = 50;

export function kmBetween(a: { lat: number; lng: number }, b: { lat: number; lng: number }) {
  const r = (d: number) => (d * Math.PI) / 180;
  const h =
    Math.sin(r(b.lat - a.lat) / 2) ** 2 +
    Math.cos(r(a.lat)) * Math.cos(r(b.lat)) * Math.sin(r(b.lng - a.lng) / 2) ** 2;
  return 12742 * Math.asin(Math.sqrt(h));
}

/** Places wider than this are "worlds apart": the map frames one country, not all of them
 * (Lisbon to Oslo is ~2,800 km and fits; Japan and Spain don't). ↔ `NearMe.spreadKm` on iOS. */
export const SPREAD_KM = 4000;

/** How far apart the places are: the diagonal of the box around them. */
export function spreadKm(ps: { lat: number; lng: number }[]) {
  if (ps.length < 2) return 0;
  const lats = ps.map((p) => p.lat);
  const lngs = ps.map((p) => p.lng);
  return kmBetween({ lat: Math.min(...lats), lng: Math.min(...lngs) }, { lat: Math.max(...lats), lng: Math.max(...lngs) });
}

/** The opening screen asks for location only from this many saved places on (Sarp, 2026-10-05; two since 2026-10-15). */
export const ASK_AFTER = 2;

/**
 * What the opening screen may do with location: "locate" when the browser already
 * allows it or it hasn't been asked and the list has ASK_AFTER places; "wait" when
 * it hasn't been asked and the list is smaller (no prompt on a new list); "refused".
 */
export async function locationOnOpen(placeCount: number): Promise<"locate" | "wait" | "refused"> {
  const state = await navigator.permissions
    ?.query({ name: "geolocation" })
    .then((p) => p.state)
    .catch(() => "prompt" as const);
  if (state === "granted") return "locate";
  if (state === "denied") return "refused";
  return placeCount >= ASK_AFTER ? "locate" : "wait";
}

export function currentPosition(): Promise<{ lat: number; lng: number }> {
  return new Promise((resolve, reject) => {
    if (!navigator.geolocation) return reject(new Error("unsupported"));
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ lat: p.coords.latitude, lng: p.coords.longitude }),
      reject,
      { maximumAge: 5 * 60_000, timeout: 10_000 },
    );
  });
}

/**
 * How far a place is, for its card (Sarp, 2026-12-15: going to a place from a friend's list should be
 * easy). Walkable (under 2.5 km): "1.2 km · 15 min walk", on foot as Send to a friend counts it (straight
 * ×1.3 at 4.8 km/h). Further: "12 km". Out of town (over NEAR_KM): nothing, it says no more than the town.
 * Same as `NearMe.distanceLabel`. Change one, change the other.
 */
export function distanceLabel(km: number): string | null {
  if (km > NEAR_KM) return null;
  const dist = km < 0.1 ? "Here" : km < 10 ? `${km.toFixed(1)} km` : `${Math.round(km)} km`;
  if (km >= 2.5 || km < 0.1) return dist;
  return `${dist} · ${Math.max(1, Math.round(((km * 1.3) / 4.8) * 60))} min walk`;
}
