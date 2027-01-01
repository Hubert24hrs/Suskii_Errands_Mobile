// Next.js runs this file before its router starts.

// A tab that was open while this site moved from Next.js 15 to 16 still holds pages of version 15
// in its history, kept in a form the new router cannot read: Back would change the address and
// leave the page as it is. Such a page is loaded again instead. No tab lives for ever: this file can
// go in the spring of 2027 (ADR-0076).
window.addEventListener('popstate', (event) => {
  if (!Array.isArray(event.state?.__PRIVATE_NEXTJS_INTERNALS_TREE)) return;
  event.stopImmediatePropagation();
  window.location.reload();
});

export {};
