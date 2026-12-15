"use client";

import { useId, useState } from "react";
import type { ReactNode } from "react";
import { directions } from "@/lib/directions";
import { sourceKind } from "@/lib/sources";
import { priceLabel } from "@/lib/categories";
import { distanceLabel, kmBetween } from "@/lib/geo";
import { captionSnippet, websiteLabel, whyHere } from "@/lib/why-here";
import type { Place } from "./types";

type Props = {
  place: Place;
  /** Active filters: what the header already says isn't repeated on the card. */
  hideCategory?: boolean;
  hideCity?: boolean;
  /** Shorter photo — for the PeekCard floating over map or tiles. */
  compact?: boolean;
  /** The floating place card: big photo, and the line saying why it's here. */
  expanded?: boolean;
  /** Given in the pull-up sheet: a ⋯ button offers Change place and Remove. */
  onEdit?: () => void;
  onDelete?: () => void;
  /** The floating card: Want to go ↔ Been there, then how it was. */
  onVisit?: (change: VisitChange) => void;
  /** Check-ins, newest last. The web has none yet: only the /card sandbox passes them (iOS keeps them). */
  visits?: CardVisit[];
  /** Where you are: the floating card says how far the place is. */
  here?: { lat: number; lng: number } | null;
};

/** One time you were there; `at` null = Been there without a day (only Check in says when). */
export type CardVisit = { at: string | null; rating?: number | null; note?: string | null; photos?: string[] };

export type VisitChange = { visited?: boolean; rating?: number | null };

