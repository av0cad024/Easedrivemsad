# EaseDrive

EaseDrive is a two-sided vehicle-rental app for renters and car owners. It includes distinct renter and owner workspaces, email verification and sign-in codes, owner-managed vehicle listings, reservations, booking messages, favorites, notifications, an administrator workspace, reports and CSV export.

## Technology

- ASP.NET Core 10 minimal API and static web frontend
- SQLite, stored in `data/easedrive.db` by default
- Server-side cookie authentication, ASP.NET password hashing, role checks and anti-forgery tokens
- Responsive HTML, CSS and JavaScript frontend

The workspace was empty and Node.js was not installed in the target environment, so this implementation uses the installed .NET platform. Vehicle, user and reservation records are read from SQLite; the browser only keeps a temporary reservation selection during sign-in.

## Prerequisites

- .NET 10 SDK
- Network access for the initial NuGet restore

## Run locally

In PowerShell, from the project directory:

```powershell
$env:EASEDRIVE_ADMIN_EMAIL = 'admin@example.com'
$env:EASEDRIVE_ADMIN_PASSWORD = 'Use-A-Unique-Password-123!'
$env:ASPNETCORE_URLS = 'http://localhost:5080'
dotnet run
```

Open <http://localhost:5080>. On first start, the app creates the `data` folder, applies the SQLite schema, and inserts sample vehicles. It provisions the first administrator only when the database has no administrator and both environment variables are set. Choose a unique password and keep it private. There is no public administrator sign-up.

For local settings, copy `.env.example` to `.env` and edit the values; the application loads `.env` from its project directory, and `.env` is excluded from version control. For deployment, provide the values through the host's environment configuration. Change the sample administrator password before use. The database connection can be changed with `EASEDRIVE_DB`. For a development customer account, set `EASEDRIVE_SEED_CUSTOMER_EMAIL` and `EASEDRIVE_SEED_CUSTOMER_PASSWORD`; the seed runs only in Development and is never enabled by a production environment. Its privacy acceptance remains unset until a real user accepts the notice.

Login and password recovery SMS OTPs are sent through the Supabase Edge Function at `supabase/functions/send-sms-otp`. Set `SMS_PROVIDER_URL`, `SMS_API_TOKEN`, `SMS_SENDER_NAME=EaseDrive`, and `SMS_EDGE_FUNCTION_SECRET` as Supabase Edge Function secrets (the names are listed in `supabase/functions/.env.example`). Set `SUPABASE_URL` and the same generated `SMS_EDGE_FUNCTION_SECRET` in the ASP.NET server environment. Deploy with `supabase functions deploy send-sms-otp`; the function's `verify_jwt=false` setting is intentional because it authenticates the server using the dedicated shared secret. Do not put the Semaphore API token in browser configuration. EaseDrive must be an approved, active sender name in the Semaphore account or Semaphore will reject delivery; check the account's sender names and credit balance if the provider does not accept messages.

Other development SMS notices may use the local dry-run outbox when `SMS_DRY_RUN=true`. In Development, view those previews at `GET /api/dev/sms-outbox`. Password recovery and login OTP delivery always call the Supabase Edge Function and fail if it is not configured or if Semaphore does not accept the message.

## Database and data model

The schema is initialized by `Store.Init()` in `Store.cs` with idempotent `CREATE TABLE IF NOT EXISTS` statements and additive `ALTER TABLE` upgrades. Existing users and reservations are preserved. `db/schema.sql` is the reference schema. The user account additions include privacy acceptance, forced password changes, deactivation metadata and `user_status_history`.

Renter and Car Owner registrations share the `users` table with separate `account_type` values. Accounts select Email OTP or SMS OTP for registration and sign-in. OTPs are hashed, expire after five minutes, allow five attempts, and use a 30-second resend cooldown. Password recovery now uses a six-digit OTP through the selected email or SMS channel; reset codes are purpose-scoped and single-use. Completed rentals support one review from each party. Owner APIs and reservation actions are scoped to the authenticated owner; renter bookings and favorites require the Renter role. Owners can manage their listings, upload up to four compressed listing images, safely disable cars without active reservations, and review booking requests. Renters can search/filter, book, favorite vehicles, exchange reservation messages, and view notifications and GCash reference submissions. A GCash reference is recorded as submitted for manual confirmation; this app does not currently connect to a payment processor or mark transfers as paid automatically. Customer and administrator account management uses the shared `users` table. Admin password resets return a randomly generated temporary password one time; the user must replace it before accessing other APIs. Admin customer search supports name, email or phone and accepts a `page` query parameter (50 records per page). Account deactivation is recorded in both status history and the audit log.

