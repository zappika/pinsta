"use client";

import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import SettingsSheet from "./SettingsSheet";
import UsageSheet from "./UsageSheet";
import BeenThereSheet from "./BeenThereSheet";
import SentSheet from "./SentSheet";
import type { Place } from "./types";
import ElephantMark from "./ElephantMark";

/**
 * The round elephant menu button, top right: a short menu. Settings (appearance,
 * directions), Been there and Usage open as their own sheets; Import from Google moved to
 * the + menu (2026-10-16); What's new opens the public /changelog in a new tab; Lock forgets the owner key.
 *
 * Not a dropdown since 2026-12-07 (Sarp, from a screen recording of another app): the whole screen
 * becomes the menu. The app behind blurs and washes over (a gradient, densest at the button's side, so
 * there is no edge), and the rows slide in from the right while coming into focus. Closing plays it back.
 * Tap anywhere off a row, or Escape, to close. Styles in globals.css (`.vicolo-veil*`).
 */
export default function BuddyMenu({ places }: { places: Place[] }) {
  const [open, setOpen] = useState(false);
  const [settings, setSettings] = useState(false);
  const [usage, setUsage] = useState(false);
  const [been, setBeen] = useState(false);
  const [sent, setSent] = useState(false);
  // `open` mounts the veil, `shown` runs its transition (one frame later, so it starts from blank);
  // closing drops `shown` first and unmounts once the transition is over.
  const [shown, setShown] = useState(false);

  useEffect(() => {
    if (!open) return;
    const raf = requestAnimationFrame(() => requestAnimationFrame(() => setShown(true)));
    const key = (e: KeyboardEvent) => e.key === "Escape" && close();
    window.addEventListener("keydown", key);
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("keydown", key);
    };
  }, [open]);

  function close(then?: () => void) {
    setShown(false);
    setTimeout(() => {
      setOpen(false);
      then?.();
    }, CLOSE_MS);
  }

  return (
    <div className="relative ml-auto self-center">
      <button
        type="button"
        aria-label="Menu"
        aria-expanded={open}
        onClick={() => setOpen(true)}
        className="vicolo-menu flex h-11 w-11 items-center justify-center rounded-full bg-stone-200 text-stone-900 active:bg-stone-300"
      >
        <ElephantMark />
      </button>
      {open &&
        createPortal(
        <div className="vicolo-veil fixed inset-0 z-50" data-shown={shown || undefined} onClick={() => close()}>
          <div className="vicolo-veil-back absolute inset-0" aria-hidden />
          <div
            role="menu"
            className="relative ml-auto flex w-fit flex-col items-end gap-1 px-5 pt-[calc(env(safe-area-inset-top)+5.5rem)]"
            onClick={(e) => e.stopPropagation()}
          >
          <Item
            icon={<path d="M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6Zm7.4-3a7.4 7.4 0 0 0-.1-1.2l2-1.6-2-3.4-2.4 1a7.6 7.6 0 0 0-2-1.2L14.5 3h-4l-.4 2.6a7.6 7.6 0 0 0-2 1.2l-2.4-1-2 3.4 2 1.6a7.4 7.4 0 0 0 0 2.4l-2 1.6 2 3.4 2.4-1a7.6 7.6 0 0 0 2 1.2l.4 2.6h4l.4-2.6a7.6 7.6 0 0 0 2-1.2l2.4 1 2-3.4-2-1.6c.1-.4.1-.8.1-1.2Z" />}
            label="Settings"
            onClick={() => close(() => setSettings(true))}
          />
          <Item
            icon={<><circle cx="12" cy="12" r="9" /><path d="m8 12.5 2.8 2.8L16.5 9.5" /></>}
            label="Been there"
            onClick={() => close(() => setBeen(true))}
          />
          <Item
            icon={<><path d="M21 3 10.5 13.5" /><path d="M21 3 14.5 21l-4-7.5L3 9.5z" /></>}
            label="Sent"
            onClick={() => close(() => setSent(true))}
          />
          <Item
            icon={<><path d="M4 20V10" /><path d="M10 20V4" /><path d="M16 20v-7" /><path d="M22 20H2" /></>}
            label="Usage"
            onClick={() => close(() => setUsage(true))}
          />
          <Item
            icon={<path d="M12 3v4M12 17v4M3 12h4M17 12h4M6.3 6.3l2.5 2.5M15.2 15.2l2.5 2.5M6.3 17.7l2.5-2.5M15.2 8.8l2.5-2.5" />}
            label="What's new"
            onClick={() => {
              window.open("/changelog", "_blank");
              close();
            }}
          />
          <div className="h-6" />
          <Item
            icon={<><rect x="5" y="11" width="14" height="10" rx="2" /><path d="M8 11V7a4 4 0 0 1 8 0v4" /></>}
            label="Lock this browser"
            onClick={() => {
              try {
                localStorage.removeItem("pinsta-owner-key");
              } catch {}
              location.reload();
            }}
            quiet
          />
          </div>
        </div>,
        document.body,
      )}
      {settings && <SettingsSheet onClose={() => setSettings(false)} />}
      {been && <BeenThereSheet places={places} onClose={() => setBeen(false)} />}
      {usage && <UsageSheet onClose={() => setUsage(false)} />}
      {sent && <SentSheet onClose={() => setSent(false)} />}
    </div>
  );
}

/** How long the veil takes to go (globals.css `.vicolo-veil` transitions). */
const CLOSE_MS = 320;

/** A menu row: big words, the icon on the button's side. `quiet` = the smaller last row (Lock).
 *  Each row comes in a little after the one above (`--i`, set by order in the menu). */
function Item({ icon, label, onClick, quiet }: { icon: React.ReactNode; label: string; onClick?: () => void; quiet?: boolean }) {
  return (
    <button
      type="button"
      role="menuitem"
      onClick={onClick}
      className={`vicolo-veil-row flex items-center gap-4 py-2 text-right active:opacity-50 ${quiet ? "text-base text-stone-500" : "text-[28px] font-medium tracking-tight text-stone-900"}`}
    >
      <span className="whitespace-nowrap">{label}</span>
      <svg width={quiet ? 18 : 24} height={quiet ? 18 : 24} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden className="shrink-0">
        {icon}
      </svg>
    </button>
  );
}
