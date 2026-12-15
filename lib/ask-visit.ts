/**
 * "Been to any of these?" (Sarp, 2026-10-26): asked later, never at the save. A place saved where you
 * stood (`savedNearby`) is asked on the first open on a later day; one saved from a post or a share a
 * week on. Twice at most, a week apart, then never. Never list imports or places already marked.
 * Only places saved from the day it came (2026-10-26) on: the list before it would all be due at once.
 * One sheet a day at most (`ASK_GAP_HOURS`): a refresh showed four more (Sarp, 2026-10-26).
 * Only places within NEAR_KM of where you are: opening the app on arriving in Paris asked about a place in
 * Tbilisi (Sarp, 2026-12-15). Far ones wait, unstamped, until you're back there; no fix, no sheet.
 * Same rule as `Services/AskVisit.swift`. Change one, change the other.
 */
import { kmBetween, NEAR_KM } from "@/lib/geo";

type Askable = {
  lat: number;
  lng: number;
  createdAt: Date | string;
  visitedAt: Date | string | null;
  fromList: unknown;
  savedNearby?: boolean;
  askedAt?: Date | string | null;
  askCount?: number;
};

export const ASK_AFTER_DAYS = 7;
export const ASK_AT_MOST = 2;
/** Rows in one sheet: nearby saves first, then the newest. */
export const ASK_ROWS = 4;

const DAY = 86_400_000;
export const ASK_SINCE = new Date("2026-10-26T00:00:00Z");
export const ASK_GAP_HOURS = 24;

function startOfDay(d: Date) {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
}

export function dueToAsk<P extends Askable>(places: P[], here: { lat: number; lng: number }, now = new Date()): P[] {
  return places
    .filter((p) => {
      if (p.visitedAt != null || p.fromList != null || (p.askCount ?? 0) >= ASK_AT_MOST) return false;
      if (p.askedAt && now.getTime() - new Date(p.askedAt).getTime() < ASK_AFTER_DAYS * DAY) return false;
      const saved = new Date(p.createdAt);
      if (saved < ASK_SINCE) return false;
      if (kmBetween(here, p) > NEAR_KM) return false;
      return p.savedNearby ? startOfDay(saved) < startOfDay(now) : now.getTime() - saved.getTime() >= ASK_AFTER_DAYS * DAY;
    })
    .sort((a, b) => Number(!!b.savedNearby) - Number(!!a.savedNearby) || new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime())
    .slice(0, ASK_ROWS);
}

const SHOWN_KEY = "vicolo.visitAskShown";

/** The last sheet was under ASK_GAP_HOURS ago (this browser). */
export function askedRecently(now = Date.now()): boolean {
  try {
    const last = Number(localStorage.getItem(SHOWN_KEY));
    return last > 0 && now - last < ASK_GAP_HOURS * 3_600_000;
  } catch {
    return false;
  }
}

export function markAsked(now = Date.now()) {
  try {
    localStorage.setItem(SHOWN_KEY, String(now));
  } catch {}
}

/** A save this close to where you stood counts as saved there. */
export const SAVED_HERE_M = 150;
