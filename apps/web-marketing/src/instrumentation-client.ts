// Next.js runs this file before React and its router start.

// Safari up to 14.0 (iPhones up to iOS 14.4) has a fault: a TextDecoder that is given `ignoreBOM` puts
// a mark in front of the first text it reads. The React of Next.js 16 reads the page with that setting,
// cannot read past the mark, and the page turns into "Something went wrong". Such a browser gets the
// decoder that React used in Next.js 15, the one without the setting (ADR-0076). The customer website
// and the console do not need this: a library of theirs asks for a newer Safari, as it did before.
const Decoder = window.TextDecoder;
if (new Decoder('utf-8', { ignoreBOM: true }).decode(new Uint8Array([49])) !== '1') {
  window.TextDecoder = class extends Decoder {
    constructor(label?: string, options?: TextDecoderOptions) {
      super(label, { ...options, ignoreBOM: false });
    }
  };
}

// A tab that was open while this site moved from Next.js 15 to 16 still holds pages of version 15
// in its history, kept in a form the new router cannot read: Back would change the address and
// leave the page as it is. Such a page is loaded again instead. No tab lives for ever: this part can
// go in the spring of 2027 (ADR-0076). The other two sites have it as well.
window.addEventListener('popstate', (event) => {
  if (!Array.isArray(event.state?.__PRIVATE_NEXTJS_INTERNALS_TREE)) return;
  event.stopImmediatePropagation();
  window.location.reload();
});

export {};
