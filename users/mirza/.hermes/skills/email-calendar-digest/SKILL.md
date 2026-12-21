---
name: email-calendar-digest
description: High-signal morning (08:00) and evening (19:00) Hermes Agent digest over Gmail/IMAP and Google Calendar/CalDAV using local-fast/local-balanced (€0) with VOICE_GUIDE-matched draft replies.
---

# Email & Calendar Digest Skill

Consolidate email and calendar activity into a single crisp Hermes Agent
briefing at morning (08:00) and evening (19:00) via the Tailnet LiteLLM
hub (`http://legion:4000/v1`), using credentials provided via runtime
environment variables (never hardcode or persist secrets).

## Data Sources
- **Email (Gmail / IMAP):** Read unread messages, flagged items, and active
  threads since the previous digest.
- **Calendar (Google Calendar / CalDAV):** Check today's remaining schedule,
  tomorrow's early events (on evening runs), and upcoming deadlines.

## Output Categories
Group every noteworthy item into exactly one bucket:
- **Urgent:** Time-sensitive today, travel disruptions, critical alerts, or
  high-stakes messages from key people.
- **Action Needed:** Decisions, confirmations, or tasks requiring Mirza's
  input that are not immediately blocking.
- **Draft Ready:** Threads where a reply is straightforward; include the
  ready-to-review draft directly beneath the summary.
- **Ignorable Noise:** Newsletters, automated notifications, and FYI threads
  collapsed to a single count or one-line mention.

## Highlights to Always Surface
- Calendar conflicts, double-bookings, and tight back-to-back transitions.
- Hard deadlines falling today or tomorrow.
- Unanswered threads older than 48 hours awaiting Mirza's reply.

## Drafting & Safety Rules
1. Run cron triage and summarization on `local-fast` (€0); read
   `~/.hermes/VOICE_GUIDE.md` before drafting any reply and match the
   exact register for the sender and channel using `local-balanced` (€0,
   escalating to `auto-private` only if needed).
2. Avoid AI filler ("I hope this email finds you well", "Certainly!",
   excessive em-dashes).
3. **Never send any email, reply, or calendar invite/response without
   Mirza's explicit approval.** Always present drafts for review first.
