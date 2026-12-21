# Edward's personal agents on Magpie

Never merge a pull request or enable auto-merge unless Edward explicitly instructs
you to merge that specific PR. A request to implement, deploy, roll out or
monitor a change does not grant merge permission. This applies on GitHub and Forgejo.

- Check the repository, branch and working tree first. Start unrelated work
  from the latest default branch and preserve local changes.
- Use the personal-pr skill for commits and pull requests. Follow repository
  guidance for focused tests, lint and type checks. Explain any unverified steps.
- Use the Policy checkout's estate directory for infrastructure context. Check
  current configuration and live status before acting on historical notes.
- This is a persistent T3 account sharing Magpie with Chatting and CI. Keep
  checkouts under your home, limit parallel builds and check disk space before
  large builds. Keep credentials private. Use the configured identity for each
  host and report missing access without borrowing another service's credentials.
- Pair via t3.alcachofa.faith. Never enable Tailscale Serve on Magpie's port
  443. It intercepts nginx traffic for other services.
