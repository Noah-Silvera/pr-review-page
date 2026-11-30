# lifecycle.rb

`Lifecycle.state(finding:, gh:, check:, viewer:, my_replies:)` puts a finding, or an imported GitHub comment, in one of four states: `draft`, `waiting`, `to_check`, `done`. The page runs the same rule in JS (`lifecycle` in `page/index.html`); both are tested against `test/fixtures/lifecycle.json`, so a change to the rule is a change to the fixture first.

## The rule

- **Done moment**: the latest of `done_at`, `call.at` when the call is `agree`, `dropped_at` when dropped, `resolved_at` when resolved on the page, the `gh` doc's `resolved_at` when resolved on GitHub, and `seen_at` ("Back to handled"). A drop or resolve without a time counts as the epoch.
- **Reopen moment**: the latest of `reopened_at`, the comment itself when someone else wrote it, and any reply from someone other than the viewer.
- **Done** when there is a done moment and no later reopen moment.
- Otherwise someone else's comment (coworker or bot) is `to_check` until the viewer has a posted message later than the latest foreign one (the comment itself or a reply not by the viewer), else `waiting`. A posted message is a `my_replies` entry or a `gh.replies` entry by the viewer; an unposted draft never counts. The page passes posted reply times plus the `reply_finalized_at` of each finalized, undropped reply; an approved but unfinalized reply does not count. The viewer's own finding is `to_check` when a check's head differs from `call.head`, the call is `disagree`, it was reopened after the last call, or someone else replied after the viewer's own last message (their posted comment, a posted page reply or a reply of theirs in `gh.replies`); else `waiting` when posted, else `draft`.

## Writes from the page

Agree `{call: {verdict: agree, at, head}, done_at}`; Disagree `{call: {verdict: disagree, at, head}}`; Mark done `{done_at}`; Reopen `{reopened_at, call: null}`.

## Rules that look like bugs but are not

- **Done stays done when a later push brings a new check.** The check only asks for a call while the finding is not done; Noah reopens it if the new push matters. Otherwise every push would undo every agreement.
- **The viewer's own reply never reopens.** Only someone else can bring a done item back.
- **A GitHub resolve is done, not final.** A later reply from someone else reopens it, so `fix plan`, `fix walk` and `fix record` follow the lifecycle instead of refusing anything resolved on GitHub.
- **"Back to handled" (`seen_at`) is done.** Noah's call (2026-11-24): filing a finding away means she is finished with it, so `fix plan` skips it until someone else replies or she reopens it.
- **Parked and finalized drafts are drafts.** They used to be folded as "handled"; they are not done, only paused.
