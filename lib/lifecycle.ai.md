# lifecycle.rb

`Lifecycle.state(finding:, gh:, check:, viewer:, my_replies:)` puts a finding, or an imported GitHub comment, in one of four states: `draft`, `waiting`, `to_check`, `done`. The page runs the same rule in JS (`lifecycle` in `page/index.html`); both are tested against `test/fixtures/lifecycle.json`, so a change to the rule is a change to the fixture first.

## The rule

- **Done moment**: the latest of `done_at`, `call.at` when the call is `agree`, `dropped_at` when dropped, `resolved_at` when resolved on the page, and the `gh` doc's `resolved_at` when resolved on GitHub. A drop or resolve without a time counts as the epoch.
- **Reopen moment**: the latest of `reopened_at`, the comment itself when someone else wrote it, and any reply from someone other than the viewer.
- **Done** when there is a done moment and no later reopen moment.
- Otherwise someone else's comment is `to_check`. The viewer's own finding is `to_check` when a check's head differs from `call.head`, the call is `disagree`, it was reopened after the last call, or someone else replied after the viewer's own last message (their posted comment or reply, or the legacy `seen_at`); else `waiting` when posted, else `draft`.

## Writes from the page

Agree `{call: {verdict: agree, at, head}, done_at}`; Disagree `{call: {verdict: disagree, at, head}}`; Mark done `{done_at}`; Reopen `{reopened_at, call: null}`.

## Rules that look like bugs but are not

- **Done stays done when a later push brings a new check.** The check only asks for a call while the finding is not done; Noah reopens it if the new push matters. Otherwise every push would undo every agreement.
- **The viewer's own reply never reopens.** Only someone else can bring a done item back.
- **A GitHub resolve is done, not final.** A later reply from someone else reopens it, so `fix plan`, `fix walk` and `fix record` follow the lifecycle instead of refusing anything resolved on GitHub.
- **The legacy `seen_at` ("Back to handled") is not done.** It meant "I read the reply", not "the fix is good", so it only counts as the viewer's last message: the finding is waiting, or to check when a check awaits a call. Counting it as done would hide posted findings from fix checks.
- **Parked and finalized drafts are drafts.** They used to be folded as "handled"; they are not done, only paused.
