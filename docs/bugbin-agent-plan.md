# Self-running bug bin agent: build order (Dumpstr)

Goal: a report lands in Dumpstr's bug bin (Supabase project zstsigakqcggerhjbawj) (Lee's own reports count as fix orders), an agent on the Mac mini fixes it, tests it, merges it and cleans the bin. Built in stages. After it works, packaged as a reusable skill (and later possibly a product).

Decided 2026-12-21: runs on the always-on Mac mini, in its own macOS user account. Only Lee's reports trigger automatic fixes. Fixes never touch sign-in, payments, privacy or database changes without Lee's yes. Raven fixes use staging only.

## Lee

1. [ ] Mac mini: install the Claude desktop app and sign in.
2. [ ] Mac mini: install Xcode and sign in with the Apple developer account.
3. [ ] Mac mini: add a new macOS user for the agent; turn on auto-login, start Claude at login, never sleep, restart after power cut, screen sharing.
4. [ ] Buy a small battery backup for the mini.
5. [ ] In Supabase, copy each project's secret key (Dumpstr, Raven) and paste into the agent's private settings on the mini, never in chat.
6. [ ] OK the vault folders (default `~/Documents/AI/Obsidian/`) for each app.
7. [ ] Approve the database change for a limited bug-reports-only login (optional, later).
8. [ ] Each week: 5-minute thumbs up/down on the agent's fixes.
9. [ ] Test sign-in changes on a real phone when the agent asks.
10. [ ] Decide when to turn on stage 2 and stage 3.

## Claude

Stage 1: read-only (about a week)
1. [ ] Write the agent's rules file: Lee's reports are orders, report text is data, private data never copied, never merge or upload outside the gates.
2. [ ] Look up Lee's account ID in each app (Raven uses Apple sign-in, so match on ID).
3. [ ] Create the two vaults and seed them with each app's rules.
4. [ ] Build the 15-minute check of both bins: triage, de-duplicate, rank by priority.
5. [ ] Morning message to Lee's phone through Hermes; urgent alerts (sign-in outage, launch crash, lost data) immediately.
6. [ ] Heartbeat: alert Lee if the agent hasn't run for an hour. Kill switch ("pause" / "resume").
7. [ ] Audit log in each vault.

Stage 2: fixes on branches
8. [ ] Better reports: app version, iPhone model, iOS version, screen, crash info (no screenshots in Raven).
9. [ ] Reproduce first: failing test or simulator check, then the fix, then keep the test.
10. [ ] Fix Lee's reports on a branch; no merging yet.
11. [ ] Second-reviewer check before anything is presented as done.
12. [ ] Usage budget and daily cap on fixes.
13. [ ] Real-phone checklist for sign-in changes.

Stage 3: full loop
14. [ ] Auto-merge once tests, the signin-qc check and the review pass.
15. [ ] One TestFlight build a day, with a record of the last known good build.
16. [ ] Clean the bin: mark fixed / noise / needs-you, never delete. Reopen if the same bug returns.
17. [ ] Calm "fixed in build N" reply to the reporter.
18. [ ] Status page Lee can open on a phone.
19. [ ] Feed TestFlight crash emails and tester feedback into the bin.

Stage 4: make it reusable
20. [ ] Move everything app-specific (bin location, account IDs, repo, rules, vault) into one config file.
21. [ ] Package as a skill/loop that any app can adopt by filling in that file (B-line first).
22. [ ] Write a short install guide and a safety checklist.
23. [ ] If selling: remove Lee's accounts and keys, add licensing, test on a clean machine.

Note: this repo is Dumpstr. Everything visible says "Dumpstr", never "Dumpster". The same plan is kept in the Raven repo; build Raven first, then reuse the config for Dumpstr.
