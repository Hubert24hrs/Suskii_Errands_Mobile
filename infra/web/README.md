# infra/web — the three websites on Cloudflare

ADR-0023. `.github/workflows/web-deploy.yaml` builds each Next.js app with the OpenNext Cloudflare
adapter and deploys it as a Worker; `write-cloudflare-config.sh` writes the two files the adapter
needs at build time, so nothing under `apps/` changes and the adapter's version is pinned in the
workflow alone.

| App | Worker | Hosts |
|---|---|---|
| `apps/web-marketing` | `suskii-web-marketing` | `<zone>`, `www.<zone>`: home, legal pages, account deletion, `.well-known` files |
| `apps/web-customer` | `suskii-web-customer` | `app.<zone>` |
| `apps/web-admin` | `suskii-web-admin` | `admin.<zone>`, behind Cloudflare Access only |

`workers_dev` and `preview_urls` are off for all three: a `*.workers.dev` address would be a way
round Access for the console.

## Measured (2026-12-31, adapter 1.21.2, Next.js 16.5.3)

Compressed Worker size, built with the steps of `web-deploy` and with a stand-in for every value a
deployment sets: `web-marketing` 1,114 KiB, `web-customer` 1,403 KiB, `web-admin` 1,396 KiB. Without the
values, on demo data, it is up to 2 KiB less. With adapter 1.20.10 and Next.js 15.5.31 it was 1,103, 1,505
and 1,455, and a few KiB more or less from one build to the next. With `WORKERS_PLAN=free` the workflow
refuses a Worker over 3 MiB before uploading it. That is a line of our own now: Cloudflare counts only the
size before compression, 64 MiB on every plan [V]. `next/image` is served unoptimised: without an `IMAGES` binding the adapter returns the original file, which for a
28 px logo is what we want.

The Worker hands out the pages that were finished when the site was built (`x-nextjs-cache: HIT`). The step
*Finished pages* of `web-deploy` puts them among the static files, under `cdn-cgi/`, where only the Worker can
read them (`static-assets-incremental-cache`). A page the build could not finish, such as one errand, is made
for each request as before. Without that step the sites would work too, but every page would be made again for
every request, at two to three times the processor time. ADR-0076 has the figures. "Failed to set to read-only
cache" in a Worker's log is no fault: somebody asked for an address that does not exist, and Next.js tried to keep
the answer.

### What the plan allows [V, developers.cloudflare.com/workers, read 2026-12-31]

| | Workers Free | Workers Paid, from $5 a month for the account |
|---|---|---|
| Processor time per request | 10 ms, with some tolerance when it is seldom more | 30 seconds unless set otherwise |
| Requests that run a Worker | 100,000 a day, from midnight UTC | 10 million a month, then $0.30 per million |
| Processor time in all | | 30 million ms a month, then $0.02 per million |
| Over it, a visitor reads | error 1102 (processor time) or 1027 (requests of the day) | |

Files that are served without the Worker (scripts, pictures) are free and count nowhere. **The figure to watch is the
processor time per request**: 8 to 11 ms for a page from the copy, 21 to 24 ms for one that is made. Look at the
Worker's metrics (*Errors*, *CPU time*) after a deployment and before any advertising. A Worker uploaded before the
account moves to the paid plan keeps the free limit until the next `web-deploy`.

## Trying a build without deploying

For every new version of Next.js, of the adapter or of wrangler, before `web-deploy` gets it. The adapter
follows Next.js: one that is too old builds without a word, and then every address answers 500. No key
and no Cloudflare account is needed. Use a checkout whose `node_modules` nobody shares, on Linux or in
a temporary branch on GitHub:

```bash
npm ci
npm install --no-save "@opennextjs/cloudflare@<version>" "wrangler@<version>"   # the pair in web-deploy.yaml
bash infra/web/write-cloudflare-config.sh web-marketing example.com
cd apps/web-marketing
../../node_modules/.bin/opennextjs-cloudflare build
../../node_modules/.bin/opennextjs-cloudflare populateCache local
sed -i 's/"routes": \[.*\],/"routes": [],/' wrangler.jsonc   # answer here, not on the site's own address
../../node_modules/.bin/wrangler dev --port 3102
```

`/en` has to answer 200 and `/none` 404. Then the other two sites in the same way, `web-customer` on port
3101 and `web-admin` on 3103. Built without a backend address they run on their demo data, and
`npx playwright test -c tests/web-smoke` finds all three on these ports and runs against them (in a
workflow with `CI: ''`). `web-deploy` with *deploy* off builds with the real settings and tells the
size, but starts nothing.

## Deployed (2026-10-25, web-deploy run 40215313910)

