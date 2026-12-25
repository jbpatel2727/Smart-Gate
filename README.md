# SmartGate

Digital gate and building management app for residential, commercial, and mixed-use
buildings. Replaces the watchman's handwritten register.

## Status: Phase 8 of 8 complete

See `MASTER_PROMPT` context in the project conversation for the full 8-phase build
order.

### Phase 1 — project setup, database, login (recap)

- Real Supabase Postgres database (project `smartgate`, region ap-south-1) with
  RLS-protected tables scoped by `building_id` so one building can never see
  another's data.
- Phone + OTP login (`index.html`) via Supabase Auth, routing to pending-approval /
  no-building / role-based home screens.
- Shared `css/shared.css` and `js/` modules every page builds on.
- English / Gujarati / Hindi language files with a working switcher.

### Phase 2 — buildings, units, members, page links (this phase)

- **`admin.html`** (new): shows pending `building_members` join requests for the
  active building with Approve/Reject buttons — this is the UI side of the
  approval gate Phase 1 built into the database. Also fixes a Phase 1 RLS bug: the
  original policy didn't let an admin see a *pending* member's name/phone at all,
  which would have made approval impossible — fixed in migration
  `0003_phase2_members.sql`.
- **`wings.html`** (new): real blocks/units directory. Admins/committee can add
  blocks, add units, assign an approved building member to a unit (owner/tenant/
  family), and remove them. Residents get a read-only view.
- **`vehicle.html`** (new): real vehicle registration (`vehicles` table, new in
  this phase) scoped to the resident's own unit; admins can register on behalf of
  any unit in the building and it's correctly attributed to that unit's occupant,
  not the admin.
- **`manage-address.html`** (new): shows a resident's linked units and lets them
  choose which is their primary address.
- **`member.html`**: rewritten from a hardcoded mock array to a real query across
  `unit_members` + `profiles` + `units` + `blocks`, with dynamic block-filter tabs.
  Fixes bug #13 (one members table everywhere) and bug #4 (the message button now
  passes the member's real profile id via `?to=`, and `chat.html` loads their name/
  phone from the database instead of guessing).
- **`chat.html`**: fixed the XSS bug (#5) — message text is now escaped before being
  inserted into the page — and removed the fake automatic reply. Note: message
  history still isn't persisted/shared between the two people chatting (no
  `conversations`/`messages` tables yet) — that's Phase 5. Right now it only proves
  the "who am I chatting with" lookup works correctly.
- **`society.html`**: added the missing Visitors / Complaints / Profile links,
  relabeled "Amenities" to "Events" (bug #12), and wired the header to show the
  real building name + a working logout button.
- New RLS policy (`0004_profiles_peer_visibility.sql`): approved members of the
  same building can now see each other's name/phone — needed for the member
  directory and chat to work for anyone who isn't an admin. Phase 1's RLS only
  allowed seeing your own profile or (if you were an admin) your building's
  members, which would have made `member.html` show blank names for every normal
  resident.
- Bug caught and fixed during testing: every new/changed page in this phase was
  missing the `<script src="js/config.js">` tag before its module script (the same
  mistake Phase 1's `index.html` had, which I'd fixed there but repeated here) —
  found via the in-browser console check, fixed in all 7 files before calling this
  phase done.

### Phase 3 — guard entry, photo, approval, entry/exit (this phase — "the most important phase")

New tables: `gates`, `delivery_companies`, `blocked_people`, `visitors` (repeat-
visitor memory), `daily_help`, `gate_passes` (pre-approval codes), `visits`,
`visit_approvals`, `visit_events`. A trigger (`enforce_visit_status_transition`)
makes illegal jumps — e.g. `rejected` straight to `inside`, or `pending` straight
to `inside` with no approval — impossible at the database level, not just hidden
in the UI; this is what section 17's "the guard cannot allow entry after a
rejection or with no approval" actually rests on. Visitor photos go in a new
private `visitor-photos` Storage bucket, viewable only via short-lived signed
URLs, scoped per-visit (not just per-building) through RLS.

- **`guard.html`** (new): guard home — NEW ENTRY / INSIDE NOW big buttons with live
  counts, and a realtime-updating list of today's activity.
- **`guard-entry.html`** (new): the full flow — visitor type → (delivery company
  picker if relevant) → mobile number with blocked-list warning and repeat-visitor/
  daily-help auto-fill → unit/purpose/people/vehicle → **required** live camera
  photo (falls back to the phone's own camera app if `getUserMedia` is denied) →
  submit → realtime "waiting for approval" screen (rings again at 30s, reveals
  Call Resident/Call Committee at 2 minutes) → instant green/red result the moment
  the resident answers → **ALLOW ENTRY** (only enabled after approval, enforced by
  the DB trigger, not just a disabled button). Also supports scanning/typing a
  pre-approval code, which skips straight to photo + auto-approval.
- **`guard-inside.html`** (new): everyone currently inside, EXIT button, overstay
  highlighting (4h default, 12h for daily help).
- **`visitor-approve.html`** (new): the full-screen alert a resident sees —
  APPROVE / REJECT / LEAVE AT GATE (delivery only) / Call Guard / Video Call
  (stub — real video calling is Phase 5). "First answer is final" is enforced by
  RLS itself: the update policy only matches rows still `pending`, so a second
  responder's update affects 0 rows and sees "already handled" — no
  application-level race handling needed.
- **`js/visit-alerts.js`** (new) + wired into `society.html`: Supabase Realtime
  subscription that redirects a resident straight to `visitor-approve.html` with a
  synthesized ring tone (Web Audio, no audio file needed) the moment a visitor
  arrives for their unit — **while the app is open in the foreground only**. Full
  ringing-when-the-app-is-closed needs push notifications (Firebase), which is
  Phase 4; this is disclosed, not hidden.
- **`visitor.html`**: rewritten off real data. Fixes bug #1 (opens by the visit's
  real database id, never an array index), bug #2 (`waLink`/`telLink` helpers add
  the `+91` prefix correctly), and bug #3 (Approve/Reject now do a real,
  race-safe database update — tapping a pending visitor routes to the same
  `visitor-approve.html` logic rather than a second copy of it). Also adds
  pre-approval code/QR creation and a list of codes you've created, with Revoke.
