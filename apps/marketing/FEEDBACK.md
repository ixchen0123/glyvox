# Feedback form

The website may include traffic and performance measurement from Cloudflare.
The feedback form at `/feedback/` in each language sends only a message the
visitor chooses to submit. It sets no cookie or storage and works with GPC/DNT or a blocker. The
form posts to the
site's own Worker, `POST /api/feedback` (`worker/feedback.ts`), which:

- accepts only `POST` from this site's own origin, as JSON, a plain form post
  or `multipart/form-data` (the page's script sends multipart with
  `Accept: application/json`; a post without it is the no-JavaScript path,
  answered with a 303 back to `#sent` or `#failed`), bodies up to 16 KB
  without images, and the fields `kind` (problem or idea), `details`
  (10–5,000 characters), optional `version`, `mac` and `email`, and `locale`;
- takes up to three `images` (6 MB each; the page redraws larger pictures and
  HEIC as JPEG before sending), recognised by their bytes as PNG, JPEG, WebP
  or GIF whatever their name or type, and keeps only what a browser needs to
  show the picture (a JPEG ends with its first picture and keeps its
  orientation; PNG and WebP keep a fixed list of chunks; a GIF keeps its
  pictures, timing and loop; a color profile keeps only its colors, since a
  screenshot's names the display and its serial number) before storing them in
  the private R2 bucket `FEEDBACK_IMAGES` (`glyvox-feedback`,
  `glyvox-feedback-dev` for the dev site) as
  `<submission id>/<n>.<ext>`. The buckets' lifecycle rule deletes objects
  after 90 days. Images are never sent to PostHog: the response's Images
  answer lists one link per image,
  `/api/feedback/image/<key>?exp=…&sig=…`, signed with HMAC-SHA-256 by the
  `FEEDBACK_IMAGE_SECRET` Worker secret and valid for the same 90 days; the
  route serves only a valid, unexpired signature, sandboxed and not indexed.
  If PostHog does not take the message, its images are deleted;
- drops submissions from bots silently (a filled hidden `website` field, or
  `elapsed` under 2.5 s since the page loaded) and rate-limits five per minute
  per client IPv4 address or IPv6 /64 network with the Workers rate-limiting
  binding (`FEEDBACK_LIMIT`), before it reads the message;
- sends one `survey sent` event per submission to PostHog's capture API with a
  new anonymous `distinct_id`, `$process_person_profile: false`,
  `$geoip_disable: true`, a fresh `$survey_submission_id`, `$survey_completed`
  and `$survey_response_<question id>` for answered questions only, plus
  `site`, `environment`, `feedback_kind`, `feedback_images` (a count) and
  `locale`. The visitor's IP address
  is used only for the rate limit and is never sent.

The surveys are headless (`api`) PostHog surveys, launched, with the same six
questions (the sixth, Images, holds the signed links): [Website feedback](https://us.posthog.com/project/645700/surveys/01a24eab-a7fe-0000-2b01-c7f5ec7d516c)
for production and [Website feedback (dev site)](https://us.posthog.com/project/645700/surveys/01a24eab-afd5-0000-ab7a-e4f6eb1e541c)
for everything else. `worker/feedback-config.json` holds their IDs, question
IDs and the public project token. Only the production Worker
(`FEEDBACK_SURVEY=production` in `wrangler.jsonc`) behind Cloudflare's edge
answers into the production survey; the `dev` environment sets `dev`, and
`wrangler dev`, which reads the production vars and rewrites request URLs to
glyvox.com, is recognised by its loopback client. Changing a question in
PostHog keeps its ID; adding one means adding it to the config, the form, the
Worker and `scripts/test-feedback.mjs` together.

Read responses in PostHog ▸ Surveys. Triage there: reproduce actionable reports
as GitHub issues or vault Work items without the sender's email or other
personal details, and reply by email only when one was given. The privacy page's
`#feedback` section describes this flow; keep it in step.

## Verification

`pnpm check:marketing` runs the feedback endpoint regressions
(`scripts/test-feedback.mjs`, with a fake PostHog that is never reached).
