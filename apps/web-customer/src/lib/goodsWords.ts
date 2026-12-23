// What the provider's side of an errand says about the goods money, for whoever does the job.

import type { Dictionary } from './i18n/en';

export type GoodsWords = Dictionary['provider']['execution']['float'];

/**
 * `given`: a business gave them the job. The server pays the goods back to that business
 * (`private.release_item_float`), so no line may promise its worker the money.
 */
export function goodsWords(dict: Dictionary, given: boolean): GoodsWords {
  const words = dict.provider.execution.float;
  return given ? { ...words, ...words.worker } : words;
}
