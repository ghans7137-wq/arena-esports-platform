# Arena — esports tournament platform

Arena is a responsive web app for esports community events. It uses Supabase authentication and persistent app data; it does not provide a local demo mode.

## Run it

1. Configure Supabase using the steps below.
2. Open this folder in VS Code and serve `index.html` from the configured localhost/HTTPS origin (for example with the VS Code Live Server extension).

The app requires the backend setup below. It does not work from a `file://` URL or fall back to sample data when Supabase is unavailable.

## What's included

- Signup with player name, Arena username, date of birth, game UID, game, mobile number, player level, email, and password. Supabase sends a one-time SMS code and signup is completed only after the mobile number is verified.
- Email or verified-mobile/password sign-in, player profiles, community tournaments and registrations, practice lobbies, teams, leaderboard, match history, virtual ARC rewards and balances, announcements, and user reports.
- Admin-role-gated console for user profile/email/role/wallet details and match records. Tournament/lobby management, reward configuration, announcements, moderation, and report resolution are also restricted by database policies.
- Free timed browser aim trainer.
- Responsive desktop sidebar and mobile bottom navigation.

If Supabase is missing or unavailable, Arena displays the sign-in/setup page and does not load sample accounts, grant demo roles, or save user data locally.

## Supabase and signup setup

The app includes a Supabase Auth client and database migrations in [`supabase/migrations/`](./supabase/migrations/). Public player-card fields are separated from private email, mobile, date-of-birth, player UID, and level records. Row-level security restricts those private details to the player and authorized admins.

1. Create a Supabase project and enable both **Email** and **Phone** providers under **Authentication → Providers**. Keep email confirmation enabled if you want new email addresses to be confirmed too.
2. Configure an SMS provider in Supabase Auth (for example, Twilio) and test delivery to your target countries. Provider setup, message rates, sender registration, and country restrictions are managed by the provider and Supabase; Arena does not send SMS directly.
3. In Supabase **Authentication → URL Configuration**, set the site URL to your HTTPS deployment or local dev origin (for example `http://127.0.0.1:5500`) and allow that origin.
4. Apply all SQL migration files in timestamp order in the Supabase SQL Editor (or with the Supabase CLI). The initial migration creates the Arena schema and access policies. The player signup migration adds private player details and verified phone storage. The admin directory migration backfills all existing Auth accounts so administrators can list them.
5. Put the Supabase **Project URL** (it looks like `https://<project-ref>.supabase.co`) and its public **publishable/anon key** from **Project Settings → API** in [`backend-config.js`](./backend-config.js). The GitHub Pages website URL is not the Supabase Project URL, and a website URL is not an API key. The publishable/anon key is intended to be visible in browser code; database security comes from row-level security. **Never put a service-role key or account password in this project.**
6. Serve the app from the configured localhost/HTTPS origin. Choose **Create account**, enter the player details, and use the SMS code to verify the phone before account creation. Then sign in with the email or verified mobile number and password. Email confirmation may also be required by your Supabase Auth settings.

The migrations provision `ghans7137@gmail.com` as admin only after that email is verified. Existing confirmed accounts with that address are also handled when the initial migration is applied. New backend wallets have no ledger entries, so their computed balance starts at **0 ARC**. The role is protected against client-side profile updates; admin data access and verified-match insertion are enforced by database policies, not just by the visible dashboard. Players cannot insert match records. Tournament and lobby join RPCs enforce capacity while locking the corresponding row. If changing the designated admin later, update the email condition in the migrations and review the existing profile role from the Supabase SQL Editor.

The signup form requires a player name, unique Arena username, date of birth, game UID, game, E.164 mobile number (including the country code, such as `+919876543210`), player level (1–1,000), email, and password. Phone OTP delivery is rate-limited by Supabase/provider settings; request limits and SMS charges may apply. The verified phone number is synchronized from Supabase Auth and is not editable as ordinary profile data. DOB, UID, level, email, and mobile number are private records and are not included in the public leaderboard.

**Integration boundary:** Supabase backs the Arena app workflows listed above once configured and after the migration is applied. These are Arena community features, not connections to official tournament organizers or game-publisher services. Tournament brackets/results are not published to game publishers, and practice-lobby cards do not create official in-game rooms or share room credentials. ARC is virtual and non-redeemable; no payment, purchase, or cash-out system exists.

ARC is virtual currency only. It has no cash value and cannot be purchased, withdrawn, transferred, redeemed, or wagered. The app has no real-money or gambling flows.

The BGMI and Free Fire lobbies are Arena-side practice coordination cards, not official in-game rooms; they do not launch the games or issue room codes/passwords. The aim trainer runs in the browser and its score does not award ARC. Sponsor spotlights are fictional timed previews used only to demonstrate a possible rewards interface: no actual ad is served, no ad provider receives a view, and no advertising income is earned. Real lobby integrations and advertising require approved providers and a trusted backend with server-side authorization and abuse/fraud controls.

## Technology choice

- **HTML** provides the app shell and semantic structure.
- **CSS** provides the design system and responsive layouts.
- **JavaScript** handles navigation, validation, and the Supabase client integration.
- **Supabase migrations** define persistent data, role provisioning, capacity-safe registration, rewards, phone verification, private player fields, and row-level access policies.

This keeps local development light and easy to open in VS Code. Before production, configure and apply the migration to the intended Supabase project, confirm the authentication URL settings and designated admin email, and test the policies with real player and admin accounts. A future Android release could use a PWA or a native wrapper such as Capacitor after that backend and production security model are in place.
