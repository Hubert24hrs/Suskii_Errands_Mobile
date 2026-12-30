# ADR-0076: The three websites run on Next.js 16, built with webpack, and a visitor sees no difference

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-30 |
| Deciders | Owner (2026-10-25: go live with Next.js 15, upgrade after); Claude Code for how |
| Unblocked by | A version of the Cloudflare adapter that knows Next.js 16.5 (1.20.20 and newer) |
| Related | `README.md` (*Web apps*), `infra/web/README.md`, `.github/workflows/web-deploy.yaml`, `tests/web-smoke/`, risk R-38 |

## Context

The public site, the customer website and the staff console ran on Next.js 15.5. That version gets
security releases until 31 January 2027 and none after it (nextjs.org/support-policy, read 2026-12-30)
[V]. Version 16 is the current one. A version is looked after for two years from its release at least,
which for 16 is until 21 October 2027 [V].

Version 15 also carries a React with a fault. Now and then it gives up on the page the server has sent
and draws it again, and reports error #418 (react/react#37584). The repair is only in the React that
Next.js 16 brings.

Version 16 changes many defaults: the bundler, the oldest browsers it builds for, how links are loaded
ahead, picture settings, the linter. We wanted the version and none of the changes a visitor could
notice.

## Decision

1. **Next.js 16.5.3 with React 19.3.1 in all three sites.** They take a new version together, always.
   TypeScript stays at 5.9.
2. **Webpack stays the bundler**, with `--webpack` in every `dev` and `build` script. Turbopack is the
   default of version 16. It cuts the scripts into other pieces, and that is a change of its own with a
   proof of its own.
3. **Where version 16 does something else and somebody would notice, it is set back:**

   | Version 16 by itself | What we set |
   |---|---|
   | Builds scripts for Chrome 111, Safari 16.4 and newer | `browserslist` in the root `package.json`: the list of version 15 (Chrome 64, Edge 79, Firefox 67, Opera 51, Safari 12), so older phones keep working |
   | The tools that write the CSS would read that list too | An entry of their own in it, `css`, and `process.env.BROWSERSLIST_ENV = 'css'` in each `next.config.ts`, so the CSS stays the same |
   | Shows a page that was not loaded ahead before its title is there: the title is empty for a moment, and a screen reader hears the heading of the page being left | `experimental.optimisticRouting: false` |
   | Makes the browser ask for the picture in its tab at every visit | A header rule for `/icon.png`: kept for a year, as before |
   | `next dev` writes an `AGENTS.md` into the site's folder, and a build started by a coding agent stops to offer an upgrade | `agentRules: false` and `experimental.agentUpgrade: false` |
   | `next dev` and `next build` write different texts into `next-env.d.ts` | The file is no longer in git |

4. **Nothing that is new in version 16 is used**: no Cache Components, no `proxy.ts`, no React Compiler,
   and no cache that was not there before.
5. **The deployment takes the Cloudflare adapter 1.21.1 with wrangler 4.173.1.** The adapter learned
   Next.js 16.5 in 1.20.20. The one used until now, 1.20.10, builds a 16.5 site without a word, and the
   site then answers 500 to everything. Every new pair is started once before it goes out
   (`infra/web/README.md`, *Trying a build without deploying*).
6. **No linter comes with it.** `next lint` is gone in version 16, and none of the three sites had one.

## Consequences

**Good:** a version that gets security releases, and the fault in React is gone. Measured on GitHub's
machines, version 15.5.31 beside 16.5.3:

| | Next.js 15.5.31 | Next.js 16.5.3 |
|---|---|---|
| The whole browser run (`tests/web-smoke`) | 530 passed | 528 passed; two tests are one again |
| The same run against the three sites as Workers | 528 of 530 passed; the two others met #418 | 528 passed |
| The staff console and the customer website against a real backend (`tests/web-admin-e2e`, `tests/web-customer-e2e`) | 11 and 20 passed | 11 and 20 passed |
| Error #418, invitation page opened again and again, `next start` | 75 of 2,000 | 0 of 3,954 |
| The same on a Worker, as the live sites run | 276 of 2,000, and 44 of 1,000 first openings | 0 of 1,970, and 0 of 1,000 |
| 432 pictures: 108 pages of the three sites, light and dark, 1280 and 390 wide | | 430 the same to the last pixel. In two, 20 and 33 pixels at the corners of one card differ by 1 of 255, as that page also does between two passes of version 15 |
| Their texts, titles, addresses and sizes; the CSS | | the same, the CSS to the byte |
| Status and headers of 68 addresses on the Workers | | 63 the same. The five others: the two addresses under *Costs*, and three link requests without the value every browser sends |
| Scripts of a first visit as sent: public home, customer home, staff sign-in | 125, 358, 304 KB | 157, 390, 336 KB |
| Worker, compressed: public, customer, staff | 1,103, 1,504, 1,454 KiB | 1,114, 1,403, 1,395 KiB |
| Processor time for a page on a Worker | 21 to 28 ms | 21 to 24 ms |

**Costs:**

- **A first visit loads about 32 KB more of scripts** on every site. It is version 16's router and React,
  and no setting takes it away. The browser keeps them for the visits after.
- **Links are loaded ahead in two steps instead of one**, so a page asks the server more often: the
  customer website's home page 21 times instead of 9. On Cloudflare each of them is a request to the
  Worker, and the free plan counts those.
- Two addresses answer differently. `/PCM` in capitals leads to `/en` like `/pcm`, instead of to the page
  for a wrong address. A picture 16 pixels wide is refused by `/_next/image`; no page asks for one.
- The sentences for screen readers and the empty title are known to Next.js (vercel/next.js#102582). The
  setting of decision 3 may go when that is repaired.

**Follow-on work:** the live sites change to version 16 with the next `web-deploy` and stay on 15 until
then. For a day after it, look at the figures of the three Workers.

## Alternatives considered

| Option | Why not |
|---|---|
| Stay on 15.5 | No security releases after 31 January 2027, and the fault in React stays |
| Version 16 as it comes | Older phones get scripts they cannot read, and a title is empty for a moment on a move by click |
| Turbopack in the same step | Two large changes in one proof. If something looked different, nobody could say which of them it was |
| The adapter's read-only copy of the finished pages (`static-assets-incremental-cache`) | Tried, and it is good: the whole browser run passes, and a page takes 8 to 11 ms of processor time instead of 21 to 24, with the same security headers. But it is a cache that was not there before, and the year in the footer and the dates in the sitemap would be those of the build. It deserves a decision of its own |

## Revisit when

Next.js 17 is out, or a new version no longer builds with webpack; the visitors' browsers show that the
list of oldest browsers can be shorter; the sites are asked so often that a page should cost the Worker
less; or a site needs something only Cache Components or Turbopack can give.