- **`wings.html`**: added daily-help management per unit (add, block/unblock) —
  visible to building admins for any unit, and to a resident for their own unit.

Known simplifications in this phase (disclosed, not hidden):
- Visitor mobile OTP verification (section 8, explicitly marked "optionally") is
  **not implemented** — it needs a standalone SMS-to-arbitrary-number flow outside
  Supabase Auth's user-login model, which is real backend work I'd rather schedule
  deliberately than bolt on here.
- "Call Guard" rings whichever guard created that specific visit, not "the guard
  currently on shift with failover to the next guard" — that needs `guard_shifts`,
  which is Phase 5 scope.
- The 90-day automatic deletion of visitor photos (section 14) isn't built yet —
  it needs a scheduled job (pg_cron or an Edge Function on a cron trigger). Photos
  are still private/signed-URL-only, just not yet auto-purged. Tell me if you want
  this moved up before Phase 8.
- Offline mode (save an entry on the phone, sync later) is explicitly Phase 8 in
  your own ordering, so it's not attempted here.

### Phase 4 — push notifications, pre-approval/delivery/daily-help refinements (this phase)

New tables: `device_tokens` (FCM registration tokens, RLS: own rows only — the
Edge Function reads across all of them using the service-role key, which is
exactly why Edge Functions exist) and `delivery_preapprovals` ("expecting a
delivery from X for the next N hours", section 9).

- **`supabase/functions/send-push`** (new, deployed and ACTIVE): sends real push
  notifications via FCM's HTTP v1 API. Deliberately hand-rolls the service-account
  OAuth2 token exchange with Web Crypto (RS256 JWT signing) instead of depending
  on `firebase-admin`, which has patchy reliability in Deno's edge runtime — this
  is more code but has zero dependency risk. Returns a soft "not configured yet"
  response instead of erroring when the `FCM_SERVICE_ACCOUNT_JSON` secret isn't
  set, so every caller can invoke it unconditionally.
- **`js/push.js`** + **`firebase-messaging-sw.js`** (new): client-side permission
  request, FCM token registration into `device_tokens`, and the background
  service worker that actually shows a notification when the app/tab is closed.
  Both check for Firebase config and no-op quietly if it's missing — nothing
  else in the app depends on push being configured.
- **`guard-entry.html`**: now calls the push pipeline at three points — a new
  pending visit notifies the unit's members, the 2-minute no-response escalation
  notifies building admins/committee (approximating "alert backup contacts" from
  section 8, since there's no separate backup-contact list), and a matched
  delivery pre-approval sends an informational "your delivery has arrived"
  notification instead of ringing. Also now enforces `daily_help.allowed_from`/
  `allowed_to` — outside that window, a standing pass falls back to a normal ring
  for manual approval instead of silently auto-approving.
- **`visitor.html`**: new "Deliveries" tab — pick a company and a 1–4 hour
  window, and `guard-entry.html` will auto-approve that company's delivery
  without ringing anyone.
- **`wings.html`**: daily-help chips now have a "view attendance" icon showing
  their recent entry/exit history from the `visits` table.
- **`society.html`**: an "Enable notifications" banner, shown only once Firebase
  is actually configured (so it never confuses anyone while push isn't live yet).

**I cannot create the Firebase project for you** — that's a real external account
only you can create. Here's exactly what to do, and what to hand back to me:

1. Go to https://console.firebase.google.com → Add project (free, no billing
   required for Cloud Messaging).
2. Inside the project: **Build → Cloud Messaging** — no action needed, it's
   enabled by default.
3. **Project settings (gear icon) → General → Your apps → Add app → Web**. Register
   a web app (any nickname). Copy the `firebaseConfig` object it shows you
   (apiKey, authDomain, projectId, storageBucket, messagingSenderId, appId) —
   these are **public**, paste them to me directly or drop them in `.env.example`
   format and I'll wire them into `js/config.js` / Vercel env vars.
4. **Project settings → Cloud Messaging → Web configuration → Web Push
   certificates → Generate key pair**. Copy the key — this is the VAPID key,
   also public, send it the same way.
5. **Project settings → Service accounts → Generate new private key**. This
   downloads a JSON file — this one IS a secret. Do **not** paste its contents
   into chat. Instead, either:
   - Run `supabase secrets set FCM_SERVICE_ACCOUNT_JSON="$(cat path/to/file.json)" --project-ref eutctstqmwzbxjgbbyba` yourself, or
   - Paste the JSON directly into the Supabase dashboard: your project →
     Edge Functions → send-push → Secrets.

   Either way, just tell me once it's set — I don't need to see the value.

### Phase 5 — chat, voice/video calls (LiveKit), SOS (this phase)

New tables: `guard_shifts`, `conversations` (one row per unordered pair of people,
enforced via a `member_a < member_b` check constraint instead of needing mirrored
rows), `messages`, `calls`, `sos_alerts` (not in section 13's minimum list, but
the SOS feature needs an audit trail and a resolve workflow, so it earned one).
New private Storage bucket `chat-photos` for image attachments, scoped to
conversation participants the same way `visitor-photos` is scoped to a building.

- **`supabase/functions/livekit-token`** (new, deployed and ACTIVE): mints a
  LiveKit room token server-side (hand-rolled HS256 JWT via Web Crypto — same
  dependency-avoidance reasoning as `send-push`'s FCM token exchange), and
  verifies the requester is actually the caller or callee of that `calls` row
  first. This is the "create call tokens only on the server" requirement from
  section 2 — the LiveKit API secret never reaches the browser.
- **`chat.html`**: fully rewritten from Phase 2's read-only stub into real
  persisted 1:1 messaging — history, realtime delivery, sent/delivered/read
  ticks, photo attachments, and call buttons. `js/messaging.js` (new) holds the
  shared find-or-create-conversation and start-a-call logic used by both this
  page and `message.html`.
- **`message.html`**: rewritten off real contacts (on-duty guard, admin,
  committee) instead of a hardcoded list sharing one chat — this is exactly
  bug #6. Adds a **CALL GATE** button that calls whichever guard clocked in
  first; if unanswered, `call.html` offers "try next guard" through the
  remaining on-duty list, then falls back to a plain phone call — section 10's
  "reach the guard on shift, not one fixed person" is approximated this way
  rather than a fully automatic cascading dialer (disclosed simplification).
- **`call.html`** (new): LiveKit-powered voice/video — incoming-call screen with
  accept/decline, outgoing ringing state with a 20s timeout, connected view with
  mute/camera/hangup, and a calls-table log (caller, callee, times, duration) —
  no recording of any kind, matching section 10 exactly.
- **`js/call-alerts.js`** (new) + wired into `society.html` and `guard.html`:
  realtime redirect to the incoming-call screen, mirroring `visit-alerts.js`.
- **`guard.html`**: Start/End Shift controls with an optional handover note —
  this is what "the guard currently on shift" actually means for Call Gate
  routing to work.
- **`society.html`**: SOS button — confirms, then creates a `sos_alerts` row and
  pushes every on-duty-relevant guard/admin/committee member with the unit
  number, plus always-visible 112/108/100/101 dial buttons.

**I cannot create the LiveKit account for you.** Unlike Firebase, none of these
three values are used client-side at all — the `livekit-token` Edge Function
reads all of them server-side and only ever sends the browser a short-lived
per-call token, so all three go straight into Supabase secrets, never through
chat or into `js/config.js`:
1. Go to https://cloud.livekit.io → sign up (free tier is generous for testing).
2. Create a project. Its **Project Settings** page shows a **WebSocket URL**
   (`wss://your-project.livekit.cloud`) and a default **API Key** + **API
   Secret**.
3. Set all three as Edge Function secrets — `supabase secrets set
   LIVEKIT_URL="wss://..." LIVEKIT_API_KEY="..." LIVEKIT_API_SECRET="..."
   --project-ref eutctstqmwzbxjgbbyba`, or the Supabase dashboard's Edge
   Function secrets screen. Tell me once they're set — I don't need the values.

### Phase 6 — service requests, vendors, scheduled maintenance (this phase)

New tables: `service_categories` (admin-editable, mirrors `delivery_companies`'
pattern), `vendors`, `service_requests` (with a `ticket_seq` identity column —
tickets display as `SR-00001` etc.), `service_updates` (the timeline: both
status-change log entries and free-text comments in one chronological thread),
`maintenance_schedules`, `maintenance_logs`. New private `service-photos`
bucket for complaint/completion photos. A status-transition trigger
(`enforce_service_request_transition`) enforces the exact flow from section 11 —
open → assigned → accepted → on the way → in progress → completed → confirmed/
reopened — at the database level, same pattern as the visits trigger from
Phase 3. A second trigger (`auto_create_vendor_gate_pass`) automatically creates
a one-time gate pre-approval for the vendor's phone/name the moment they're
assigned to a unit-specific request — section 11's "create a gate pre-approval
for that vendor automatically."

- **`complaint.html`**: rewritten off real data per your file table ("Complaints,
  extended into service requests") — category picker, priority, preferred time,
  optional photo, and a real history list instead of the old mock array. Clicking
  a request opens `service-details.html` for the full ticket.
- **`service-details.html`** (new): the shared ticket page for every role.
  Timeline with photos and comments, call/chat to whichever party is relevant,
  and role-aware actions — admin assigns a vendor or cancels; the assigned
  vendor accepts → on the way → in progress → **completed (photo + cost
  required)**; the resident who filed it confirms with a star rating or
  reopens. Every transition is logged to the timeline and triggers a
  best-effort push notification to the other party.
- **`service.html`** (new): admin's view across the whole building — all
  requests with status filters, vendor management (add vendor, **link a
  vendor's user account** so their job list can find them — without this link
  a vendor who signs up would never see their jobs, so I built it as part of
  this phase rather than leaving it as a gap), and scheduled maintenance
  (lift/borewell/generator/water tank/fire equipment) with due-soon
  highlighting and "Mark Serviced."
- **`vendor.html`** (new): the vendor's own job list, filtered to requests
  assigned to their linked account.
- **`admin.html`**: added a Service Requests link.

Disclosed simplifications: follow-up reminders (section 11: "if the vendor does
not accept, misses the visit time, or the job stays open too long") are
**reactive**, not proactive — `service.html`/`vendor.html` would need a
due-soon/overdue badge computed from building-configurable SLA hours, but I
didn't build an admin settings UI for those thresholds or a scheduled job to
push-notify automatically; this is the same category of gap as the Phase 3
photo-retention cron. Tell me if you want either prioritized before Phase 8.

### Phase 7 — bills, notices, polls, events, forum, profile, rentals (this phase)

New tables: `bills`, `payments`, `notices` + `notice_responses` (one unified
table for notices/polls/acknowledgments/forms, matching your original mock's
`type` field design), `events` + `event_bookings` (with a seat-limit trigger),
`forum_posts`/`forum_comments`/`forum_likes`, `family_members`, `pets`,
`rental_agreements`, plus `units.occupancy_status` and `profiles.email`. This
phase fixes bugs #7–#11 — "Pay" and "Download Receipt" were fake, polls didn't
save votes, forum posts from `forum.html` never existed in
`forum-details.html`, and `event.html`/`event-book.html` kept separate copies
of the same data, all previously.

- **`bill.html`**: real bills scoped per unit. Paying shows a UPI QR code (built
  from a VPA stored in `buildings.settings` — seeded for the sample building,
  no admin settings UI for it yet) and lets the resident submit a transaction
  reference; the bill sits at `awaiting_confirmation` until the admin
  (treasurer) confirms or rejects it. Paid bills get a **real PDF receipt**
  (jsPDF, generated client-side, no backend needed). Admin can create bills for
  one unit or all units at once.
- **`notification.html`**: admin creates notices/polls/acknowledgments/forms;
  residents mark read, vote, acknowledge, or submit a form response — all
  persisted. "One vote per unit" for polls is enforced by a partial unique
  index (`notice_responses_one_vote_per_unit`), not just the UI, so it holds
  even under a race between two people in the same unit voting at once.
- **`event.html` / `event-book.html`**: both now read the same `events` /
  `event_bookings` tables — a booking made from either page is immediately
  visible from the other. A trigger enforces the seat limit at the database
  level (rejects an insert that would overbook), not just a client-side check.
  I also corrected a scoping decision from the Phase 1 schema while building
  this: `event_bookings` originally only let the admin and the booker see a
  booking, but your original design shows a public "who's attending" list —
  fixed via a follow-up migration before building the pages.
- **`forum.html` / `forum-details.html`**: real posts, likes (toggle,
  database-enforced one-per-person via a unique constraint), and comments.
- **`profile.html`**: family members and pets get full add/edit/delete,
  persisted. Daily help and vehicles already had dedicated management pages
  (`wings.html`, `vehicle.html` from earlier phases) — rather than duplicating
  that CRUD a third time, profile.html shows a read-only summary with a link to
  each. Occupancy status is now the single canonical value `rented` everywhere
  (bug #8) — editing it here is what unlocks `rental.html`'s "Manage Tenant
  Details" link.
- **`rental.html`**: real `rental_agreements` (tenant name/phone, start/end
  dates, rent, deposit) plus the same family/pets/vehicles/daily-help sections
  as profile.html, for a unit marked rented.

Disclosed simplification: family members and pets don't support photo uploads
(the original mockup had an upload UI, but it wasn't part of the bug list and
would have meant a third Storage bucket for comparatively low value) — they're
fully functional otherwise, just avatar-initials only, consistent with how
members are shown everywhere else in the app.

### Phase 8 — admin reports, offline guard mode, i18n expansion, Android wrapping (this phase)

- **`reports.html`** (new, admin/committee/super_admin only): today's visitors,
  inside-now count, rejected count, average approval time (computed client-side
  from `responded_at - created_at`), deliveries-by-company breakdown, open
  service requests, and unpaid bills — all filterable by date range, unit, visit
  type, and guard. Export to Excel (`xlsx`, 3 sheets: Summary/Deliveries/Visits)
  or PDF (`jspdf`), both generated client-side, no backend needed. Linked from
  `admin.html`'s menu grid.
- **Offline guard mode** (`js/offline-queue.js`, wired into `guard-entry.html`):
  if the guard has no connection when submitting a visitor entry, the photo and
  form data are saved to IndexedDB on the device instead of failing. A banner on
  `guard.html` shows the queued count with a "Sync Now" button; queued entries
  also auto-sync on the browser's `online` event. The offline branch makes
  **zero network calls** (not even `supabase.auth.getUser()`) so it can't hang
  waiting on a dead connection — the guard's profile id is cached from
  `getSession()` at page load instead. Synced entries land as normal
  `status: 'pending'` visits once back online; **approval still requires a
  phone call while offline**, exactly as scoped in the original spec — the app
  can't ring the resident until the entry syncs.
- **Language expansion**: `lang/en.json` / `gu.json` / `hi.json` grew from the
  login-screen-only set to ~96 keys each, and `data-i18n`/`data-i18n-placeholder`
  wiring + `initI18n()` were added to the 6 highest-traffic daily-use pages:
  `society.html`, `guard.html`, `guard-entry.html`, `guard-inside.html`,
  `visitor-approve.html`, `visitor.html`. **Disclosed scope limit**: the
  remaining ~21 pages (bill, complaint, forum, profile, rental, etc.) are still
  English-only in their markup — translating all of them was a deliberate cut to
  ship this phase, not an oversight. The Gujarati and Hindi strings were written
  by me and have **not been reviewed by a native speaker** — please have someone
  sanity-check them before relying on this for real residents. A few dynamic
  status strings (e.g. "Ringing again...", "Already inside") were left
  untranslated too, same reasoning.
- **Android app wrapping (Capacitor)**: `package.json`, `capacitor.config.json`,
  and `android/` (a real native Android Studio project) are now in the repo.
  Because this app has no build step and Capacitor has no built-in ignore file
  (unlike Vercel, which just hosts the repo root), `scripts/sync-capacitor-www.js`
  copies only the real web assets (`*.html` minus the two "do not use" mockup
  duplicates, `css/`, `js/`, `lang/`, the FCM service worker) into a generated
  `www/` folder, which is what `capacitor.config.json`'s `webDir` actually points
  at — this keeps `node_modules/`, `.git/`, `supabase/`, and `android/` itself
  out of the APK. Run `npm run cap:sync` any time you change web files and want
  them reflected in the Android project. See "Building the Android app" below
  for what you still need to do on your machine to actually produce an APK — I
  could not do that part here (no Android SDK in this environment, by design —
  Android builds are a local/CI concern, not something this chat session hosts).

Disclosed gap found while scoping this phase, **not yet built**: there is still
no `manifest.json`, app icons, or an app-shell service worker, so the web app is
not yet an installable PWA (the Capacitor Android wrapper above is a separate,
already-working path to a mobile app; the "Add to Home Screen" browser-install
path from the original spec is not). Tell me if you want that built next — it's
a small, self-contained addition (a manifest file, a few icon sizes, one
`<link rel="manifest">` tag per page, and a caching service worker) that doesn't
depend on anything else in this phase.

The 90-day visitor-photo retention cron (section 14) and SLA-based
service-request reminders (Phase 6) remain unscheduled background jobs — same
category as before, batched here as one decision for you.

## Running it locally

No build step is required for local dev (the Supabase client loads from a CDN as
an ES module). Serve the folder with any static file server, e.g.:

```
npx serve .
```

Then open the printed URL. `js/config.js` already points at the live `smartgate`
Supabase project, so login works immediately — once phone auth is configured (next
section).

## Required manual step before you can log in: configure phone OTP delivery

I cannot do this part for you — it's a setting in your Supabase dashboard, not
something the API/CLI tools expose:

1. Open the `smartgate` project at https://supabase.com/dashboard/project/eutctstqmwzbxjgbbyba
2. Go to **Authentication → Sign In / Providers → Phone**.
3. For real SMS delivery you need an SMS provider account (Twilio, or another
   provider Supabase supports) — this is a **paid service**, and a decision only
   you can make. Tell me which one you want and I'll wire it into later phases
   (OTP-verified delivery check-in, etc.).
4. For development *right now*, without any paid account: in that same Phone
   settings screen, add a **Test OTP number** (e.g. your own number mapped to a
   fixed code like `123456`). Test numbers work end-to-end in the app with zero
   SMS cost, which is what I'd use to verify this phase with you.

## Testing Phase 1

1. Configure a test OTP number as above (or a real provider).
2. Open the app, enter that phone number, enter the fixed test code.
3. You'll land on **"No building linked yet"** — correct, because your new account
   isn't a member of Sunrise Residency yet. Confirms RLS and the approval gate both
   work: a brand-new user sees nothing until added.
4. To make yourself a super admin (so you can see everything in later phases) or an
   approved admin of the sample building, run one of these in the Supabase SQL
   editor after your first login (replace the phone number):

   ```sql
   -- Option A: make yourself a super admin
   update public.profiles set is_super_admin = true
   where phone = '+919876500000';

   -- Option B: make yourself an approved admin of the sample building
   insert into public.building_members (building_id, profile_id, role, status, approved_at)
   select '00000000-0000-0000-0000-000000000001', id, 'admin', 'approved', now()
   from public.profiles where phone = '+919876500000';
   ```
5. Refresh — you should now land on the role picker / be routed onward instead of
   the pending/no-building screens.

## Testing Phase 2

You'll want two accounts to see the full flow: one admin (yourself, via the SQL
above) and one regular member, so you can see the approval gate from both sides.
Easiest with two test OTP numbers, or two browser profiles:

1. **As the admin**: log in, you should land on `admin.html` showing the Sunrise
   Residency building name and an empty "Pending Approvals" list.
2. **As a second account**: log in with a different test phone number. You'll land
   on "No building linked yet" — there's no self-serve "join a building" flow yet
   (that wasn't in Phase 2's scope), so request access directly from the SQL
   editor instead, as a pending tenant:
   ```sql
   insert into public.building_members (building_id, profile_id, role, status)
   select '00000000-0000-0000-0000-000000000001', id, 'tenant', 'pending'
   from public.profiles where phone = '+91<second number>';
   ```
3. **Back as the admin**: refresh `admin.html` — the second account now appears
   under Pending Approvals with their real phone number. Click Approve.
4. **As the second account**: refresh — they're routed to `society.html` showing
   the real "Sunrise Residency" name and a working logout button.
5. **Assign them to a unit**: as the admin, open Wings/Block, pick a unit under any
   block, tap the person-plus icon, search for the member by name/phone, choose a
   relation, and assign. They now appear in that unit on the directory.
6. **Member directory**: open `member.html` as either account — the assigned
   member now shows up with a real name, real phone (call button works), block
   filter tabs match the real blocks, and the message icon opens `chat.html` with
   their real name loaded (not a hardcoded "Ramesh S. Shah").
7. **Vehicles**: open `vehicle.html` as the assigned member, add a vehicle — it
   should appear immediately and survive a refresh.
8. **Manage address**: open `manage-address.html` as the assigned member — their
   unit shows up; if you assign them to a second unit, they can switch which one
   is primary.

## Testing Phase 3

You need both a **guard** and the **resident** of the unit the guard picks, ideally
in two browser windows/profiles so you can watch the realtime round-trip. A camera
(webcam or phone) is required for the photo step — `getUserMedia` needs either
`localhost` or HTTPS to work, which `npx serve` on localhost satisfies.

1. Make yourself (or a third test account) an approved guard:
   ```sql
   insert into public.building_members (building_id, profile_id, role, status, approved_at)
   select '00000000-0000-0000-0000-000000000001', id, 'guard', 'approved', now()
   from public.profiles where phone = '+91<guard number>';
   ```
2. **As the guard**: log in, land on `guard.html`. Tap NEW ENTRY → pick a type
   (try "Delivery" to see the company buttons) → enter a phone number → fill in
   name and pick a unit that has the resident assigned to it from Phase 2 → Next →
   allow camera access and capture a photo → Send Request. You should land on a
   pulsing "Waiting for approval..." screen.
3. **As the resident** (the unit you picked): if `society.html` is open in the
   other window, you should be redirected to a full-screen dark alert with the
   photo, name, type, and Approve/Reject buttons within a second or two, with a
   ring tone playing. Tap **APPROVE**.
4. **Back as the guard**: the waiting screen should flip to green "APPROVED"
   within a second or two, with no page refresh. Tap **ALLOW ENTRY**.
5. Go to `guard-inside.html` — the visitor should now be listed. Tap **EXIT** to
   close it out.
6. **Race condition check**: create a second entry, and from two browser tabs as
   the resident, try tapping Approve in one and Reject in the other at nearly the
   same time — only the first should succeed; the second should show
   "Already handled".
7. **Blocked list**: add a phone number to `blocked_people` via SQL (or build an
   admin UI for it later), then start a new entry with that number — a red
   warning should appear after the phone field loses focus.
8. **Pre-approval**: as the resident, open `visitor.html` → the "+" button →
   generate a code. As the guard, start a new entry, tap "Have a pre-approval
   code instead?", enter it — it should skip straight to the photo step and
   auto-approve on submit.

## Testing Phase 4

Without Firebase configured yet, you can still test everything except the actual
push delivery:

1. **Delivery pre-approval**: as the resident, `visitor.html` → Deliveries tab →
   "+" → pick a unit, a company, "2 hours" → Save. As the guard, start a new
   entry, pick Delivery, pick the same company, pick the same unit — you should
   see a toast "Resident is expecting a ... delivery" and it auto-approves on
   submit without ringing anyone.
2. **Daily help allowed hours**: give a daily-help record (via `wings.html`) an
   `allowed_from`/`allowed_to` window that does NOT include the current time.
   Start a guard entry as Daily Help with that phone number — you should see the
   "outside allowed hours" warning and it should ring for approval instead of
   auto-approving.
3. **Attendance**: in `wings.html`, click the clock icon on a daily-help chip —
   it should list that helper's past visits.
4. Once you've completed the Firebase steps above and told me the secret is set,
   tell me and I'll walk through enabling notifications on `society.html` and
   confirm a real push arrives with the app closed.

## Testing Phase 5

Chat works fully right now. Calls need the LiveKit secrets set first (see
above) — until then, starting a call will show "LiveKit is not configured on
the server yet." instead of connecting, which is the expected soft failure.

1. **Chat**: as one account, open `member.html` → message icon on another
   member → send text and a photo. As that other account, open `message.html`
   or revisit the conversation — messages should appear in realtime, and the
   sender should see their tick change from single (sent) to double (delivered)
   to double-blue (read) as the other side receives/opens it.
2. **Guard shift**: as the guard, `guard.html` → Start Shift. `message.html`'s
   "CALL GATE" button subtitle should now name that guard.
3. **Calls** (once LiveKit secrets are set): as a resident, `message.html` →
   tap the phone icon on the guard's contact row. As the guard (second
   browser/profile), you should land on an incoming-call screen with a ring
   tone within a second or two. Accept — both sides should connect to live
   audio. Try a video call the same way and confirm both camera previews show.
4. **Call Gate fallback**: start a Call Gate call and don't answer it anywhere
   — after 20 seconds the caller should see "No answer" with either a "Try next
   guard" button (if more than one guard is on duty) or a "Call via phone
   instead" link.
5. **SOS**: as a resident with a linked unit, `society.html` → SOS button →
   confirm. Guards/admin should receive a push (once Firebase is configured) and
   the alert should be visible via a query on `sos_alerts` in the SQL editor in
   the meantime.

## Testing Phase 6

1. **File a request**: as a resident, `complaint.html` → pick a category, describe
   the issue, attach a photo, submit. It should appear in your history with a
   real ticket number.
2. **Add + link a vendor**: as the admin, `admin.html` → Service Requests →
   Vendors tab → Add Vendor (name, phone, pick categories). To let the vendor use
   `vendor.html`, they first need their own approved account:
   ```sql
   insert into public.building_members (building_id, profile_id, role, status, approved_at)
   select '00000000-0000-0000-0000-000000000001', id, 'vendor', 'approved', now()
   from public.profiles where phone = '+91<vendor number>';
   ```
   Then back in the Vendors tab, tap "Link Account" on that vendor row and
   search/select them.
3. **Assign**: as the admin, open the request from step 1 → Assign Vendor → pick
   the vendor. Check `gate_passes` in the SQL editor — a one-time code should
   have been auto-created for that vendor/unit.
4. **Work the ticket**: as the vendor, `vendor.html` → open the job → Accept →
   On My Way → Start Work → Mark Completed (cost + required photo). As the
   resident, open the same ticket → Confirm & Rate (or Reopen to send it back).
5. **Maintenance**: as the admin, Maintenance tab → Add Schedule with a near-term
   due date — it should highlight as due-soon. Tap Mark Serviced and confirm the
   due date rolls forward by the configured interval.

## Testing Phase 7

1. **Bills**: as the admin, `bill.html` → "+" → create a bill for one unit. As
   that unit's resident, open it → a UPI QR code should render → submit any
   transaction reference → status flips to "awaiting confirmation". Back as the
   admin, confirm it in Pending Confirmations → the resident's bill should show
   "paid" with a working Download Receipt (PDF) button.
2. **Notices/polls**: as the admin, `notification.html` → "+" → create a Poll
   with 2+ options. As a resident, vote — then try voting again from a second
   account in the **same unit** (e.g. a family member) and confirm it's
   rejected as already voted.
3. **Events**: as the admin, `event.html` → create an event with a seat limit
   of 1. As a resident, book 1 seat from `event-book.html`. As a second
   account, try booking — it should be rejected as fully booked, and both
   accounts should see the same booking list.
4. **Forum**: post from `forum.html`, open it from a second account via
   `forum-details.html`, like it and add a comment — refresh `forum.html` and
   confirm the comment count updated there too.
5. **Profile/rental**: as a resident, `profile.html` → add a family member and
   a pet → refresh and confirm they persist. Change Occupancy Status to
   "Rented" → the "Manage Tenant Details" link should appear → fill in
   `rental.html`'s tenant form → save → confirm it persists on reload.

## Testing Phase 8

1. **Reports**: log in as admin/committee → `admin.html` → "Reports" tile. Change
   the date range and unit filter and confirm the numbers update. Click
   "Export Excel" and "Export PDF" and confirm both files download and open.
2. **Offline guard mode**: open `guard-entry.html` as a guard, then turn off
   your device's Wi-Fi/data (or use Chrome DevTools' Network → Offline). Complete
   a visitor entry through the photo step and submit — you should land on a
   "Saved on this phone — no connection" screen, not an error. Go back online;
   within a few seconds (or by tapping "Sync Now" on `guard.html`) the entry
   should upload and appear as a normal pending visit for the resident to approve.
3. **Language switch**: on `index.html`, switch to ગુજરાતી or हिन्दी, then
   log in and visit `society.html`, `guard.html` (as a guard), `guard-entry.html`,
   `guard-inside.html`, `visitor.html`, and a `visitor-approve.html` link from a
   push notification — labels, buttons, and visitor-type names should all be in
   the selected language. Other pages will still be in English — that's the
   disclosed scope limit above, not a bug.
4. **Android build** — see "Building the Android app" below; this part needs
   Android Studio on your machine, I can't run it from here.

## Building the Android app

This repo now has everything Capacitor needs, but actually producing an APK
needs tools installed on **your** machine — I don't have an Android SDK
available in this environment to do it for you.

1. Install [Android Studio](https://developer.android.com/studio) (it bundles
   the Android SDK, emulator, and Gradle).
2. In this project folder, run:
   ```
   npm install
   npm run cap:sync
   npm run cap:open:android
   ```
   The last command opens the `android/` folder in Android Studio. Let it finish
   its first Gradle sync (can take several minutes the first time).
3. Pick a device: either create a Virtual Device (AVD) in Android Studio's
   Device Manager, or plug in a real phone with USB debugging enabled.
4. Click the green Run ▶ button. SmartGate should install and open on the
   device/emulator, loading the same pages you've been testing in the browser.
5. Whenever you change any `.html`/`.css`/`.js`/`lang/*.json` file, re-run
   `npm run cap:sync` before building again — Android Studio does not see your
   edits until that copies them into the native project.
6. This is a debug build for your own testing. Publishing to the Play Store
   needs a signed release build and a $25 one-time Google Play Developer
   account — a later step, not needed just to try the app yourself.

## Accounts/keys needed

| Phase | Service | Why | Cost | Status |
|---|---|---|---|---|
| 1 | SMS provider for Phone Auth (or test numbers) | Deliver real login OTPs | Pay-as-you-go once you pick one | Still needed |
| 4 | Firebase project (Cloud Messaging) | Push notifications so visitor alerts ring when the app is closed | Free | **Needed** — see "Testing Phase 4" above |
| 5 (now) | LiveKit account | Voice/video calls (gate ↔ resident) | Free tier, then usage-based | **Needed now** — see "Testing Phase 5" above |
| 8 (now) | Android Studio (free) on your machine | Build/run the Android app — scaffolding is done, building the APK is a local step | Free | **Needed now** — see "Building the Android app" above |
| 8/later | Google Play Developer account ($25 one-time) / Apple Developer ($99/yr) | Publish to Play Store / App Store; iOS wrapping hasn't been scaffolded yet | Paid | Not needed yet |
| 12+ (future) | Razorpay | Real online bill payments (UPI/QR flow ships first, this is optional later) | Pay-as-you-go | Not needed yet |

I'll flag each of these again, with exact setup steps, when its phase starts —
nothing above is needed to keep going right now.

## Environment variables

See `.env.example`. `SUPABASE_URL` / `SUPABASE_PUBLISHABLE_KEY` are public values
(not secrets — Row Level Security is what actually protects data) and are already
baked into `js/config.js` for local dev. On Vercel, set them as project environment
variables and `scripts/generate-config.js` (the build command) regenerates
`js/config.js` at deploy time — useful if you ever want a separate
staging/production Supabase project.
