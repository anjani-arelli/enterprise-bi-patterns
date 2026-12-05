# Triaging a failed scheduled refresh — in the order I actually check

A scheduled refresh fails and the first message from the business is always
the same: "the dashboard is wrong." It isn't wrong, it's stale — but that
distinction doesn't help anyone at 8 AM. What helps is finding the cause
fast, and the fastest way I've found is to check in this order, because the
cheap checks rule out the common causes first.

## 1. Read the actual error, not the summary

The refresh history page gives you one line; the detailed error is a click
deeper, in the dataset settings or the refresh history detail pane. That
detail is the whole diagnosis most of the time — "credentials expired" and
"query timeout" are different mornings. I copy the exact message into the
incident note before I do anything else, because the paraphrased version I
remember at 10 AM is never as useful.

## 2. Credentials and the gateway

If the error mentions credentials, the gateway, or "couldn't connect," this
is almost always it:

- **The data source credential expired or was changed.** Service account
  passwords rotate, and the person who rotated it doesn't always know a
  Power BI dataset depends on it. Re-enter the credential in the dataset
  settings and trigger a manual refresh — if it goes green, that was the
  whole story.
- **The gateway is down or unreachable.** Check whether the gateway shows
  as online in the admin portal. A gateway machine that was patched and
  rebooted overnight, or a service that didn't come back up, is the
  classic Monday-morning cause.
- **A new data source was added to the model and nobody told the gateway.**
  The dataset refreshes fine in Desktop against the live source, then fails
  in the service because the gateway has no mapping for it.

## 3. The query itself

If credentials and the gateway are fine, the query is the next suspect:

- **Timeouts on a query that used to be fast.** Usually a source table grew
  past a threshold — a fact table crossing a partition boundary, a
  dimension that quietly doubled. The fix is in the query or the model
  (filter earlier, fold the filter, add an index), not in raising the
  timeout and hoping.
- **Query folding broke.** Someone edited a step in Power Query — a custom
  column, a merge, a type change — and the filter that used to push down to
  the source now runs in memory. The refresh that took four minutes now
  takes forty, then times out. Right-click the step and check whether it
  still folds.
- **A column changed upstream.** A renamed column or a changed data type
  in the source breaks the query outright. This is the one the detailed
  error message names directly, which is why step 1 comes first.

## 4. The model and the service

- **The dataset is too big for the capacity it's on.** A model that grew
  past its memory budget fails intermittently — fine on a quiet night,
  failing when the service is busy. Check the model size in the workspace
  and compare it against what the capacity can actually hold.
- **A refresh is still running from the previous schedule.** Overlapping
  refreshes queue up and the second one fails. Check the refresh history
  timestamps before assuming anything is broken.

## What I tell the business while I'm checking

One line, early, before the fix: "The dashboard is showing yesterday's
numbers — the overnight refresh failed and I'm on it." Then a second line
when I know the cause, with a time estimate if I have one. The worst version
of this morning is the one where the business discovers the staleness
themselves, in a meeting, from a number that doesn't match the source
system. A short note at 8:05 beats a perfect explanation at 11.
