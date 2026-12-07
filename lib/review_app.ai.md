# review_app.rb

`ReviewApp.lookup(github, number, head:)` finds the PR's review app for `build`, `review-page review-app` and the reproduction-steps checks in `evidence.rb`.

## Rules that look like bugs but are not

- **The URL only ever comes from GitHub.** It reads the PR timeline's `DeployedEvent`s (one GraphQL call) and keeps deployments of the head commit whose latest status is `SUCCESS` with an `environmentUrl`. No naming pattern is ever used, so a repository whose review apps are not GitHub deployments has none.
- **The PR timeline, not `deployments?sha=`.** Deployments by sha also match shared environments (staging, design) that happen to run the same commit; timeline events belong to the PR.
- **Exactly one URL or none.** Several distinct URLs for the head give a reason listing them, never a pick. A head that is not deployed yet gives no URL, even though an older deployment of the same app exists: that app may run older code.
- **`checked: false` means GitHub could not be asked**, not that there is no app (`review-app` exits 3).
- **Stored at build time** in `pr.review_app` of the review data and `review/meta`. A round does not rewrite `review/meta`, so a page built before 0.6.65 shows `not looked up` until `build` + `publish --replace`.

## Steps checks (`Evidence.steps_problem`)

- They apply only when the page's reproduction rule is on (`Evidence.rule_on?`), like `Evidence.missing?`.
- They never block posting; only `Evidence.missing?` does. `findings check` exits 1 for a fixable flag, and a missing review app is flagged for the reviewer without failing it.
- The page mirrors the rule in `stepsProblem`; `test/page_steps_rule_test.rb` keeps the reason strings in step.
