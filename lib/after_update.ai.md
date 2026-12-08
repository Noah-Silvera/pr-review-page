# after_update.rb

The steps a new plugin version needs on the user's machine, run once after the update without
anyone asking. Plugin code, the server and new settings already reach a user by themselves; page
code stored on existing pages and data in an older shape do not, and this is what moves them.

- **Steps.** `AfterUpdate.steps(site)` lists them. An every-update step (`page-code`: `pages
  refresh`) runs once per version. A once-only step (`repro-docs-2.0`: `repro migrate --all
  --apply`) runs until it first succeeds and never again. A step returns an exit code; a raise is a
  failure with its message.
- **Adding one.** A change to how data is stored ships with a once-only step here, with an id that
  is never reused. It must be safe to run twice and must succeed when there is nothing to do,
  because a fresh install runs every once-only step it has never seen.
  `test/after_update_steps_test.rb` runs every registered step twice over fixture data and fails
  when the second run writes anything.
- **Record.** `<state>/after-update.json`: the version it last ran for and, per step id, `ok`,
  `version`, `at`, `error` and `announced`. `due?` is true when the version differs or a step is
  not ok, so a failed step runs again at the next session start.
- **When it runs.** The SessionStart hook calls `start`, which spawns `review-page after-update`
  detached, output appended to `<state>/after-update.log`, only when the plugin runs from Claude
  Code's plugin cache (`PluginInfo.install`) and a run is due. A checkout never starts it. It
  starts in unattended sessions too; only attended sessions get the note.
- **Beside it in the hook.** `HookCommand.changelog_note` records the version in
  `<state>/changelog-announced` and, in an attended session whose record held an older version,
  prints the first bullet of that version's CHANGELOG section (news; the after-update note reports
  only failures). An unattended session leaves the record alone so the next attended one still
  hears it. `REVIEW_PAGE_SKILL_VERSION` is exported only from the plugin cache, so a checkout's
  CLI never warns about drift unless the session loaded an installed skill; `run_all.rb` unsets it.
- **Concurrency.** `run` takes a non-blocking `flock` on `<state>/after-update.lock`; a second
  runner prints "already running" and exits 0.
- **Reporting.** `announcement` returns one "Review page update steps" note listing failures not
  yet told, and marks them; a retry that fails with the same error stays announced.
