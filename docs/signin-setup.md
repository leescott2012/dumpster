# Dumpstr sign-in setup (checked 2026-12-15)

Supabase project `zstsigakqcggerhjbawj`. Google Cloud project `dumpster-496804` ("Dumpstr").

| Button | How it works | Status |
|---|---|---|
| Email code | Supabase, 6 digits, custom sender "Dumpstr" | set up 2026-12-01; code emails can land in Yahoo spam |
| Apple | native sheet, entitlement present in signed build 13 | on |
| Google | web sheet through Supabase (pop-up shows a supabase.co address) | works, but should move to a native iOS client |
| Phone | Twilio Verify service "Dumpstr" | no real text ever confirmed |

- The app's bundle name must be "Dumpstr" (system sign-in pop-ups use it).
- Never delete the Google OAuth client "Dumpstr sign-in 3".
- Free plan pauses the project after a week idle, which breaks every button.

Not yet done on a real phone: a completed sign-in with each button on the current build.
