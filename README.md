# OpenCode on GitHub, paired to your iPhone

Two ways to get a free Linux machine running the real OpenCode server
(full agent: bash, git, file editing, free models) and connect the iOS
app to it with a pairing link. No PC needed.

## Option A: Codespaces (recommended)

GitHub's own interactive dev machines. Personal Free accounts include
120 core-hours/month = **60 hours/month on the 2-core machine**, plus
15 GB-month storage. This is what Codespaces is for, so no terms risk.

1. Put these files in a repo (private is fine) and add a Codespaces
   secret named `OPENCODE_API_KEY` (your OpenCode Console key) in
   GitHub Settings > Codespaces > Secrets, granted to that repo.
2. Open the repo > Code > Codespaces > Create codespace (2-core).
3. In the codespace terminal:
   `bash scripts/start-opencode.sh`
4. It prints a pairing link (one-time, ~5 minutes) plus a manual
   URL + username + password. Open/paste the link in the iOS app.
5. Stop the codespace when done so the free hours last. Files persist
   in the codespace disk between sessions; commit work you care about.

## Option B: GitHub Actions session

A manually-started workflow that installs OpenCode on a runner, logs in
with your key, starts the server, tunnels it, and prints the pairing
link in the run summary. Session ends when the timer runs out
(6-hour hard job limit) and the machine is deleted.

1. **Private repo only.** The run summary contains the pairing link and
   password; in a public repo anyone could take over the session and
   spend your OpenCode balance.
2. Add repository secrets: `OPENCODE_API_KEY` (required),
   `OPENCODE_PASSWORD` (optional; generated and shown in the summary
   if unset).
3. Actions tab > "OpenCode session" > Run workflow > pick minutes.
4. Open the run summary, grab the pairing link fast (expires ~5 min),
   connect from the iOS app. Manual URL+password also shown.
5. Private-repo free minutes: 2,000/month on GitHub Free
   (~33 session-hours). Public repos are unlimited but unsafe here.

**Terms warning:** GitHub restricts hosted runners to activity related
to the repository's software project, and bans using Actions as a
general server / remote desktop / serverless host. A time-boxed session
where the agent works on that repo is development; running it as an
always-on chat server is the kind of use that gets accounts restricted.
Codespaces (Option A) has no such problem.

## Security notes

- The pairing link and password give full agent control, including bash
  on that machine and spending your OpenCode balance. Treat them like
  keys. Pairing links are one-time and expire in ~5 minutes.
- The tunnel URL is public; the OpenCode password is what protects it.
  Never run the server without a password.
- Everything on the runner is deleted at session end. Commit/push work
  from inside the session (the workflow grants contents:write) or it
  is gone. Codespaces keep their disk until deleted.
