# ADR-0076: The three websites run on Next.js 16, built with webpack, and a visitor sees no difference

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-30 |
| Deciders | Owner (2026-10-25: go live with Next.js 15, upgrade after); Claude Code for how |
| Unblocked by | A version of the Cloudflare adapter that knows Next.js 16.5 (1.20.20 and newer) |
| Related | `README.md` (*The web apps*), `infra/web/README.md`, `.github/workflows/web-deploy.yaml`, `tests/web-smoke/`, risk R-38 |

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
   | Builds scripts for Chrome 111, Safari 16.4 and newer | `browserslist` in the root `package.json`: the list of version 15 (Chrome 64, Edge 79, Firefox 67, Opera 51, Safari 12) |
   | The tools that write the CSS would read that list too | An entry of their own in it, `css`, and `process.env.BROWSERSLIST_ENV = 'css'` in each `next.config.ts`, so the CSS stays the same |
   | Its React reads every page with a setting that Safari up to 14.0 gets wrong: the page comes, and a moment later it is "Something went wrong" | `src/instrumentation-client.ts` of the public site gives such a browser the decoder that version 15 used |
   | Keeps the pages of a tab in a new form and cannot go back to one of the old form: in a tab that was open during the move, Back changes the address and the page stays | `src/instrumentation-client.ts` of all three sites loads such a page again. This part can go in the spring of 2027 |
   | Shows a page that was not loaded ahead before its title is there: the title is empty for a moment, and a screen reader hears the heading of the page being left | `experimental.optimisticRouting: false` |
   | Loads the page behind a link ahead in two parts, and the texts of the site, which are in both, come twice | `experimental.prefetchInlining` without a limit: one part, as before |
   | Makes the browser ask for the picture in its tab at every visit | A header rule for `/icon.png`: kept for a year, as before |
   | Lets a browser keep a picture for four hours without asking | `images.minimumCacheTTL: 60`, the minute of version 15. It counts under `next start`; the live sites send the original file either way |
   | `next dev` writes an `AGENTS.md` into the site's folder, and a build started by a coding agent stops to offer an upgrade | `agentRules: false` and `experimental.agentUpgrade: false` |
   | `next dev` and `next build` write different texts into `next-env.d.ts` | The file is no longer in git |
   | A page of `next dev` comes and does not react, unless it is opened at `localhost` | `allowedDevOrigins` for `127.0.0.1`, the same computer. Other devices stay refused, for safety; `README.md` (*The web apps*) says how to let one in |

4. **Nothing that is new in version 16 is used**: no Cache Components, no `proxy.ts`, no React Compiler.
5. **The deployment takes the Cloudflare adapter 1.21.2, the newest patch release, with wrangler
   4.173.1.** The adapter learned Next.js 16.5 in 1.20.20. The one used until now, 1.20.10, builds a
   16.5 site without a word, and the site then answers 500 to everything. Every new pair is started
   once before it goes out (`infra/web/README.md`, *Trying a build without deploying*).
6. **No linter comes with it.** `next lint` is gone in version 16, and none of the three sites had one.
7. **The Worker hands out the finished pages** (decided 2026-12-31). Until now it made every page again for
   every request, also a page the build had finished. Version 16 asks for about twice as many, so the
   adapter's read-only copy is switched on (`static-assets-incremental-cache`): the build puts the finished
   pages among the static files, under `cdn-cgi/`, where only the Worker can read them. Nothing personal is
   in them: what belongs to somebody comes from the backend, in the browser, as before. A page changes only
   with the next deployment. Two things on the sites come from the day of the build now: the year in the
   footer and the dates in the sitemap. The hat on the logo in December is not one of them, because it asks
   the visitor's own calendar.

## Consequences

**Good:** a version that gets security releases, and the fault in React is gone. Measured on GitHub's
machines, version 15.5.31 beside 16.5.3:

