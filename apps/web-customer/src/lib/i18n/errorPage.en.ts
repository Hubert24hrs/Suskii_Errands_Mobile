// The error screens' words (app/global-error.tsx, app/[locale]/error.tsx). Next renders those
// screens in the browser, so they import this file alone rather than the whole dictionary.

const errorPageEn = {
  title: 'Something went wrong',
  body: 'This page could not be shown. Try again, and if it keeps happening, contact support with the reference below.',
  retry: 'Try again',
  reference: 'Reference',
};

export default errorPageEn;
export type ErrorPageDictionary = typeof errorPageEn;
