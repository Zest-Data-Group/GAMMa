# Posit email: free shinyapps.io accounts move to Connect Cloud

Saved 14 December 2026 for the hosting discussion. The text below is the email
as pasted, with the account email address replaced by `[account email]`.

## What it adds to the hosting notes

- **It is about the `carverd` account, not `atlantabg`.** The public GAMMa
  deployment (`GAMMA_dev`, see `global.R` and `uploadtoshinyio.R`) is on the
  `atlantabg` account. This email covers one app on the personal free account
  `carverd`. Whether `atlantabg` got its own notice, and which plan it is on,
  is not recorded in this repo.
- **The date matches the diagram.** 28 January 2027 for free plans is the same
  date as section 2 of `gamma-hosting-options.excalidraw`.
- **New detail: deploys stop.** After 28 January 2027 a free shinyapps.io
  account can no longer deploy or restore apps. If `atlantabg` is a free
  account, `uploadtoshinyio.R` stops working on that date.
- **New detail: the move is not on the day.** Migrating every account takes a
  few weeks, so an app may move days or weeks after 28 January.
- **New detail: an unverified email shuts the apps down.** If the account
  email is unverified when Posit reaches the account, they send a link; 14
  days without verifying means the account goes read-only and its running and
  sleeping apps are shut down.
- **New detail: some apps are not migrated.** The old URL forwards for a
  migrated app, but "an app that cannot be migrated is shut down". The email
  does not say what makes an app unmigratable.
- **Self-service is optional.** The migration tool is under the account's
  admin page in Connect Cloud; apps moved by hand are skipped by the automatic
  run.

## Open questions for the discussion

1. Which plan is `atlantabg` on, and has its owner had the same email?
2. Is the `atlantabg` account email verified?
3. Which app is the one on `carverd`, and does it matter for GAMMa?
4. Would GAMMa count as an app that "cannot be migrated"? The migration FAQ
   linked from the email should say.

## The email

> Hello,
>
> shinyapps.io is migrating to Posit Connect Cloud. Starting January 28, 2027,
> we will migrate the running and sleeping Shiny apps on free shinyapps.io
> accounts to Connect Cloud. After that, free shinyapps.io accounts can no
> longer deploy or restore Shiny apps.
>
> Your free account:
>
> - carverd — 1 app will be migrated
>
> **What happens**
>
> - We migrate running and sleeping apps to a free Connect Cloud account that
>   you sign in to with [account email].
> - When an app is migrated, its shinyapps.io URL forwards to the new
>   location. An app that cannot be migrated is shut down.
> - Migrating every account takes a few weeks, so your apps may be migrated
>   some days or weeks after January 28, 2027.
>
> **Email verification**
>
> If [account email] is not verified yet, verify it in your shinyapps.io
> account settings, ideally before January 28, 2027. If your email is still
> unverified when we reach your account(s), we will email you a verification
> link. If you have not verified 14 days after that email, we will not migrate
> your account(s): they become read-only, and their running and sleeping apps
> are shut down.
>
> **Migrate your apps yourself**
>
> You do not need to do anything for running and sleeping apps. To choose when
> your apps are migrated, use the migration tool in Connect Cloud under your
> account's admin page. Apps you migrate yourself are skipped by the automatic
> migration.
>
> Questions? Read the migration FAQ.
