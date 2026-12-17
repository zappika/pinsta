/**
 * Thin server-side wrapper around Google Places API (New).
 * Never import this from a client component — it uses the secret key.
 */
import { categorize, type Category } from "./categories";
import { countCall } from "./usage";
import { AREA_NAMES } from "./metros";

const KEY = () => {
  const k = process.env.GOOGLE_PLACES_API_KEY;
  if (!k) throw new Error("GOOGLE_PLACES_API_KEY is not set");
  return k;
};

const FIELDS = [
  "id",
  "displayName",
  "formattedAddress",
  "location",
  "primaryType",
  "addressComponents",
].join(",");

/**
 * `priceLevel` moves a call to Google's Enterprise tier (1,000 free a month, then
 * about $20 per 1,000), so only the one detail call per save asks for it; the
 * many searches behind the candidates stay on the cheaper tier.
 */
const PRICE_FIELD = "priceLevel";
/** The venue's own website, often its Instagram profile. Same Enterprise tier as the
 * price, so it rides along on that one call for free; never on the searches. */
const WEBSITE_FIELD = "websiteUri";

/** Google's price enum → how many $ to show. Free and unspecified show nothing. */
const PRICE_LEVELS: Record<string, number> = {
  PRICE_LEVEL_INEXPENSIVE: 1,
  PRICE_LEVEL_MODERATE: 2,
  PRICE_LEVEL_EXPENSIVE: 3,
  PRICE_LEVEL_VERY_EXPENSIVE: 4,
};

function toPriceLevel(raw: string | undefined | null): number | null {
  return (raw && PRICE_LEVELS[raw]) || null;
}

type AddressComponent = { longText?: string; types?: string[] };

type RawPlace = {
  id: string;
  displayName?: { text: string };
  formattedAddress?: string;
  location?: { latitude: number; longitude: number };
  primaryType?: string;
  addressComponents?: AddressComponent[];
  priceLevel?: string;
  websiteUri?: string;
};

export type PlaceCandidate = {
  placeId: string;
  name: string;
  formattedAddress: string | null;
  lat: number;
  lng: number;
  primaryType: string | null;
  category: Category;
  country: string | null;
  city: string | null;
  region: string | null;
  /** The venue's website, only on the price call (see WEBSITE_FIELD). */
  website: string | null;
  /** 1–4 ($ to $), only when asked for (see PRICE_FIELD) and Google knows it. */
  priceLevel: number | null;
};

function pick(components: AddressComponent[] | undefined, ...types: string[]) {
  if (!components) return null;
  for (const t of types) {
    const c = components.find((x) => x.types?.includes(t));
    if (c?.longText) return c.longText;
  }
  return null;
}

function toCandidate(p: RawPlace): PlaceCandidate {
  return {
    placeId: p.id,
    name: p.displayName?.text ?? "Unnamed place",
    formattedAddress: p.formattedAddress ?? null,
    lat: p.location?.latitude ?? 0,
    lng: p.location?.longitude ?? 0,
    primaryType: p.primaryType ?? null,
    category: categorize(p.primaryType),
    country: pick(p.addressComponents, "country"),
    // Google has no single "city" field; walk down from most to least specific.
    city: pick(
      p.addressComponents,
      "locality",
      "postal_town",
      "administrative_area_level_3",
      "administrative_area_level_2",
      "administrative_area_level_1",
    ),
    region: pick(p.addressComponents, "administrative_area_level_1"),
    priceLevel: toPriceLevel(p.priceLevel),
    website: p.websiteUri ?? null,
  };
}

/** `address`: a street or town to locate, not a venue (Apple searches the two apart, as the phone does). */
type Search = (query: string, near?: { lat: number; lng: number } | null, address?: boolean) => Promise<PlaceCandidate[]>;
let searchSource: Search | null = null;
/** Every search the resolvers make goes to `fn` instead of Google (the replay tries Apple Maps this way). */
export function searchWith(fn: Search | null) {
  searchSource = fn;
}

export async function searchPlaces(query: string, near?: { lat: number; lng: number } | null, address = false): Promise<PlaceCandidate[]> {
  if (searchSource) return searchSource(query, near, address);
  const counted = countCall("google.textSearchPro");
  const res = await fetch("https://places.googleapis.com/v1/places:searchText", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Goog-Api-Key": KEY(),
      "X-Goog-FieldMask": FIELDS.split(",")
        .map((f) => `places.${f}`)
        .join(","),
    },
    body: JSON.stringify({
      textQuery: query,
      pageSize: 6,
      languageCode: "en",
      ...(near ? { locationBias: { circle: { center: { latitude: near.lat, longitude: near.lng }, radius: 2000 } } } : {}),
    }),
  });
  await counted;
  if (!res.ok) {
    throw new Error(`Places search failed: ${res.status} ${await res.text()}`);
  }
  const data = (await res.json()) as { places?: RawPlace[] };
  return (data.places ?? []).map(toCandidate);
}

/**
 * The places around a spot, closest first: "Around you" in the save sheet (Sarp, 2026-10-26: "I'm at
 * this place, how do I save it?"). Nearby Search Pro, the same fields as a search. Only kinds of
 * place people go to: unfiltered, a Barcelona block was offices and hair salons (2026-10-26).
 */
const GO_TYPES = [
  "restaurant", "cafe", "coffee_shop", "bakery", "ice_cream_shop", "bar", "wine_bar", "pub", "night_club",
  "museum", "art_gallery", "performing_arts_theater", "movie_theater", "concert_hall", "tourist_attraction",
  "park", "market", "book_store", "clothing_store", "gift_shop", "winery", "spa",
];
export async function nearbyPlaces(at: { lat: number; lng: number }, radius = 150): Promise<PlaceCandidate[]> {
  const counted = countCall("google.nearbyPro");
  const res = await fetch("https://places.googleapis.com/v1/places:searchNearby", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Goog-Api-Key": KEY(),
      "X-Goog-FieldMask": FIELDS.split(",")
        .map((f) => `places.${f}`)
        .join(","),
    },
    body: JSON.stringify({
      maxResultCount: 10,
      rankPreference: "DISTANCE",
      includedTypes: GO_TYPES,
      languageCode: "en",
      locationRestriction: { circle: { center: { latitude: at.lat, longitude: at.lng }, radius } },
    }),
  });
  await counted;
  if (!res.ok) throw new Error(`Nearby search failed: ${res.status} ${await res.text()}`);
  const data = (await res.json()) as { places?: RawPlace[] };
  return (data.places ?? []).map(toCandidate);
}

