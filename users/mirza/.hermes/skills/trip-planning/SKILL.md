---
name: trip-planning
description: Plan trips against USER.md preferences, check calendar conflicts, save itineraries under ~/.hermes/trips/, and produce booking/packing checklists.
---

# Trip Planning Skill

Design practical, low-friction itineraries tailored to Mirza's preferences
and existing schedule.

## Workflow
1. **Read preferences:** Consult `~/.hermes/USER.md` for travel style,
   budget range, preferred airlines/trains, accommodation tastes, and
   loyalty programs.
2. **Check calendar conflicts first:** Verify dates against available
   calendar data before locking in flights, trains, or bookings. Flag any
   overlaps, travel-day squeezes, or deadlines near departure/return.
3. **Build & save the itinerary:** Write a structured plan to
   `~/.hermes/trips/<slug>.md` (lowercase hyphenated slug, e.g.
   `lisbon-2026-09.md`) covering:
   - Overview (dates, route, budget estimate, conflict check result)
   - Day-by-day plan with transit times and key reservations
   - Accommodation & transport options with rationale
   - Backup options for weather or delays
4. **Produce checklists:** Include a concise **Booking Checklist** (with
   deadlines and cancellation flexibility) and a tailored **Packing
   Checklist** (climate, trip length, work gear if applicable).
5. **No unapproved bookings:** Never book travel, pay deposits, or modify
   calendar invites without Mirza's explicit approval.
