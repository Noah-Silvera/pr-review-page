# Changelog

Newest first. A line starting with "Action needed:" is something you have to do after
updating; entries without one need nothing from you.

## 0.6.36

- When several review skills report the same problem in different words, the review now combines
  them into one finding instead of showing a card for each. The page shows "found by A + B" on the
  combined finding, and an "also reported by" line for each report that was folded in, with its
  own subject. Only findings on nearby lines of the same file and commit, reported by different
  skills, are considered, and only when Claude judges them to have the same cause and the same fix.

## 0.6.35

- The first session you start after an update now restarts the review page server when it is
  installed as a service and still stamped with an older plugin version, and tells Claude so. It
  also reports a setup or upgrade that is due, once per plugin version, so Claude asks you about
  the new settings at the start of that session instead of waiting for a review command. Neither
  happens in an unattended run. Claude Code has no hook that runs at the moment of `/plugin update`,
  so the restart waits for the next session start.

## 0.6.34

- The pinned review page server is now 0.2.0, which is the build that holds a review request for
  `dispatch.review_settle` before reviewing (0.6.33 added the setting but still pinned 0.1.0, which
  does not know it). Action needed: run `serve restart` after updating so the new server runs.

## 0.6.33

- A review request now has to stand for 30 minutes before the server starts a review for it, so a
  request that is withdrawn within that time starts nothing. Withdrawing it and asking again
  restarts the wait. Change the wait with `config set dispatch.review_settle <seconds>` (0 = no
  wait). Needs the new server build; `serve restart` after updating.

## 0.6.32

- The review page sidebar now lists every open question you asked Claude, including ones asked
  from a finding's Ask box, with a pill for its state: to send, waiting for Claude, or answered
  and not yet resolved. A line under the "Commits and comments" heading counts them by state.
  Resolved questions stay out of the sidebar.