/** `price`: also ask for the price level (Enterprise tier). Only on save. */
export async function getPlace(placeId: string, opts: { price?: boolean } = {}): Promise<PlaceCandidate> {
  const [res] = await Promise.all([
    fetch(`https://places.googleapis.com/v1/places/${encodeURIComponent(placeId)}?languageCode=en`, {
      headers: { "X-Goog-Api-Key": KEY(), "X-Goog-FieldMask": opts.price ? `${FIELDS},${PRICE_FIELD},${WEBSITE_FIELD}` : FIELDS },
    }),
    countCall(opts.price ? "google.detailsEnterprise" : "google.detailsPro"),
  ]);
  if (!res.ok) {
    throw new Error(`Place details failed: ${res.status} ${await res.text()}`);
  }
  return toCandidate((await res.json()) as RawPlace);
}


/**
 * The price level of the place named `name` at `at`, for the iOS app (MapKit
 * has no price). One Text Search around the pin; only a result within 150 m
 * counts, so a namesake across town never lends its price.
 */
export async function findPriceLevel(name: string, at: { lat: number; lng: number }): Promise<number | null> {
  const counted = countCall("google.textSearchEnterprise");
  const res = await fetch("https://places.googleapis.com/v1/places:searchText", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Goog-Api-Key": KEY(),
      "X-Goog-FieldMask": `places.location,places.${PRICE_FIELD}`,
    },
    body: JSON.stringify({
      textQuery: name,
      pageSize: 3,
      locationBias: { circle: { center: { latitude: at.lat, longitude: at.lng }, radius: 300 } },
    }),
  });
  await counted;
  if (!res.ok) throw new Error(`Price search failed: ${res.status} ${await res.text()}`);
  const data = (await res.json()) as { places?: RawPlace[] };
  const near = (data.places ?? []).find((p) => p.location && metersBetween(at, p.location) <= 150);
  return toPriceLevel(near?.priceLevel);
}

function metersBetween(a: { lat: number; lng: number }, b: { latitude: number; longitude: number }) {
  const r = (d: number) => (d * Math.PI) / 180;
  const h =
    Math.sin(r(b.latitude - a.lat) / 2) ** 2 +
    Math.cos(r(a.lat)) * Math.cos(r(b.latitude)) * Math.sin(r(b.longitude - a.lng) / 2) ** 2;
  return 12_742_000 * Math.asin(Math.sqrt(h));
}

/**
 * Turn an Instagram location tag into place candidates.
 *
 * The tag alone often isn't enough: "Boreal" is tagged, but Google knows it as
 * "Restaurant Boreal". So several cheap queries run together and the results
 * are merged, with names that actually contain the tag ranked first:
 *   1. the tag as written
 *   2. the account's display name, when it overlaps with the tag
 *      (a venue's own account is usually named exactly like its Google entry)
 *   3. the tag + a category word found in the caption or hashtags
 *      ("restaurant", "bar", "bakery", …)
 *   4. the tag + a city named in the hashtags (#helsinki)
 * No LLM, no extra scrape: a handful of text searches Google already gives us.
 */
export async function resolveTag(input: {
  tag: string;
  ownerFullName?: string | null;
  ownerUsername?: string | null;
  coauthors?: string[];
  caption?: string | null;
  hashtags?: string[];
  cityHints?: string[];
  /** More queries to merge in (e.g. TikTok gives the tagged place's city). */
  extraQueries?: string[];
}): Promise<PlaceCandidate[]> {
  const tag = input.tag.trim();
  const tagWords = words(tag);
  const queries = new Set<string>([tag]);

  const full = input.ownerFullName?.trim();
  if (full && full.toLowerCase() !== tag.toLowerCase() && overlaps(words(full), tagWords)) {
    queries.add(full);
  }

  // The handle too: "restaurangvra" says restaurant when nothing else does.
  const text = `${input.caption ?? ""} ${(input.hashtags ?? []).join(" ")} ${full ?? ""} ${input.ownerUsername ?? ""}`.toLowerCase();
  const kind = CATEGORY_WORDS.find((w) => text.includes(w));
  if (kind && !tag.toLowerCase().includes(kind)) queries.add(`${tag} ${kind}`);

  const city = (input.hashtags ?? [])
    .map((h) => h.toLowerCase())
    .find((h) => (input.cityHints ?? []).map((c) => c.toLowerCase().replace(/\s+/g, "")).includes(h));
  if (city) queries.add(`${tag} ${city}`);
  for (const q of input.extraQueries ?? []) if (q.trim()) queries.add(q.trim());
  // A city in a handle says where the tag is: "Criollo" from @criollo_oax, "JAJA" from @jaja.berlin (2026-10-16).
  const where = postCity({ ownerUsername: input.ownerUsername ?? null, coauthors: input.coauthors ?? [], town: null, hashtags: input.hashtags });
  if (where) queries.add(`${tag} ${where}`);

  const results = await Promise.all(
    [...queries].map((q) => searchPlaces(q).catch(() => [] as PlaceCandidate[])),
  );

  const seen = new Set<string>();
  const merged: PlaceCandidate[] = [];
  for (const list of results) {
    for (const c of list) {
      if (seen.has(c.placeId)) continue;
      seen.add(c.placeId);
      merged.push(c);
    }
  }
  // Names that contain the tag first, then everything else in Google's order.
  const score = (c: PlaceCandidate) => {
    const n = c.name.toLowerCase();
    if (n === tag.toLowerCase()) return 0;
    if (n.includes(tag.toLowerCase())) return 1;
    if (overlaps(words(c.name), tagWords)) return 2;
    return 3;
  };
  // A result in a town named like the tag matched the town, not the venue ("VRÅ" → Vrå, Denmark).
  const venues = merged.filter((c) => isVenue(c, tag) && fold(c.city ?? "") !== fold(tag)).sort((a, b) => score(a) - score(b));
  // Something in the handle's city: only those. Nothing there: a blog can tag a place elsewhere, keep all.
  const near = where ? await locate(where) : null;
  const local = venues.filter((c) => near && isNear(c, near));
  return local.length ? local : venues;
}

/**
 * No location tag: fall back to the account that posted. A venue's own account
 * is named like the venue ("Les Œillets", @lesoeillets.paris) — a blogger's is
 * not, so these are suggestions to tap, never to auto-save.
 */