export default function PlaceCard({ place, hideCategory, hideCity, compact, expanded, onEdit, onDelete, onVisit, visits = [], here }: Props) {
  const [showPosts, setShowPosts] = useState(false);
  const [showMore, setShowMore] = useState(false);
  // Been there with a face: the switch folds into that face among the round
  // actions; a tap on it opens the switch again to change it.
  const [visitOpen, setVisitOpen] = useState(false);
  const folded = place.visitedAt != null && place.rating != null && !visitOpen;
  const allUrls = [place.instagramUrl, ...(place.posts ?? []).map((p) => p.instagramUrl)];
  // Google Maps links are the place, not a post: Directions covers them.
  const postUrls = allUrls.filter((u) => sourceKind(u) !== "google");
  // The expanded card says how many posts in its source block.
  const meta = [hideCategory ? null : place.category, priceLabel(place.priceLevel), hideCity ? null : place.city, !expanded && postUrls.length > 1 ? `${postUrls.length} posts` : null]
    .filter(Boolean)
    .join(" · ");
  const away = expanded && here ? distanceLabel(kmBetween(here, place)) : null;

  return (
    <>
      {place.imageUrl && (
        // eslint-disable-next-line @next/next/no-img-element
        <img src={place.imageUrl} alt="" loading="lazy" decoding="async" draggable={false} className={`${compact ? "h-32" : expanded ? "h-72" : "h-44"} w-full bg-stone-100 object-cover transition-[height] duration-[420ms] ease-[cubic-bezier(.32,.72,0,1)] motion-reduce:transition-none`} />
      )}
      {/* Name and type on the left; two round actions on the right. No button row. */}
      <div className="flex items-center gap-3 px-4 py-3.5">
        <div className="min-w-0 flex-1">
          <h3 className="truncate text-base font-semibold">{place.name}</h3>
          {meta && (
            <p className="mt-0.5 truncate text-sm text-stone-500">{meta}</p>
          )}
          {away && <p className="mt-0.5 truncate text-sm font-medium text-stone-700">{away}</p>}
        </div>
        {expanded && onVisit && folded && (
          <button
            type="button"
            aria-label={`Been there: ${FACES[place.rating! - 1]}. Change`}
            title={FACES[place.rating! - 1]}
            onClick={() => setVisitOpen(true)}
            className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-stone-100 text-stone-800 active:bg-stone-200"
          >
            <Face kind={place.rating!} size={24} />
          </button>
        )}
        <RoundAction label="Directions" onClick={() => directions(place)}>
          <path d="M21 3 3 10.5l7.5 3L13.5 21 21 3Z" />
        </RoundAction>
        {/* One post opens straight away; several list their links first. The expanded card has no
            round post button: beside Directions it read as the venue's own Instagram (Sarp, 2026-11-22);
            its source block opens the post instead. */}
        {!expanded && postUrls.length > 0 && <RoundAction label={postUrls.length > 1 ? "Posts" : "Post"} active={showPosts} onClick={() => (postUrls.length > 1 ? setShowPosts((s) => !s) : openPost(postUrls[0]))}>
          <rect x="3.5" y="3.5" width="17" height="17" rx="5" />
          <circle cx="12" cy="12" r="4" />
          <circle cx="17.2" cy="6.8" r="0.9" fill="currentColor" stroke="none" />
        </RoundAction>}
        {(onEdit || onDelete) && <RoundAction label="Change or remove" active={showMore} onClick={() => setShowMore((s) => !s)}>
          <circle cx="5.5" cy="12" r="1.1" fill="currentColor" stroke="none" />
          <circle cx="12" cy="12" r="1.1" fill="currentColor" stroke="none" />
          <circle cx="18.5" cy="12" r="1.1" fill="currentColor" stroke="none" />
        </RoundAction>}
      </div>

      {/* Why it's on your list, as a short story: you and the place, then where it came from
          (Sarp, 2026-11-22: context Google Maps can't give; one block each, only when it has something). */}
      {expanded && <You place={place} visits={visits} folded={folded} />}
      {expanded && <Source place={place} postUrls={postUrls} showPosts={showPosts} onMorePosts={() => setShowPosts((s) => !s)} />}

      {expanded && onVisit && !folded && (
        <Visit
          place={place}
          onVisit={(c) => {
            onVisit(c);
            if (c.rating) setVisitOpen(false);
          }}
        />
      )}

      {showMore && (
        <div className="flex gap-2 px-4 pb-3.5">
          {onEdit && (
            <button type="button" onClick={onEdit} className="flex-1 rounded-xl bg-stone-100 py-2.5 text-sm font-medium text-stone-700 active:bg-stone-200">
              Change place
            </button>
          )}
          {onDelete && (
            <button type="button" onClick={onDelete} className="flex-1 rounded-xl bg-red-50 py-2.5 text-sm font-medium text-red-600 active:opacity-70">
              Remove
            </button>
          )}
        </div>
      )}

      {showPosts && (
        <div className="flex flex-wrap gap-2 px-4 pb-3.5">
          {postUrls.map((u, i) => (
            <a key={u} href={u} target="_blank" rel="noreferrer" className="rounded-xl bg-stone-100 px-3.5 py-2.5 text-sm font-medium text-stone-700 active:bg-stone-200">
              Post {i + 1} · {sourceKind(u) === "tiktok" ? "TikTok" : "Instagram"}
            </a>
          ))}
        </div>
      )}
    </>
  );
}

/**
 * You and the place: "Been there" (no day known), or "Been 3 times · last 12 Nov", the latest note
 * and your photos. Nothing for Want to go: the switch below says it. While the switch is open
 * (Been there, no face yet) it says it too, unless there are visits to tell.
 */
