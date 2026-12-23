import { useState } from 'react';

/**
 * An address field that the map fills in. It is filled again only while it still says what the map
 * last put there, so typing is never lost; `overTyped` is for an address somebody asked for by name,
 * `saved` for one they gave themselves.
 *
 * The fourth is for a page that sends the address and the pin together. The map tells it when the
 * pin's address, or a place searched for, is on its way (`waiting`: nothing is sent until then) and
 * when none was found. `missing` is when the customer has to type one. `elsewhere` is while the field
 * names another place than the pin's, with the address of the pin where the map has one. `forget` is
 * for a page that puts the pin back somewhere without its address.
 */
export function useAddressText() {
  // `automatic` is what the map put in the field for the spot the pin is on.
  const [field, setField] = useState<{ text: string; automatic?: string }>({ text: '' });
  const [waiting, setWaiting] = useState(false);
  const [notFound, setNotFound] = useState(false);
  const [pinAddress, setPinAddress] = useState<string>();
  const written = field.text.trim();
  const setText = (text: string) => setField((now) => ({ ...now, text }));
  const fill = (found: string, { overTyped = false, saved = false } = {}) => {
    setNotFound(false);
    // A town ("Kigali") is no address: anything typed there has it in it.
    setPinAddress(saved || found.includes(',') ? found : undefined);
    setField(({ text, automatic }) =>
      overTyped || text.trim() === '' || text.trim() === automatic
        ? { text: found, automatic: found }
        : { text },
    );
  };
  const pin = {
    onWaiting: setWaiting,
    onNoAddress: (left: boolean) => {
      setNotFound(true);
      if (!left) return;
      setPinAddress(undefined);
      setField(({ text, automatic }) => ({ text: text.trim() === automatic ? '' : text }));
    },
    waiting,
    missing: notFound && written === '',
    forget: () => {
      setPinAddress(undefined);
      setField(({ text }) => ({ text }));
    },
    elsewhere:
      waiting ||
      written === '' ||
      written === field.automatic ||
      (pinAddress !== undefined && written.includes(pinAddress.trim()))
        ? undefined
        : { at: pinAddress },
  };
  return [field.text, setText, fill, pin] as const;
}