export async function resolveAccount(input: {
  ownerFullName?: string | null;
  ownerUsername?: string | null;
  /** The post is tagged with a town, not a place: search the account there. */
  town?: string | null;
  /** The post is tagged with a street: search around it, drop what's far. */
  near?: { lat: number; lng: number } | null;
}): Promise<PlaceCandidate[]> {
  input = { ...input, ownerUsername: bareHandle(input.ownerUsername) };
  const queries = new Set<string>();
  const full = plain(input.ownerFullName ?? "").trim();
  if (full && full.length > 2) queries.add(full);
  const handle = input.ownerUsername?.replace(/[._-]+/g, " ").trim();
  if (handle && handle.length > 2) queries.add(handle);
  const split = handleWithCity(input.ownerUsername);
  if (split) queries.add(split);
  const kindSplit = handleWithKind(input.ownerUsername);
  if (kindSplit) queries.add(kindSplit);
  if (input.town) for (const q of [...queries]) if (q !== split) queries.add(`${q} ${input.town}`);
  if (queries.size === 0) return [];
  // A city glued to the handle pins the search there ("batasthlm": Bata the shoe shop in Spain is not it).
  const handleCity = cityOfHandle(input.ownerUsername);
  const near = input.near ?? (handleCity ? await locate(handleCity) : null);

  const results = await Promise.all(
    [...queries].map((q) => searchPlaces(q, near).catch(() => [] as PlaceCandidate[])),
  );
  const seen = new Set<string>();
  const merged: PlaceCandidate[] = [];
  for (const list of results) {
    for (const c of list) {
      if (!seen.has(c.placeId)) {
        seen.add(c.placeId);
        merged.push(c);
      }
    }
  }
  // Only places that share a real word with the account: "jecca" must not suggest "JEC Arquitectura".
  // A handle glues the words together ("richterholtermann"): a long name word inside it counts too.
  // The handle's city is where, not who: "Stockholm University" doesn't match @batasthlm.
  const cityWords = words(handleCity ?? "");
  // "restaurangvra" names "vra"; the "restaurang" part names nothing.
  const nameWords = [...words(full ?? ""), ...words(input.ownerUsername ?? ""), ...words(split ?? ""), ...words(kindSplit ?? "")].filter(
    (w) => !cityWords.includes(w) && !CATEGORY_WORDS.includes(w),
  );
  const glued = (input.ownerUsername ?? "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
  // The city glued to the handle ("batasthlm" → Stockholm) and a name exactly the account's rank first:
  // the untagged Bata post put a Barcelona uniform shop ahead of BATA (2026-10-14).
  // The handle without its city counts too: @elenamontreal is "Elena", not "Pizzéria Elena" (2026-10-16).
  const exact = new Set([full, input.ownerUsername, splitHandleCity(input.ownerUsername)?.name].filter(Boolean).map((n) => letters(n!)));
  const rank = (c: PlaceCandidate) =>
    (handleCity && fold(c.city ?? "") === fold(handleCity) ? 0 : 3) +
    (exact.has(letters(c.name)) ? 0 : leadsWithHandle(c.name, input.ownerUsername) ? 1 : 2);
  return merged
    .filter(
      (c) =>
        isVenue(c) &&
        isNear(c, near) &&
        (overlaps(words(c.name), nameWords) || words(c.name).some((w) => w.length >= 4 && glued.includes(w))),
    )
    .map((c, i) => ({ c, i }))
    .sort((a, b) => rank(a.c) - rank(b.c) || a.i - b.i)
    .map(({ c }) => c);
}

/**
 * The name's first words, glued, are a piece of the handle: "La Joya del Vino" for @lajoya_cantina_madrid
 * ranks above "Joya Oriental", which only shares "joya" (2026-11-30). Two words at least: "Mantis Software"
 * is not @mantisbcn's. Same rule as `leadsWithHandle` in PlaceSearch.swift.
 */
function leadsWithHandle(name: string, username: string | null | undefined) {
  if (!username) return false;
  const parts = new Set(
    [...username.split(/[._-]+/).map(letters), letters(username), letters(splitHandleCity(username)?.name ?? "")].filter((p) => p.length >= 4),
  );
  const tokens = fold(name).split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  for (let k = 2; k <= Math.min(4, tokens.length); k++) if (parts.has(tokens.slice(0, k).join(""))) return true;
  return false;
}

function letters(s: string) {
  return fold(s).replace(/[^\p{L}\p{N}]+/gu, "");
}

/** For comparing names: case, accents and maths letters away. "VRÅ" = "vra" (@restaurangvra), 𝐁𝐀𝐓𝐀 = bata. */
function fold(s: string) {
  return plain(s).normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase();
}

// Small capitals have no plain form in Unicode's own mapping: "ᴍᴀɴᴛɪꜱ" (@mantisbcn, 2026-11-08) stayed unreadable.
const SMALL_CAPS = "ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏᴘǫʀꜱᴛᴜᴠᴡʏᴢ";
const SMALL_CAPS_PLAIN = "abcdefghijklmnopqrstuvwyz";
/** A display name in small capitals as plain letters, to search with. Same rule in PlaceSearch.swift. */
export function plain(s: string) {
  return [...s].map((ch) => { const i = SMALL_CAPS.indexOf(ch); return i >= 0 ? SMALL_CAPS_PLAIN[i] : ch; }).join("");
}

/**
 * A handle less the web address it ends in: "mariadelrio.es" → "mariadelrio". The ".es" kept María Del Río's
 * handle from matching her name and hid that the account is the restaurant (2026-11-08). Same rule in PlaceSearch.swift.
 */
export function bareHandle<T extends string | null | undefined>(username: T): T {
  return (username?.replace(/\.(com|net|org|es|cat|eus|gal|it|fr|de|at|ch|se|dk|no|fi|is|pt|nl|be|gr|eu|co|uk|co\.uk|bar|cafe|wine|restaurant)$/i, "") ?? username) as T;
}

/**
 * The tag's own place: what Apple or Google returns for a tag carries the tag's name and not much else. A lone
 * result is saved without a tap only then: "Bar Sagarra" found only "Apa Del Col Nal Mixto José María De Sagarra
 * De Bar" and would have saved it (2026-11-08). At most two words more than the tag ("Bar Restaurante La Janethe").
 * Same rule in PlaceSearch.swift.
 */
export function namesTag(c: { name: string }, tag: string): boolean {
  const t = new Set(words(tag)), n = words(c.name);
  if (letters(c.name) === letters(tag)) return true;
  const shared = n.filter((w) => t.has(w) && !CATEGORY_WORDS.includes(w));
  return shared.length > 0 && n.filter((w) => !t.has(w)).length <= 2;
}

/**
 * A profile is one venue: keep the candidates named like the account, and of its kind
 * when the account says ("Restaurant", "Art Gallery" ↔ restaurant, art_gallery). Drops
 * the Bata shoe shop for BATA the tavern, Vraa Slotshotel for VRÅ. Same rule in AddPlaceView.swift.
 */
export function profileMatches(cs: PlaceCandidate[], p: { fullName: string | null; username: string | null; category: string | null }) {
  const names = [...words(p.fullName ?? ""), ...words(p.username ?? "")];
  const glued = letters(p.username ?? "");
  const named = cs.filter((c) => overlaps(words(c.name), names) || words(c.name).some((w) => w.length >= 3 && glued.includes(w)));
  const kind = words(p.category ?? "");
  const sameKind = named.filter((c) => kind.length > 0 && kind.every((w) => (c.primaryType ?? "").includes(w)));
  return sameKind.length ? sameKind : named;
}

const AREAS = new Set(AREA_NAMES.map(fold));
const REGION_NAMES = (() => {
  const names = new Set(["usa", "uk", "uae", "england", "scotland", "italia", "españa", "deutschland", "sverige", "danmark", "türkiye"]);
  // Instagram tags US, Canadian and Australian towns "Los Angeles, California" (luxury_listings, 2026-10-17).
  for (const n of ["alabama", "alaska", "arizona", "arkansas", "california", "colorado", "connecticut", "delaware", "florida", "georgia", "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky", "louisiana", "maine", "maryland", "massachusetts", "michigan", "minnesota", "mississippi", "missouri", "montana", "nebraska", "nevada", "new hampshire", "new jersey", "new mexico", "new york", "north carolina", "north dakota", "ohio", "oklahoma", "oregon", "pennsylvania", "rhode island", "south carolina", "south dakota", "tennessee", "texas", "utah", "vermont", "virginia", "washington", "west virginia", "wisconsin", "wyoming", "district of columbia", "ontario", "quebec", "québec", "british columbia", "alberta", "nova scotia", "new south wales", "victoria", "queensland", "western australia", "south australia", "tasmania"]) names.add(n);
  const display = new Intl.DisplayNames(["en"], { type: "region" });
  for (let a = 65; a <= 90; a++) for (let b = 65; b <= 90; b++) {
    const code = String.fromCharCode(a, b);
    const name = display.of(code);
    if (name && name !== code) names.add(name.toLowerCase());
  }
  return names;
})();

/**
 * A location tag that names a town, not a place: "Ostuni, Puglia, Italy", "Paris, France".
 * Three or more parts, two ending in a country or a travel area ("Begur, Costa Brava": Bar la Janethe,
 * 2026-11-01), or a known city alone ("Athens": Seychelles, not the islands, 2026-10-19). Returns the town; null for a place tag
 * ("Bar Brutal", "Septime, Paris" keeps its name). Same rule in PlaceSearch.swift.
 */
export function areaOfTag(tag: string | null | undefined): string | null {
  const parts = (tag ?? "").split(",").map((p) => p.trim()).filter(Boolean);
  if (parts.length >= 3 || (parts.length === 2 && (REGION_NAMES.has(parts[1].toLowerCase()) || AREAS.has(fold(parts[1]))))) return parts[0];
  if (parts.length === 1 && KNOWN_CITIES.has(fold(parts[0]))) return parts[0];
  // A neighbourhood: "Barri de Sants" found Sants station and another tavern for Bitxo Taverna (2026-11-08).
  if (parts.length && NEIGHBOURHOOD.test(parts[0])) return parts[0];
  return null;
}
const NEIGHBOURHOOD = /^(barri|barrio|bairro|quartier|quartiere|rione|kiez|distrito|districte)\s+\p{L}/iu;

// Cities restaurants put in their handle: "barabbacph", "joe_nyc", "cafe.sthlm", "criollo_oax".
// The cities a Monocle reader travels to (Sarp, 2026-10-16). Same lists in PlaceSearch.swift.
// GLUED: also found stuck to the end of the name ("barabbacph"): full names and codes that end no ordinary word.
const HANDLE_CITIES_GLUED: Record<string, string> = {
  oslo: "Oslo", osl: "Oslo",
  copenhagen: "Copenhagen", cph: "Copenhagen", kbh: "Copenhagen", kobenhavn: "Copenhagen",
  stockholm: "Stockholm", sthlm: "Stockholm", gothenburg: "Gothenburg", goteborg: "Gothenburg", gbg: "Gothenburg", malmo: "Malmö",
  helsinki: "Helsinki", hki: "Helsinki", reykjavik: "Reykjavík",
  london: "London", ldn: "London", dublin: "Dublin", edinburgh: "Edinburgh",
  paris: "Paris", lyon: "Lyon", marseille: "Marseille", bordeaux: "Bordeaux",
  amsterdam: "Amsterdam", brussels: "Brussels", bruxelles: "Brussels", antwerp: "Antwerp",
  berlin: "Berlin", hamburg: "Hamburg", munich: "Munich", munchen: "Munich", vienna: "Vienna", wien: "Vienna",
  zurich: "Zürich", zuerich: "Zürich", geneva: "Geneva", prague: "Prague", praha: "Prague", budapest: "Budapest",
  copenhague: "Copenhagen", bxl: "Brussels", warsaw: "Warsaw", krakow: "Kraków",
  barcelona: "Barcelona", bcn: "Barcelona", madrid: "Madrid", sevilla: "Seville", seville: "Seville", valencia: "Valencia",
  donostia: "San Sebastián", sansebastian: "San Sebastián", mallorca: "Mallorca", ibiza: "Ibiza",
  lisbon: "Lisbon", lisboa: "Lisbon", porto: "Porto",
  milano: "Milan", milan: "Milan", roma: "Rome", rome: "Rome", napoli: "Naples", firenze: "Florence", florence: "Florence",
  venezia: "Venice", venice: "Venice", torino: "Turin", bologna: "Bologna",
  athens: "Athens", athina: "Athens", istanbul: "Istanbul", tbilisi: "Tbilisi", beirut: "Beirut", telaviv: "Tel Aviv",
  marrakech: "Marrakech", marrakesh: "Marrakech", capetown: "Cape Town", dubai: "Dubai",
  tokyo: "Tokyo", kyoto: "Kyoto", osaka: "Osaka", seoul: "Seoul", taipei: "Taipei", hongkong: "Hong Kong",
  singapore: "Singapore", bangkok: "Bangkok", bkk: "Bangkok", melbourne: "Melbourne", sydney: "Sydney",
  nyc: "New York", newyork: "New York", newyorkcity: "New York", brooklyn: "Brooklyn", losangeles: "Los Angeles", sanfrancisco: "San Francisco", chicago: "Chicago",
  miami: "Miami", portland: "Portland", toronto: "Toronto", montreal: "Montréal", vancouver: "Vancouver",
  cdmx: "Mexico City", mexicocity: "Mexico City", neworleans: "New Orleans", austin: "Austin", oaxaca: "Oaxaca", oax: "Oaxaca", buenosaires: "Buenos Aires", saopaulo: "São Paulo", lima: "Lima",
  bogota: "Bogotá", medellin: "Medellín", havana: "Havana",
};
// LAST: short codes, counted only as the handle's last part of their own ("cafe_lx", not "felix").
const HANDLE_CITIES_LAST: Record<string, string> = {
  lx: "Lisbon", lis: "Lisbon", par: "Paris", ber: "Berlin", ams: "Amsterdam", mil: "Milan", mi: "Milan", rom: "Rome",
  ath: "Athens", ist: "Istanbul", tyo: "Tokyo", zrh: "Zürich", vie: "Vienna", muc: "Munich", prg: "Prague", 
  edi: "Edinburgh", dub: "Dublin", tlv: "Tel Aviv", hk: "Hong Kong", sg: "Singapore", syd: "Sydney", mel: "Melbourne",
  la: "Los Angeles", ny: "New York", nola: "New Orleans", sf: "San Francisco", mtl: "Montréal", atx: "Austin", bsas: "Buenos Aires", cpt: "Cape Town",
};
/** Every city a handle can name, for telling a city word from a name word. */
/** The handle lists' cities by full name, for a tag that is only a city ("Athens"). */
const KNOWN_CITIES = new Set([...Object.values(HANDLE_CITIES_GLUED), ...Object.values(HANDLE_CITIES_LAST)].map(fold));
const HANDLE_CITY_NAMES = new Set([...Object.values(HANDLE_CITIES_GLUED), ...Object.values(HANDLE_CITIES_LAST)].flatMap((c) => fold(c).split(/\s+/)));

/** "restaurangvra" → "restaurang vra", "barbrutal" → "bar brutal": a category word glued on. Same rule in PlaceSearch.swift. */
export function handleWithKind(username: string | null | undefined): string | null {
  const h = (bareHandle(username) ?? "").toLowerCase().replace(/[._-]+/g, "");
  for (const w of [...CATEGORY_WORDS].filter((w) => /^[a-z]+$/.test(w)).sort((a, b) => b.length - a.length)) {
    if (h.length >= w.length + 3 && h.startsWith(w)) return `${w} ${h.slice(w.length)}`;
    if (h.length >= w.length + 3 && h.endsWith(w)) return `${h.slice(0, -w.length)} ${w}`;
  }
  return null;
}

/** "barabbacph" → "barabba Copenhagen"; null when the handle carries no city. */
export function handleWithCity(username: string | null | undefined): string | null {
  const s = splitHandleCity(username);
  return s ? [s.name, s.city].filter(Boolean).join(" ") : null;
}

/** "strakers_nyc" → "New York"; null when the handle carries no city. */
export function cityOfHandle(username: string | null | undefined): string | null {
  return splitHandleCity(username)?.city ?? null;
}

function splitHandleCity(username: string | null | undefined): { name: string; city: string } | null {
  const parts = (bareHandle(username) ?? "").toLowerCase().split(/[._-]+/).filter(Boolean);
  const last = parts.length > 1 ? HANDLE_CITIES_LAST[parts[parts.length - 1]] : undefined;
  if (last) return { name: parts.slice(0, -1).join(" "), city: last };
  for (let i = parts.length - 1; i >= 0; i--) {
    const p = parts[i];
    const city = HANDLE_CITIES_GLUED[p];
    if (city && i > 0) return { name: [...parts.slice(0, i), ...parts.slice(i + 1)].join(" "), city };
    for (const [code, city] of Object.entries(HANDLE_CITIES_GLUED)) {
      if (p.length >= code.length + 3 && p.endsWith(code)) {
        return { name: [...parts.slice(0, i), p.slice(0, -code.length), ...parts.slice(i + 1)].join(" "), city };
      }
    }
  }
  return null;
}

/**
 * No tag: look for the place in the caption the way people write it —
 * "dinner at Cal Pep in Barcelona", "brunch @ Burro Cafe". A run of
 * capitalised words after at/@/en/à/på/bei or "check out / head to / visit / stop by" ("check out Bisou.",
 * 2026-11-01), plus the city after "in" when there is one; never across a line break. Plain pattern matching; suggestions only, never auto-saved.
 */
export function captionPlaceQuery(caption: string | null | undefined): string | null {
  if (!caption) return null;
  // A full stop ends the name ("check out Bisou. Each drink…"); one inside a word stays.
  const cap = String.raw`[\p{Lu}\d](?:[\p{L}\d'’&-]|\.(?=[\p{L}\d]))*`;
  const re = new RegExp(String.raw`(?:^|\s)(?:at|@|en|à|på|bei|[Cc]heck out|[Hh]ead to|[Vv]isit|[Ss]top by)[ \t]+(${cap}(?:[ \t]+(?:de|del|la|le|du|of|the|&|${cap}))*)(?:[ \t]+in[ \t]+(${cap}(?:[ \t]+${cap})*))?`, "u");
  const m = caption.match(re);
  if (!m) return null;
  const place = m[1].replace(/[.,!]+$/, "").trim();
  if (place.length < 3 || /^(the|my|our|this)$/i.test(place)) return null;
  return m[2] ? `${place} ${m[2].replace(/[.,!]+$/, "")}` : place;
}

/**
 * A location tag that names a street, not a place: "Vattugatan", "Hornsgatan, Södermalm",
 * "Carrer de Girona 145". It says where to look, never what: searched as the venue, it
 * offered the street itself (Mert, 2026-10-14). Returns the street; null for a venue tag.
 * Same rule in PlaceSearch.swift.
 */
export function streetOfTag(tag: string | null | undefined): string | null {
  const first = (tag ?? "").split(",")[0].trim();
  if (!first) return null;
  const ws = first.toLowerCase().split(/\s+/);
  const last = ws[ws.length - 1].replace(/\.$/, "");
  if (ws.some((w) => STREET_ENDINGS.some((e) => w.length > e.length + 2 && w.endsWith(e)))) return first;
  if (ws.length > 1 && STREET_WORDS.includes(last)) return first;
  if (ws.length > 1 && STREET_PREFIXES.includes(ws[0])) return first;
  if (ws.length > 2 && STREET_PREFIXES_JOINED.includes(ws[0]) && /^(de|du|des|del|della|dei|degli|delle|di|d['’].*)$/.test(ws[1])) return first;
  return null;
}
// Glued onto the name: Hornsgatan, Kungsvägen, Nørregade, Torstraße.
const STREET_ENDINGS = ["gatan", "vägen", "gränd", "gade", "straße", "strasse", "straat", "gasse", "caddesi", "sokak", "sokağı"];
// A word of its own at the end: "Oxford Street", "Main St".
const STREET_WORDS = ["street", "st", "road", "rd", "avenue", "ave", "boulevard", "blvd", "lane", "caddesi", "sokak", "sokağı", "cd", "sk"];
// …or at the start: "Carrer de Girona", "Calle Mayor". Not "via" or "rue" alone: too many venues are called that.
const STREET_PREFIXES = ["carrer", "calle", "avenida", "avinguda", "rua", "passeig", "paseo"];
// French and Italian ones only with the "de / du / della" that joins the name: "Rue du Parc-Royal" (Causeries,
// 2026-11-01) is a street, "Rue Blanche" may be a bar.
const STREET_PREFIXES_JOINED = ["rue", "avenue", "boulevard", "bd", "quai", "place", "allée", "impasse", "chemin", "via", "viale", "piazza", "piazzale", "corso", "largo", "vicolo"];

/** "…Saturday 12:00-16:00 Vattugatan 13, Stockholm" → "Vattugatan 13, Stockholm". Same rule in PlaceSearch.swift. */
export function addressIn(text: string | null): string | null {
  if (!text) return null;
  const re = /(\p{L}[\p{L}'’.-]*(?:\s+\p{L}[\p{L}'’.-]*){0,3})\s+(\d{1,4}[a-zA-Z]?)(?:\s*,\s*(\p{L}[\p{L}'’ -]{1,30}\p{L}))?/gu;
  for (const m of text.matchAll(re)) {
    // Trailing words of the run first: "Saturday Vattugatan" → "Vattugatan".
    const words = m[1].split(/\s+/);
    for (let i = 0; i < words.length; i++) {
      const street = words.slice(i).join(" ");
      if (streetOfTag(street)) return [`${street} ${m[2]}`, m[3]?.trim()].filter(Boolean).join(", ");
    }
  }
  return null;
}

/**
 * A 📍 line's text when it is only an address: a street first (after a "Dirección:" label), with a house number.
 * "Carrer de Riudarenes, 7, Ciutat Vella, 08002 Barcelona" is; "gat Rue Lesbroussart 67" names the place first.
 * Same rule as `addressOnly` in PlaceSearch.swift.
 */
export function addressOnly(line: string | null): string | null {
  if (!line) return null;
  const rest = line.replace(/^(?:dirección|direccion|address|adress|adresse|adreça|indirizzo)\s*:\s*/i, "");
  return streetOfTag(rest) && /\d/.test(rest) ? rest : null;
}

/**
 * A caption line that names the place and gives its address: "The Blue Moon, 55 Rue de la Roquette, 75011 Paris"
 * (a reel tagged only with the street, 2026-11-11). Said as plainly as a 📍 line, so trusted like one; the result
 * has to carry the name's words, or the address itself would answer. → { name, query }. Same rule in PlaceSearch.swift.
 */
export function namedAddressQuery(caption: string | null | undefined): { name: string; query: string } | null {
  for (const line of (caption ?? "").split("\n")) {
    const parts = line.split(",").map((p) => p.trim()).filter(Boolean);
    if (parts.length < 2) continue;
    const [name, address] = parts;
    const nameWordCount = name.split(/\s+/).length;
    if (nameWordCount > 5 || !/^[\p{Lu}\d]/u.test(name) || /[#@]/.test(name) || streetOfTag(name)) continue;
    // A house number, before the street ("55 Rue de la Roquette") or after it ("Carrer de Girona 145").
    if (!/\d/.test(address)) continue;
    const street = address.replace(/^\d{1,4}[a-zA-Z]?\s+/, "").replace(/\s+\d{1,4}[a-zA-Z]?$/, "");
    if (!streetOfTag(street)) continue;
    return { name, query: parts.join(", ").slice(0, 120) };
  }
  return null;
}

/**
 * The line a caption pins the place on: "📍 Prodigi" and, on the next line, its address.
 * Food accounts write it this way more than any other, and it beats the account that
 * posted (often a blog, not the venue). → "Prodigi Carrer de Girona, 145, Barcelona".
 * Same rule in PlaceSearch.swift.
 */
export function pinnedPlaceQuery(caption: string | null | undefined): string | null {
  const lines = (caption ?? "").split("\n").map((l) => l.trim());
  // "Address:", and "Address of the bar:" (Side Quest Department, 2026-10-14).
  const lead = /^(?:📍|📌|(?:location|address|adress|adresse|dirección)(?:\s+of\s+the\s+\p{L}+)?\s*:)\uFE0F?/iu;
  // "📍@gatbxl Rue Lesbroussart 67": the account stands for the venue's name, its city split off ("gat") (2026-11-17).
  const clean = (l: string) =>
    l.replace(lead, "").replace(/@([\p{L}\d._]+)/gu, (_, h: string) => ` ${splitHandleCity(h)?.name ?? h.replace(/[._]+/g, " ")} `)
      .replace(/[@#]/g, " ").replace(/\s+/g, " ").trim();
  // "📌 Save it for your next walk" asks something of the reader; it names no place (amsterdamworld, 2026-11-01).
  const i = lines.findIndex((l) => lead.test(l) && !ASKS_READER.test(clean(l)));
  if (i < 0) return null;
  let q = clean(lines[i]);
  const below = lines[i + 1] ?? "";
  const next = clean(below);
  // The address on the line below: has a number or a comma, and isn't hashtags.
  if (next && !below.startsWith("#") && !lead.test(below) && (/\d/.test(next) || next.includes(",") || q.length < 3)) {
    q = `${q} ${next}`.trim();
  }
  return q.length >= 3 ? q.slice(0, 120) : null;
}

const ASKS_READER = /^(save|follow|tag|share|send|comment|like|turn on|dm|book|link in)\b/i;

/**
 * A collab headline: "BROTH BOY x VRÅ", "Noma × Ark". Usually one venue hosting the
 * other, so both are searched. Only the caption's first line counts.
 * Same rule in PlaceSearch.swift.
 */
export function collabNames(caption: string | null | undefined): string[] {
  const first = (caption ?? "").split("\n")[0].replace(/[^\p{L}\p{N}\s×&'’.-]/gu, " ");
  const parts = first.split(/\s+[x×]\s+/i);
  if (parts.length !== 2) return [];
  // The capitalised names touching the x, three words at most: "Pop-up: BROTH BOY x VRÅ ramen night".
  const name = (ws: string[]) => {
    const run: string[] = [];
    for (const w of ws) {
      if (!/^\p{Lu}/u.test(w) || run.length === 3) break;
      run.push(w);
    }
    return run.join(" ");
  };
  const left = name(parts[0].trim().split(/\s+/).reverse()).split(" ").reverse().join(" ");
  const right = name(parts[1].trim().split(/\s+/));
  return [left, right].filter((p) => p.length >= 3);
}

// What a search returns that isn't somewhere to go: streets, areas, addresses.
const NOT_VENUE = /^(route|street_address|street_number|premise|subpremise|locality|sublocality.*|neighborhood|administrative_area.*|country|postal_code|plus_code|political|geocode|intersection)$/;
// Real places, but almost never what a post means: kept only when the name was asked for.
const TRANSIT = /^(transit_station|train_station|subway_station|bus_station|bus_stop|light_rail_station|parking|parking_lot|airport|international_airport|ferry_terminal)$/;
// …and the ones that come back untyped, known by their name ("Ferry de Barcelona"). Same list in PlaceSearch.swift.
const TRANSIT_NAME = /(^|[^\p{L}])(airport|aeropuerto|aeroport|aéroport|aeroporto|flughafen|lufthavn|flygplats|lentoasema|havalimanı|ferry|ferries|ferri|terminal|estación|estació|gare|bahnhof|station)([^\p{L}]|$)/iu;

/** Somewhere to go, not a street or a station ("vR" offered Stockholm Central). `asked`: the words searched. */
export function isVenue(c: PlaceCandidate, asked?: string): boolean {
  const t = c.primaryType ?? "";
  if (NOT_VENUE.test(t)) return false;
  // A town or a street comes back untyped: named like its town ("Vrå"), or like a street ("Vattugatan").
  if (!t && ((c.city && c.name.toLowerCase() === c.city.toLowerCase()) || streetOfTag(c.name))) return false;
  // Searched "VRÅ", got Vrå the Danish town, its station and its school: a result in a town named like the search.
  if (asked && c.city && fold(c.city) === fold(asked.trim())) return false;
  // The name has to be asked for, not the city it's in: "Barcelona-El Prat Airport" for an account in Barcelona (Arraval, 2026-10-16).
  if (TRANSIT.test(t) || TRANSIT_NAME.test(c.name)) return !!asked && overlaps(nameWords(c.name, c), nameWords(asked, c));
  return true;
}

/** A name's words that say who, not where: no city a handle can name, nor the result's own town or region. */
function nameWords(s: string, c?: PlaceCandidate) {
  const where = new Set([...words(c?.city ?? ""), ...words(c?.region ?? "")]);
  return words(s).filter((w) => !HANDLE_CITY_NAMES.has(w) && !where.has(w));
}

/**
 * Where a post is, when it says: a city in a co-author's or the poster's handle ("strakers_nyc",
 * "selma__paris"), else a town tag, else a hashtag naming a city (#tokyo: 楽園 is in Tokyo, not Fukuoka).
 */
export function postCity(input: { ownerUsername: string | null; coauthors: string[]; town: string | null; hashtags?: string[] }): string | null {
  for (const u of [...input.coauthors, input.ownerUsername]) {
    const city = cityOfHandle(u);
    if (city) return city;
  }
  if (input.town) return input.town;
  // #tokyo, or a city at the start of a longer tag: #BerlinGuide, #VisitBerlin's sibling #BerlinSpots (gatrooms, 2026-10-16).
  for (const h of input.hashtags ?? []) {
    const key = fold(h).replace(/[^a-z]/g, "");
    const city = HANDLE_CITIES_GLUED[key] ?? Object.entries(HANDLE_CITIES_GLUED).find(([k]) => k.length >= 5 && key.startsWith(k))?.[1];
    if (city) return city;
  }
  return null;
}

/** Within 30 km of a street tag's pin, or anywhere without one ("Bata, Ragusa" for a Stockholm post). */
export function isNear(c: { lat: number; lng: number }, near: { lat: number; lng: number } | null | undefined) {
  return !near || metersBetween(near, { latitude: c.lat, longitude: c.lng }) <= 30_000;
}

/** Where a street tag is: the first result's pin. */
export async function locate(query: string): Promise<{ lat: number; lng: number } | null> {
  for (const q of [query, streetOfTag(query)]) {
    if (!q) continue;
    const [first] = await searchPlaces(q, null, true).catch(() => [] as PlaceCandidate[]);
    if (first) return { lat: first.lat, lng: first.lng };
  }
  return null;
}

/**
 * Untagged, or tagged with a street or a town: the venue has to be read off the post.
 * Clues in order of trust: the caption's 📍 line, "at X in Y", a collab headline and its
 * co-authors, then the posting account (often a blog, never the venue for sure). All
 * searched near the street when there is one; streets, areas and far-off namesakes dropped.
 * `pinned`: the 📍 line answered, or the poster's own place (`isOwnPlace`), once and nobody else named —
 * trusted like a tag. Same order in AddPlaceView.swift.
 */
export async function resolveUntagged(input: {
  caption: string | null;
  ownerFullName: string | null;
  ownerUsername: string | null;
  coauthors: string[];
  town: string | null;
  near: { lat: number; lng: number } | null;
  /** A tag that found nothing by itself ("VRÅ"): what carries its words ranks first. */
  hint?: string | null;
  hashtags?: string[];
}): Promise<{ candidates: PlaceCandidate[]; pinned: boolean; near: { lat: number; lng: number } | null }> {
  // The post's city keeps every search there: without it "Thomas Straker" found Thomas Strake in Hanau
  // for a New York collab, and Apple's far-off junk kept Google from being asked (2026-10-16).
  // A hashtag counts too (#madridgastro), and else a street address in the caption ("Calle Doña Urraca 16"):
  // María Del Río's posts said Madrid only that way (2026-11-08).
  // A 📍 line that is only an address says where, not what: it places the post, and the place is the one the
  // post names ("📍Dirección: Carrer de Riudarenes, 7, …" + "📝 Restaurante: @contrabanbcn": Apple answered the
  // address with a police station, 2026-12-15).
  const pin = pinnedPlaceQuery(input.caption);
  const pinAddress = addressOnly(pin);
  const city = postCity(input);
  const address = input.near || city ? null : (addressIn(input.caption) ?? pinAddress);
  let near = input.near ?? (city ? await locate(city) : address ? await locate(address) : null);
  // A street tag found far from the city the post names is a namesake street: "Rue du Parc-Royal" was placed in a
  // Pyrenees village, and @causeriesparis's café on it in Paris was dropped as too far (2026-12-07). The city wins.
  if (input.near && city) {
    const there = await locate(city);
    if (there && !isNear(there, input.near)) near = there;
  }
  const search = async (q: string | null) =>
    q ? (await searchPlaces(q, near).catch(() => [] as PlaceCandidate[])).filter((c) => isVenue(c, q) && isNear(c, near)) : [];
  const [fromPin, fromCaption, fromCollab, fromAccounts] = await Promise.all([
    pinAddress ? Promise.resolve([] as PlaceCandidate[]) : search(pin),
    // "at Selma, …": a guess at a name, so the result has to carry it (not LittleBig in Bratislava).
    (async () => {
      const q = captionPlaceQuery(input.caption);
      return (await search(q)).filter((c) => overlaps(nameWords(c.name, c), nameWords(q ?? "", c)));
    })(),
    // A collab name is a guess at a venue: the result has to carry one of its words.
    Promise.all(collabNames(input.caption).map(async (n) => (await search(n)).filter((c) => overlaps(words(c.name), words(n))))),
    Promise.all(
      [
        { ownerFullName: input.ownerFullName, ownerUsername: input.ownerUsername },
        ...mentioned(input.coauthors, input.ownerUsername).map((u) => ({ ownerFullName: null, ownerUsername: u })),
      ].map((a) => resolveAccount({ ...a, town: input.town, near }).then((r) => r.slice(0, 3))),
    ),
  ]);
  if (fromPin.length) return { candidates: fromPin.slice(0, 3), pinned: true, near };
  const named = namedAddressQuery(input.caption);
  if (named) {
    const keys = words(named.name).filter((w) => w.length > 3);
    const fromNamed = (await search(named.query)).filter((c) => overlaps(words(c.name), keys.length ? keys : words(named.name)));
    if (fromNamed.length) return { candidates: fromNamed.slice(0, 3), pinned: true, near };
  }
  // Co-authors before the poster: on a collab the venue is rarely the one who posted.
  // The poster found itself: a mentioned account's places far from it are a namesake. @lilliestuart
  // (a person) found "Stuart Studio" in Lille on Pophams' London post (2026-10-16).
  const anchor = fromAccounts[0].find((c) => namedLikeAccount(c, input.ownerFullName, input.ownerUsername));
  const others = fromAccounts.slice(1).flat().filter((c) => !anchor || metersBetween({ lat: anchor.lat, lng: anchor.lng }, { latitude: c.lat, longitude: c.lng }) <= 100_000);
  // A venue posting about itself: its own place first, and saved by itself when it's the only one and the
  // post names nobody else (El Roca, Beak, Bon Jo, Bar la Janethe: all dug for or given up, 2026-11-01).
  const own = fromAccounts[0].filter((c) => isOwnPlace(c, input.ownerFullName, input.ownerUsername));
  if (own.length === 1 && !others.length && !fromCollab.flat().length) return { candidates: own, pinned: true, near };
  const accounts = [...others, ...fromAccounts[0]];
  const seen = new Set<string>();
  const merged = [...own, ...fromCaption.slice(0, 3), ...fromCollab.flatMap((r) => r.slice(0, 2)), ...accounts].filter(
    (c) => !seen.has(c.placeId) && seen.add(c.placeId),
  );
  // On a collab, the venue carries the tag's or a collab name's words (VRÅ, not the Clarion Hotel it's in).
  // An account the post names (a co-author, an @mention) is the strongest lead: @arraval → Arraval first (2026-10-16).
  const handles = mentioned(input.coauthors, input.ownerUsername).flatMap((u) => words(splitHandleCity(u)?.name ?? u.replace(/[._-]+/g, " ")));
  const hints = [...words(input.hint ?? ""), ...collabNames(input.caption).flatMap(words), ...handles].filter(
    (w) => !HANDLE_CITY_NAMES.has(w) && !CATEGORY_WORDS.includes(w),
  );
  const hit = (c: PlaceCandidate) => (own.includes(c) ? -1 : hints.length && overlaps(words(c.name), hints) ? 0 : 1);
  const ranked = merged.map((c, i) => ({ c, i })).sort((a, b) => hit(a.c) - hit(b.c) || a.i - b.i).map(({ c }) => c);
  return { candidates: ranked.slice(0, 4), pinned: false, near };
}

/**
 * The poster's own place: named exactly like the account. "Garage Beer Co" for @garagebeerco, "Bon Jo" for
 * @bonjo_paris (the handle less its city), "Beak" for BEAK (@beakbrewery). A display name alone isn't enough:
 * a blogger called Estelle (@ellevousguide) is not the Estelle in Paris, so the handle has to hold the name too.
 * Same rule in PlaceSearch.swift.
 */
export function isOwnPlace(c: PlaceCandidate, fullName: string | null | undefined, username: string | null | undefined): boolean {
  const name = letters(c.name);
  username = bareHandle(username);
  if (name.length < 4 || !username) return false;
  const core = splitHandleCity(username)?.name ?? username;
  const bare = words(handleWithKind(core) ?? "").filter((w) => !CATEGORY_WORDS.includes(w)).join(" ");
  // "Lo Gat" for @gatbxl: an article in front of the name isn't part of the account's (2026-11-17).
  const unarticled = letters(c.name.replace(ARTICLE, ""));
  if ([username, core, bare].map(letters).some((h) => h === name || (unarticled.length >= 3 && h === unarticled))) return true;
  return !!fullName && letters(fullName) === name && letters(username).includes(name);
}
const ARTICLE = /^(?:(?:the|le|la|les|lo|il|el|los|las|der|die|das|het|de|den)\s+|l['’]\s*)/i;

/**
 * A place named after the account, own or not: "Pophams Bakery" for @pophams. "95 Auto Service" for SERVICE95,
 * a magazine, is not: it anchored the search and threw Stamba Hotel (a co-author in Tbilisi) out as too far (2026-11-17).
 */
function namedLikeAccount(c: PlaceCandidate, fullName: string | null | undefined, username: string | null | undefined) {
  if (isOwnPlace(c, fullName, username)) return true;
  const u = bareHandle(username);
  const core = letters(splitHandleCity(u)?.name ?? u ?? "");
  return core.length >= 4 && letters(c.name).includes(core);
}

// Accounts that write about places, not places: their @mention leads nowhere ("The Timeout" for @timeoutparis
// on a Specimen Burger reel, 2026-11-01).
const MEDIA = ["timeout", "michelin", "infatuation", "cntraveler", "condenast", "worlds50best", "monocle"];

/**
 * The accounts a post names besides the poster, media dropped, and the ones with a kind glued on
 * ("specimenburger") first: they are venues more surely than a person's handle. Same rule in PlaceSearch.swift.
 */
function mentioned(coauthors: string[], owner: string | null): string[] {
  const kept = coauthors.filter((u) => u !== owner && !MEDIA.some((m) => letters(u).includes(m)));
  return [...kept.filter((u) => handleWithKind(u)), ...kept.filter((u) => !handleWithKind(u))];
}

const CATEGORY_WORDS = [
  "restaurant", "ristorante", "restaurang", "bistro", "brasserie", "trattoria", "osteria", "taverna",
  "bar", "cocktail", "wine bar", "vinbar", "pub",
  "cafe", "café", "coffee", "kaffe", "kahvila",
  "bakery", "bageri", "boulangerie", "pastry", "konditori",
  "hotel", "hostel", "guesthouse", "b&b",
  "vineyard", "vingård", "winery",
  "museum", "gallery", "galleri",
  "shop", "store", "boutique", "butik",
  "beach", "park", "spa",
];

function words(s: string) {
  return fold(s).split(/[^\p{L}\p{N}]+/u).filter((w) => w.length > 2);
}
function overlaps(a: string[], b: string[]) {
  return a.some((w) => b.includes(w));
}