- `users`: customer/admin identity, contact and license details, role, status and sign-in lockout
- `vehicles`: catalog, rate, specifications and lifecycle status
- `reservations`: unique booking reference, date interval, status, rate and total snapshots, remarks and actual handover times
- `history`: reservation status changes
- `blocks`: vehicle unavailable periods
- `audit`: administrative and authentication actions

Foreign keys, unique email and plate constraints, lookup indexes, and parameterized SQL are used. Reservation writes run in an immediate SQLite transaction. Inclusive rental prices use decimal arithmetic and are stored as decimal text to avoid binary floating-point rounding. SQLite stores timestamps in UTC; the interface formats audit times in Philippine Standard Time.

## Main routes

- `/`: public home and vehicle catalog
- `#fleet`: catalog search and filters
- `#my-bookings`: customer reservations and status history
- `#profile`: profile and password management
- `#dashboard`, `#bookings`, `#fleet`, `#customers`, `#schedule`, `#reports`, `#activity`: administrator views
- `/api/vehicles`, `/api/reservations`, `/api/admin/*`: JSON API

Customer reservations are owner-checked by the server. Only Pending, Confirmed and Ongoing reservations hold dates. Booking checks reservations and blocked periods inside the database transaction. Allowed transitions are Pending -> Confirmed/Rejected/Cancelled, Confirmed -> Ongoing/Cancelled, and Ongoing -> Completed. Rejection reasons are required.

## Project structure

```text
Program.cs                       API routes, authentication and middleware
Store.cs                         SQLite schema, seed data and application queries
wwwroot/                         Responsive customer/admin interface
db/schema.sql                    Reference database schema
tests/smoke.ps1                  API smoke and concurrency checks
Properties/launchSettings.json   Local Development profile
```

## Tests and checks

Build with `dotnet build` and run the app with `dotnet run`. The launch profile uses Development locally so HTTP on localhost can use the session cookie. Deploy behind HTTPS so production cookies remain secure.

With the app running, open another PowerShell window, set the same administrator credentials used by the server, and run:

```powershell
$env:EASEDRIVE_ADMIN_EMAIL = 'admin@example.com'
$env:EASEDRIVE_ADMIN_PASSWORD = 'Use-A-Unique-Password-123!'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1
```

The smoke suite checks catalog access, invalid credentials, five-failure lockout, registration validation and duplicate email rejection, admin route protection, customer search/detail/edit, password reset and forced change, deactivation and reactivation, administrative auditing, a 20-request overlapping booking race, inclusive rental days, reservation history, report totals, and CSV export. Session timeout boundary, license-versus-return-date cases, the complete ownership matrix, and browser-level responsive checks remain outside this smoke suite.

## Current limitations

- Seeded car images are remote URLs. The admin form accepts a photo URL; local image upload and file-type/size enforcement are not implemented.
- The schedule can add blocked periods and shows active bookings, but it does not yet include a full calendar grid or a blocked-period history/removal view.
- Reports summarize reservations and completed rental value. Date filter controls and dedicated utilization calculations remain to be added.
- Customer and administrator accounts use forced password changes for temporary credentials. Reset passwords are returned once by the admin endpoint and must be shared through an approved secure channel.
- Admin-created reservations on behalf of a customer and sample customer/reservation records are not included yet.
- Configure the official privacy contact and retention policy before public use. Payments, messaging, and third-party integrations are intentionally out of scope.

The current implementation extends the existing vehicle rental system with customer profile management, account status history, administrator customer detail/edit/status/reset endpoints, and forced temporary-password changes. Run `tests/smoke.ps1` after starting the app to exercise the API and reservation flow. Startup upgrades are additive; back up the SQLite file before deployment as standard operational practice.
