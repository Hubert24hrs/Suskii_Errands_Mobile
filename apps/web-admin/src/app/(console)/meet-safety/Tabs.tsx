'use client';

// The row of tabs of a safety page: one stop for the Tab key, and the arrow, Home and End keys to
// go along it. The page draws the panel, which the tabs name.

import { useRef, type KeyboardEvent, type ReactNode } from 'react';
import { quiet, strong } from './parts';

const tabId = (page: string, id: string) => `${page}-tab-${id}`;
const panelId = (page: string, id: string) => `${page}-panel-${id}`;

export function Tabs<T extends string>({
  page,
  label,
  tabs,
  current,
  onShow,
  children,
}: {
  /** Starts the ids of the tabs and of their panel. */
  page: string;
  label: string;
  tabs: readonly T[];
  current: T;
  onShow: (tab: T) => void;
  /** What a tab reads. */
  children: (tab: T) => ReactNode;
}) {
  const buttons = useRef<Partial<Record<T, HTMLButtonElement | null>>>({});

  const onKeyDown = (event: KeyboardEvent) => {
    const at = tabs.indexOf(current);
    const to =
      event.key === 'ArrowRight'
        ? (at + 1) % tabs.length
        : event.key === 'ArrowLeft'
          ? (at - 1 + tabs.length) % tabs.length
          : event.key === 'Home'
            ? 0
            : event.key === 'End'
              ? tabs.length - 1
              : -1;
    if (to < 0) return;
    event.preventDefault();
    onShow(tabs[to]);
    buttons.current[tabs[to]]?.focus();
  };

  return (
    <div
      role="tablist"
      aria-label={label}
      onKeyDown={onKeyDown}
      className="flex flex-wrap gap-sm border-b border-outline dark:border-outline-dark"
    >
      {tabs.map((id) => (
        <button
          key={id}
          ref={(el) => {
            buttons.current[id] = el;
          }}
          type="button"
          role="tab"
          id={tabId(page, id)}
          aria-selected={current === id}
          aria-controls={panelId(page, id)}
          tabIndex={current === id ? 0 : -1}
          onClick={() => onShow(id)}
          className={`min-h-12 border-b-2 px-lg text-label-large transition-colors duration-normal ease-standard ${
            current === id
              ? `border-brand-primary ${strong}`
              : `border-transparent ${quiet} hover:text-ink-primary dark:hover:text-ink-dark-primary`
          }`}
        >
          {children(id)}
        </button>
      ))}
    </div>
  );
}

export function TabPanel({
  page,
  current,
  children,
}: {
  page: string;
  current: string;
  children: ReactNode;
}) {
  return (
    <div
      role="tabpanel"
      id={panelId(page, current)}
      aria-labelledby={tabId(page, current)}
      className="flex flex-col gap-lg"
    >
      {children}
    </div>
  );
}