| | Next.js 15.5.31 | Next.js 16.5.3 |
|---|---|---|
| The whole browser run (`tests/web-smoke`) | 530 passed | 544 passed. Each test runs on two screens; two tests are one again, and eight are new |
| The same run against the three sites as Workers | 528 of 530 passed; the two others met #418 | 544 passed |
| The staff console and the customer website against a real backend (`tests/web-admin-e2e`, `tests/web-customer-e2e`) | 11 and 20 passed | 11 and 20 passed |
| Error #418, invitation page opened again and again, `next start` | 75 of 2,000 | 0 of 5,920 |
| The same on a Worker, as the live sites run | 276 of 2,000, and 44 of 1,000 first openings | 0 of 3,936, and 0 of 2,000 |
| 432 pictures: 108 pages of the three sites, light and dark, 1280 and 390 wide | | 430 the same to the last pixel, in each of two runs. In the two others, 7 to 33 pixels at the corner of a card differ by 1 of 255, as such corners also do between two passes of version 15 |
| Their texts, titles, addresses and sizes; the CSS | | the same, the CSS to the byte |
| Status and headers of 83 addresses on the Workers, each one of the sitemap among them | | 78 the same. The five others: the two addresses under *Costs*, and three link requests without the value every browser sends |
| Scripts of a first visit as sent: public home, customer home, staff sign-in | 125, 358, 304 KB | 158, 390, 336 KB |
| Worker, compressed, with a stand-in for every value of a deployment: public, customer, staff | 1,103, 1,505, 1,455 KiB | 1,114, 1,403, 1,396 KiB |
| Processor time for a page on a Worker | 21 to 28 ms | 21 to 24 ms made anew, 8 to 11 ms from the copy |
| 31 older browsers, each site opened and used (Chromium 64 to 115, Firefox 78 to 115, WebKit 13 to 17) | | every site works in the same ones as before |
| 60 links followed on a weak network: lines that break, answers that come late, are cut off or are an error page | | 58 end on the same page as with version 15. What is loaded ahead is cut off: version 15 ends on the error page, version 16 arrives. It is lost, and the answer to the click is cut off as well: the other way round |

**The oldest browsers.** The public site was tried down to Chromium 74, Firefox 78 and WebKit 13 (Safari 13)
and works in all of them; in Chromium 64 and 69 its pages can be read, but nothing reacts to a tap. The
customer website and the console need Chrome 85, Firefox 91 or Safari 15, because the library that loads
their data is written for browsers of that age. All of this was the same with version 15.

**Costs:**

- **A first visit loads about 32 KB more of scripts** on every site. It is version 16's router and React,
  and no setting takes it away. The text of the public site and of the customer website comes at the same
  moment as before, and a page reacts to a tap a little later: about 0.2 seconds on slow 4G, 0.3 to 0.6
  seconds on 3G. The browser keeps the scripts for the visits after.
- **A page asks the server more often for the pages behind its links.** Version 16 first asks for a list
  of the parts of each page (about 300 bytes), and it loads the open page ahead as well. The customer
  website's home page on a phone asks 19 times instead of 9 and gets 268 KB instead of 241 KB; without the
  setting of decision 3 it would be 20 times and 282 KB. On Cloudflare each of them is a request to the
  Worker.
- **Without the copy of decision 7 one visit would cost the Worker about twice the processor time**, because
  the short list costs as much as the page itself. The customer website's home page on a phone, with all it
  loads ahead: 458 ms instead of 226. The public home page on a desktop: 174 instead of 77. With the copy it
  is 142 and 63.
- **The year in the footer is right for as long as each site goes out once in January.**
- Two addresses answer differently. `/PCM` in capitals leads to `/en` like `/pcm`, instead of to the page
  for a wrong address. A picture 16 pixels wide is refused by `/_next/image`; no page asks for one.
- **After a way back to version 15** a tab that was opened on version 16 has the same trouble with Back as in
  decision 3, the other way round, until it is loaded again. Version 15 has no repair for it.
- The sentences for screen readers and the empty title are known to Next.js (vercel/next.js#102582). The
  setting of decision 3 may go when that is repaired.

**Follow-on work:** the live sites change to version 16 with the next `web-deploy` and stay on 15 until then.
Look at the figures of the three Workers before it and for a day after it: errors, processor time and
requests.

## Alternatives considered

| Option | Why not |
|---|---|
| Stay on 15.5 | No security releases after 31 January 2027, and the fault in React stays |
| Version 16 as it comes | Older phones get scripts they cannot read, and a title is empty for a moment on a move by click |
| Turbopack in the same step | Two large changes in one proof. If something looked different, nobody could say which of them it was |
| No copy of the finished pages: the Worker makes each one again, as with version 15 | It works, but version 16 asks about twice as often, so one visit would cost about twice the processor time |
| A cache that can be written (R2, KV) | For pages that change between two deployments. None of the three sites has one |

## Revisit when

Next.js 17 is out, or a new version no longer builds with webpack; the visitors' browsers show that the
list of oldest browsers can be shorter; the sites are asked so often that a page should cost the Worker
less; or a site needs something only Cache Components or Turbopack can give.
