import { useRef, useState } from 'react';

/**
 * An address field that the map fills in. It is filled again only while it still says what the map
 * last put there, so typing is never lost; `overTyped` is for an address somebody asked for by name.
 */
export function useAddressText() {
  const [text, setText] = useState('');
  const automatic = useRef<string | undefined>(undefined);
  const fill = (found: string, { overTyped = false } = {}) => {
    setText((current) => {
      if (!overTyped && current.trim() !== '' && current.trim() !== automatic.current) return current;
      automatic.current = found;
      return found;
    });
  };
  return [text, setText, fill] as const;
}
