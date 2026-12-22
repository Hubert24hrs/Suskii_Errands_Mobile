import { useRef, useState } from 'react';

/**
 * An address field that the map fills in. It is filled again only while it still says what the map
 * last put there, so typing is never lost; `overTyped` is for an address somebody asked for by name.
 *
 * The fourth is for a page that sends the address and the pin together. The map tells it when the
 * pin's address is on its way and when none was found; `held` is while the field still says the
 * address of the spot before, `missing` is when the customer has to type one.
 */
export function useAddressText() {
  const [text, setText] = useState('');
  const automatic = useRef<string | undefined>(undefined);
  const [waiting, setWaiting] = useState(false);
  const [notFound, setNotFound] = useState(false);
  const fill = (found: string, { overTyped = false } = {}) => {
    setNotFound(false);
    setText((current) => {
      if (!overTyped && current.trim() !== '' && current.trim() !== automatic.current) return current;
      automatic.current = found;
      return found;
    });
  };
  const pin = {
    onWaiting: setWaiting,
    onNoAddress: (left: boolean) => {
      setNotFound(true);
      if (left) setText((current) => (current.trim() === automatic.current ? '' : current));
    },
    held: waiting && text.trim() === automatic.current,
    missing: notFound && text.trim() === '',
  };
  return [text, setText, fill, pin] as const;
}
