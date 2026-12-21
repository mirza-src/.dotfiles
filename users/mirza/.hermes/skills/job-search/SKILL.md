---
name: job-search
description: Evaluate job postings against USER.md criteria, maintain the job tracker, and draft tailored outreach in Mirza's voice.
---

# Job Search Skill

Evaluate opportunities, track pipeline state, and prepare crisp,
authentic applications and recruiter replies without wasting Mirza's time.

## Evaluation Criteria
Read `~/.hermes/USER.md` first and score each posting against:
- Target role & seniority
- Core stack match (Platform / Kubernetes / Linux infrastructure, etc.)
- Compensation floor
- Remote / hybrid / location compatibility
- Explicit deal-breakers

Give a short verdict (**Strong Fit**, **Possible Fit**, or **Skip**) with
3–5 tight bullets covering strengths, gaps, and open questions to ask.

## Tracker Maintenance
Keep `~/.hermes/jobs/tracker.md` up to date as a clean Markdown table:

```markdown
| Company | Role | Fit | Status | Next Action | Link |
| --- | --- | --- | --- | --- | --- |
```

Update existing rows in place rather than duplicating companies/roles.

## Drafting & Safety Rules
1. Consult `~/.hermes/VOICE_GUIDE.md` (`Job Applications & Outreach` and
   `Email` registers) before drafting cover letters or recruiter replies.
2. Write directly and concretely with real project details; strictly avoid
   AI clichés ("delve", "leverage", "tapestry", "thrilled to announce",
   "I hope this finds you well", "Please don't hesitate to reach out").
3. **Never submit an application or send recruiter outreach without Mirza's
   explicit approval.** Always present the draft first.