function You({ place, visits, folded }: { place: Place; visits: CardVisit[]; folded: boolean }) {
  if (place.visitedAt == null || (!folded && visits.length === 0)) return null;
  const dated = visits.filter((v) => v.at).map((v) => new Date(v.at!));
  const last = dated.length ? dated[dated.length - 1] : null;
  const n = Math.max(visits.length, 1);
  const line = !last && n === 1 ? "Been there" : `${n === 1 ? "Been once" : `Been ${n} times`}${last ? ` · last ${dayMonth(last)}` : ""}`;
  const note = [...visits].reverse().find((v) => v.note)?.note;
  const photos = [...visits].reverse().flatMap((v) => [...(v.photos ?? [])].reverse());
  return (
    <div className="-mt-1 px-4 pb-3">
      <p className="text-sm font-medium text-stone-800">{line}</p>
      {note && <p className="mt-0.5 line-clamp-2 text-sm text-stone-500">“{note}”</p>}
      {photos.length > 0 && (
        <div className="-mx-4 mt-2 flex gap-2 overflow-x-auto px-4">
          {photos.map((u, i) => (
            // eslint-disable-next-line @next/next/no-img-element
            <img key={u + i} src={u} alt="" className="h-[72px] w-[72px] shrink-0 rounded-xl bg-stone-100 object-cover" />
          ))}
        </div>
      )}
    </div>
  );
}

/**
 * Where it came from: the "why it's here" sentence, then what the post said. For a post the whole
 * block opens it (a chevron says so); lists, typed names and Maps links are the sentence alone.
 * The venue's own site stays a small link under it.
 */
