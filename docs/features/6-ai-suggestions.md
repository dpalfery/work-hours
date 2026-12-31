---
id: features/6-ai-suggestions
title: 6. AI suggestions for unclear time
doc-type: requirements
status: draft
component: HoursEngine
owner: 'dave'
last-reviewed: 2026-12-31
---

# 6. AI suggestions for unclear time

**Status:** Planned, decisions made. Needs 5.

## How signals are ranked today

All by fixed rules in `Sources/HoursEngine`; no AI. The day is cut into 5-minute slots, and the first of these that fits decides the slot:

| Order | Signal | Confidence |
|---|---|---|
| 1 | Call transcript | High |
| 2 | Meeting in the journal | Medium |
| 3 | Activity: commits and prompts, then saved files, then git actions, then web visits and shared files | High with two kinds of signal, else medium; low for only visits and shared files |
| 4 | End of a recording that ran on | Low, only when someone was at the Mac |
| 5 | Planned meeting | Low, only when someone was at the Mac |
| 6 | At the Mac, nothing else known | No project; review in working hours |

App use shows that someone was there; activity on a Mac nobody was using does not count. Automated agent activity never adds time.
The user's corrections beat everything, then rules and codes place the time.

## Where fixed rules are weak

- Two projects at once: the stronger kind of signal wins, then the nearest one, whatever the amount of each. A tie between journal meetings is settled by name.
- Meetings and Mac time with no project: the hints are often in a title, or in what came just before and after.
- A recording or note filed under the wrong client is believed.

## Recommendation: rules decide, AI advises

AI does not rank signals or work out hours. Both Macs calculate separately and must agree, a timecard must be explainable, and the same day must
always give the same answer. AI looks only at what the rules could not settle:

1. time in review;
2. close calls, where the engine marks that two projects had nearly equal signals;
3. calls whose title points to another project than their folder.

For each it gives a project from the user's own list, or "not sure", with a one-line reason that names the signals used. The user accepts or
rejects it. **An accepted suggestion becomes an ordinary correction**, so it syncs and never changes by itself. Nothing is accepted automatically.

Plain code comes before AI where it is enough: mark close calls, weigh the amount of activity, and offer a rule or a word after the same correction has been made several times.

## What is sent

Agreed with the owner. The user picks one level per endpoint, starting at Basic, and can see the exact text before the first request:
- **Basic**: times, kinds and counts of signals, app names, project and code names.
- **With titles**: also the titles of calls, meetings, files and pages.

Text of notes, transcripts and prompts is never sent. Titles exist only on the Mac that recorded them, so each Mac suggests for its own signals.

## Done when

Suggestions are measured on days the user has already corrected: how many were right, wrong and "not sure", for Apple's model and for one strong model.
If neither is clearly better than guessing the project before or after, the feature is not shipped.