All three Workers are live on `suskiierrand.com`:

- **Marketing:** `/en`, `/en/legal/privacy`, `/en/delete-account` and `/.well-known/assetlinks.json` answer 200. The Worker is 1,044 KiB compressed.
- **Customer:** `app.` answers 307 to `/en` (1,389 KiB).
- **Admin:** `admin.` answers 302 to the Access sign-in at `summer-glitter-0acb.cloudflareaccess.com` (1,243 KiB).

The customer and admin smoke tests failed on that first run only because the custom-domain DNS records are created by the deploy itself and had not resolved yet. They retry now. The Access application is "Suskii admin console" (policy "Suskii admins", the owner's email only), on Zero Trust Free.

## Mail

`suskiierrand.com` receives mail through **Cloudflare Email Routing**. It has no mailboxes of its
own; each address forwards to the owner's verified mailbox, and the catch-all is off, so mail to
any other address is dropped:

| Address | Since | Used for |
|---|---|---|
| `privacy@` | 2026-10-25 | The privacy policy's contact (data requests) |
| `support@` | 2026-10-25 | The public contact on the Play listing |
| `childsafety@` | 2026-12-03; a test message reached the owner's inbox on 2026-12-22, 15 seconds after it was sent | The child-safety point of contact on `/legal/child-safety` and in Play Console (Meet v5 design §8.10, `docs/store/play-console-meet-declarations.md`). Test it from another sender: Gmail hides a message that comes back to the account that sent it |

Sending mail as the domain is not set up. Supabase Auth still sends from the owner's Gmail SMTP
(testing only, RB-15). Choosing a sending provider belongs to the launch auth settings.

## One-time setup

1. **Cloudflare API token** (owner), as `CLOUDFLARE_API_TOKEN` in the GitHub environment
   `web-production`. Custom token:
   - Account: Workers Scripts Edit, Access: Apps and Policies Read;
   - Zone `<zone>`: Workers Routes Edit, DNS Edit, Zone Read.
2. **Cloudflare Access** (owner, Zero Trust): a self-hosted application for `admin.<zone>`, with a
   policy that allows the admin team's emails only. The workflow will not deploy the console
   until this exists.
3. **GitHub environment `web-production`**, with a required reviewer, holding the variables and
   secrets listed at the top of `web-deploy.yaml`. `NEXT_PUBLIC_SUPABASE_ANON_KEY` must be the
   publishable key or the anon JWT: the build refuses a secret key or the service_role JWT, and
   scans its own output for either before anything is uploaded.
4. **TLS** (owner, Cloudflare dashboard, zone `<zone>`, SSL/TLS > Edge Certificates):
   - Always Use HTTPS: **On**;
   - Minimum TLS Version: **TLS 1.2**;
   - TLS 1.3: **On**.

   The smoke test checks the first: `http://` on every host must answer 301 or 308 to `https://`
   on the same host, so a deploy fails until it is on.
5. **Cloudflare Turnstile** (optional; off until this step is done). A widget in Managed mode
   for the hostnames `app.<zone>` and `admin.<zone>`; its site key goes in the variable
   `NEXT_PUBLIC_TURNSTILE_SITE_KEY` and the next deploy shows it on the sign-in, sign-up and
   password reset forms of both sites. With only the site key set, the sites send a token and
   Supabase ignores it, so this half is safe on its own. The secret key is the switch, and it
   comes **last**: as the GitHub secret `SUPABASE_AUTH_CAPTCHA_SECRET`, the next backend deploy
   turns Supabase's captcha protection on (`supabase/deploy/write-remote-config.sh`), and Supabase
   then refuses a password sign-in, a sign-up, a resend or a reset without a token from **every**
   client of the project, the mobile app included. It waits until the app sends one too.

HSTS is sent without `preload` (`packages/web-config/securityHeaders.ts`). Adding it, and
submitting the zone to the browsers' preload list, waits for the owner's sign-off after an
inventory of the zone's DNS records: once preloaded, no subdomain can be served over plain HTTP,
and leaving the list takes months.

## Headers and logs

`next.config.ts` sets each app's headers on what the Worker answers, but Cloudflare serves the
static assets (`/_next/static/...`, `/brand/...`) before the Worker runs. The workflow writes
`.open-next/assets/_headers` after the build: `nosniff` on every asset and a year's immutable
cache on `/_next/static/`, whose file names carry a content hash. It also fails the build if a
dotfile or a source map would be published with the assets.

Each Worker has Workers Logs on (`observability` in the generated `wrangler.jsonc`). A visitor who
hits a server error sees a reference (Next's error digest) and nothing else; the same digest is
in the Worker's log next to the error itself.