function Source({ place, postUrls, showPosts, onMorePosts }: { place: Place; postUrls: string[]; showPosts: boolean; onMorePosts: () => void }) {
  const why = whyHere(place);
  // A post's caption, or the note the list's owner wrote on the place (list imports, 2026-12-15).
  const quote = postUrls.length || place.fromList ? captionSnippet(place.caption) : null;
  // The venue's own Instagram is left out when the post is its own: the sentence already names it.
  const label = websiteLabel(place.website);
  const site = label && label.toLowerCase() !== `@${(place.ownerUsername ?? "").replace(/^@/, "").toLowerCase()}` ? label : null;
  const inner = (
    <>
      <span className="min-w-0 flex-1">
        <span className="block text-sm text-stone-500">{why}</span>
        {quote && <span className="mt-0.5 line-clamp-2 block text-sm text-stone-800">“{quote}”</span>}
      </span>
      {postUrls.length > 0 && (
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" className="shrink-0 text-stone-400" aria-hidden>
          <path d="m9 6 6 6-6 6" />
        </svg>
      )}
    </>
  );
  return (
    <div className="px-4 pb-3.5">
      {postUrls.length > 0 ? (
        <button type="button" onClick={() => openPost(postUrls[0])} aria-label={`${why}. Open the post`}
          className="-mx-2 flex w-[calc(100%+1rem)] items-center gap-3 rounded-xl px-2 py-1.5 text-left active:bg-stone-100">
          {inner}
        </button>
      ) : (
        <div className="flex items-center gap-3 py-1.5">{inner}</div>
      )}
      {(postUrls.length > 1 || (site && place.website)) && (
        <p className="mt-1 flex flex-wrap gap-x-3 text-sm">
          {postUrls.length > 1 && (
            <button type="button" onClick={onMorePosts} className="font-medium text-stone-700">
              {showPosts ? "Fewer posts" : `+${postUrls.length - 1} more post${postUrls.length > 2 ? "s" : ""}`}
            </button>
          )}
          {site && place.website && (
            <a href={place.website} target="_blank" rel="noreferrer" className="text-stone-500 underline decoration-stone-300 underline-offset-2">
              {site}
            </a>
          )}
        </p>
      )}
    </div>
  );
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
function dayMonth(d: Date) {
  return `${d.getDate()} ${MONTHS[d.getMonth()]}${d.getFullYear() === new Date().getFullYear() ? "" : ` ${d.getFullYear()}`}`;
}

/**
 * Two buttons that act as one switch: every place starts as Want to go. Been
 * there brings up how it was (😞 🙂 😃); picking one folds all this into that
 * face (see PlaceCard). The date is kept, not shown. Sarp, 2026-10-06.
 */
function Visit({ place, onVisit }: { place: Place; onVisit: (c: VisitChange) => void }) {
  const been = place.visitedAt != null;
  return (
    <div className="px-4 pb-4">
      {/* One track, one lit half: it reads as a switch, not two actions (Sarp, 2026-10-19). */}
      <div role="radiogroup" aria-label="Want to go or been there" className="flex gap-1 rounded-2xl bg-stone-100 p-1">
        <Segment on={!been} onClick={() => been && onVisit({ visited: false })}>Want to go</Segment>
        <Segment on={been} onClick={() => !been && onVisit({ visited: true })}>
          {been && <span aria-hidden>🙋🏻‍♀️</span>}
          Been there
        </Segment>
      </div>
      {been && (
        <>
          <p className="mt-4 mb-2 text-sm text-stone-500">How was it?</p>
          <div role="radiogroup" aria-label="How was it" className="flex gap-2">
            {FACES.map((label, i) => (
              <Choice key={label} on={place.rating === i + 1} label={label} tall onClick={() => onVisit({ rating: i + 1 })}>
                <Face kind={i + 1} />
              </Choice>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

export const FACES = ["Not good", "Good", "Loved it"];

function Segment({ on, onClick, children }: { on: boolean; onClick: () => void; children: ReactNode }) {
  return (
    <button
      type="button"
      role="radio"
      aria-checked={on}
      onClick={onClick}
      className={`flex h-11 flex-1 items-center justify-center gap-1.5 rounded-xl text-sm font-medium transition-all ${on ? "bg-white text-stone-900 shadow" : "text-stone-500 active:text-stone-700"}`}
    >
      {children}
    </button>
  );
}

function Choice({ on, onClick, label, tall, children }: { on: boolean; onClick: () => void; label?: string; tall?: boolean; children: ReactNode }) {
  return (
    <button
      type="button"
      role="radio"
      aria-checked={on}
      aria-label={label}
      title={label}
      onClick={onClick}
      className={`flex flex-1 items-center justify-center rounded-2xl text-sm font-medium transition-colors ${tall ? "h-16" : "h-12"} ${
        on ? "bg-stone-900 text-white" : "bg-stone-100 text-stone-700 active:bg-stone-200"
      }`}
    >
      {children}
    </button>
  );
}

/** A filled face with its features cut out, so it reads on light and dark tiles alike. */
export function Face({ kind, size = 30 }: { kind: number; size?: number }) {
  // useId can hold ":" or "«»", which a url(#…) reference may not survive.
  const id = "face" + useId().replace(/[^\w-]/g, "");
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" aria-hidden>
      <mask id={id}>
        <circle cx="12" cy="12" r="11" fill="white" />
        {kind === 3 ? (
          <>
            <path d="M8.5 6.8v3.4M6.8 8.5h3.4M15.5 6.8v3.4M13.8 8.5h3.4" stroke="black" strokeWidth="1.6" strokeLinecap="round" />
            <path d="M6.5 12.5h11a5.5 5.5 0 0 1-11 0Z" fill="black" />
          </>
        ) : (
          <>
            <circle cx="8.5" cy="9.5" r="1.6" fill="black" />
            <circle cx="15.5" cy="9.5" r="1.6" fill="black" />
            <path d={kind === 1 ? "M7.5 17.5q4.5-4.5 9 0" : "M7.5 14q4.5 4.5 9 0"} stroke="black" strokeWidth="1.8" strokeLinecap="round" fill="none" />
          </>
        )}
      </mask>
      <circle cx="12" cy="12" r="11" fill="currentColor" mask={`url(#${id})`} />
    </svg>
  );
}

function openPost(url: string) {
  window.open(url, "_blank", "noreferrer");
}

function RoundAction({ label, onClick, active, children }: { label: string; onClick: () => void; active?: boolean; children: ReactNode }) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      onClick={onClick}
      className={`flex h-10 w-10 shrink-0 items-center justify-center rounded-full transition-colors ${
        active ? "bg-stone-900 text-white" : "bg-stone-100 text-stone-700 active:bg-stone-200"
      }`}
    >
      <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.75" strokeLinecap="round" strokeLinejoin="round" aria-hidden>
        {children}
      </svg>
    </button>
  );
}

