require 'json'
require 'fileutils'
require 'optparse'
require_relative 'github'
require_relative 'review_app'
require_relative 'build'
require_relative 'store'
require_relative 'sync'
require_relative 'site'
require_relative 'serve'
require_relative 'commands'
require_relative 'registry'
require_relative 'from_code_review'
require_relative 'config_command'
require_relative 'state'
require_relative 'repro_command'
require_relative 'pages_command'
require_relative 'after_update'
require_relative 'round_command'
require_relative 'checkout_command'
require_relative 'relations_command'
require_relative 'findings_merge'
require_relative 'findings_combine'
require_relative 'findings_link'
require_relative 'findings_reanchor'
require_relative 'findings_place'
require_relative 'findings_check'
require_relative 'findings_edit'
require_relative 'findings_show'
require_relative 'findings_export'
require_relative 'fix_command'
require_relative 'repo_config'
require_relative 'reproduction_command'
require_relative 'review_show'
require_relative 'hook_command'
require_relative 'setup_command'
require_relative 'rename_migration'

USAGE = <<~TEXT.freeze
  usage: review-page build --findings <findings.json> [--out <dir>] [--previous <old review-data.json>]
         review-page publish --dir <dir> | --key <owner/repo/n> [--replace [--no-sync] [--no-place]]
         review-page publish --key <owner/repo/n> --replace --page-only
         review-page pages refresh [--dry-run]
         review-page after-update
         review-page sync --key <owner/repo/n> [--out <dir>] [--apply private] [--apply public --confirm <hash> [--allow-unproven <ids>]]
         review-page findings from-code-review --input <report.json> --repo <owner/name> --pr <n> --out <findings.json> [--tag blocking|non-blocking|if-minor|deferred|pre-existing]
         review-page findings merge --out <findings.json> [--candidates <candidates.json>] [--source <skill>=<findings.json>]... [<findings.json>...]
         review-page findings combine --findings <merged.json> --decisions <decisions.json> --out <findings.json>
         review-page findings link --findings <findings.json> --out <findings.json> (--key <owner/repo/n> | --git-dir <dir> --head <sha> --base <sha> [--main <sha>]) [--report <file>]
         review-page findings link --key <owner/repo/n> --page [--dry-run] [--report <file>]
         review-page findings reanchor --key <owner/repo/n> [--dry-run]
         review-page findings place --key <owner/repo/n> [--dry-run]
         review-page findings check <owner/repo/n> [--json]
         review-page findings edit <owner/repo/n> <finding-id> [--subject <text>] [--explanation-file <file>] [--impact-file <file>] [--steps-file <file>] [--root-cause-file <file>] [--root-cause-basis proven|traced|hypothesis] [--behavior-claim yes|no] [--line <head line>] [--walked seen|not_seen --head <sha> --screenshot <image>...|--transcript <file>]
         review-page findings show <owner/repo/n> <finding-id> [--json]
         review-page findings list <owner/repo/n> [--json]
         review-page findings drop <owner/repo/n> <finding-id>
         review-page findings export <owner/repo/n> --out <findings.json>
         review-page fix walk <owner/repo/n> <finding-id> --head <sha> --result seen|not_seen --screenshot <image>...
         review-page fix record <owner/repo/n> <finding-id> --head <sha> --reading looks_fixed|looks_not_fixed|cant_tell|checked_in_diff --reading-file <file>
         review-page fix plan <owner/repo/n> [--head <sha>] [--json]
         review-page checkout up|finish <owner/repo/n | PR URL | n>
         review-page relations <owner/repo/n | PR URL | n> [--force]
         review-page hook session-start
         review-page setup status [--json] | done
         review-page threads --key <owner/repo/n>
         review-page answer --key <owner/repo/n> --thread <id> --text-file <file>
         review-page serve start|stop|status|ensure|restart|install|uninstall
         review-page config show|set <key> <value>|unset <key>
         review-page config show|set <key> <value...>|unset <key> --repo <owner/name>
         review-page repro new|edit <key> <id> --path <path> --file <file> [--command <JSON argv>] [--claim-file F] [--title T] [--without-patch P [--removal-title T]] [--breaks-patch P [--breaks-title T]]
         review-page repro run <key> <id> --on <rev|first|head|base|fix> [--base REV] [--head REV] [--expect label=pass|fail|error|any]... [--without]
         review-page repro list|upload|published <key>
         review-page repro clean <key> [--dry-run]
         review-page repro skip <key> <id> --reason <text>
         review-page repro migrate --key <key> | --all [--apply]
         review-page repro check [--repo <owner/name>] --path <path> --pass-file <file> --fail-file <file> [--patch P] [--config F]
         review-page round record <key> --round N --specs ran|static [--static-reason TEXT] --head SHA --assess <assess.json> [--findings <findings.json>] [--session ID]
         review-page round status <key> [--json]
         review-page round specs <key> --spec-path <path>... [--since SHA] [--head SHA] [--json]
         review-page reproduction put <key> <id> --file <reproduction.json>
         review-page reproduction fix <key> <id> --head SHA --result fixed|partly|not_fixed|cant_tell [--name NAME] [--note TEXT]
         review-page review show <key> [--json]
         review-page review-app <owner/repo/n>
         review-page status <owner/repo/n | PR URL | n> [--json]
         review-page list [--json]
         review-page settings [get [<key>]|set <key> yes|no|<n>]
         review-page sync --dump <dir> --out <dir> [--apply private] [--apply public --confirm <hash> [--allow-unproven <ids>]]
  build writes <out>/review-data.json (publish beside the page) and <out>/writes.json (seed the db). --previous carries
  commits the PR no longer has (and their findings) into rewritten_commits; the page lists the ones something still
  points at under "On rewritten commits", below the PR's own commits.
  Without --out, build writes to the review's state dir (<state home>/#{GenerateReviewArtifact::PluginInfo::NAME}/reviews/<owner>/<repo>/<n>/build); publish --key publishes from that dir.
  publish puts <dir>/build, or <dir> itself when build --out wrote it, on the review site (refuses when the page exists), seeds its docs, syncs once, writes <dir>/url.
  publish --replace swaps the files of an existing page: only review/meta is rewritten, missing docs are created, the reviewer's docs stay;
  it drops each rewritten commit (and its texts) whose sha no doc on the page or in the build mentions, in the published data and in the build's review-data.json;
  from another directory it then copies the build to the state directory's build/ and writes its url, so status and the next --previous see the new head;
  it re-anchors a finding doc that an older plugin saved on the wrong line of its commit (same commit, other line or line text, no line_basis),
  from the build's line, unless the finding is dropped, finalized, a GitHub comment, edited with findings edit --line, or pending or posted on GitHub, and prints one line for each;
  --no-sync skips the sync.
  --no-place skips the placement of items on rewritten commits (findings place, below), which --replace otherwise runs after the page is replaced and before the sync.
  publish --replace --page-only swaps only the page code: it renders this version's index.html around the page's live review-data.json
  and writes no doc, so a page built before a findings.json field became required gets the current page without a rebuild.
  pages refresh does that for every page whose page code is not this version's (--dry-run only names them); a key with no page is counted, not an error.
  after-update runs the steps a new version needs (pages refresh on every update, data moves once), records each in <state>/after-update.json, and exits 1 when one failed; the SessionStart hook of an installed plugin starts it in the background when the version changed or a step failed.
  sync --key reads the site, compares it with GitHub, applies what --apply allows and writes the db updates back to the
  site (and <out>/plan.json). sync --dump is the legacy form for claude.ai pages: it reads a db dump and writes <out>/writes.json.
  --allow-unproven f3,f5 lets --apply public post findings without a reproduction when the page's reproduction rule is on; it must name exactly the ones sync would
  otherwise refuse, and only the ones the reviewer's go named.
  serve ensure prints the server's URL, starting it if needed; serve install makes the user's service manager (systemd user units, launchd) own the port, start the server at login and again on the first request after an idle exit, so links survive restarts and the watch runs after a reboot (serve exec is what that service runs); serve uninstall goes back to starting on demand. serve restart restarts the running server (the installed service, or one started on demand) so it reads the config again.
  serve runs a local review-site on 127.0.0.1 for you (a port it keeps across restarts, 15 minutes idle exit with watch_on off, state in ~/.local/state/#{GenerateReviewArtifact::PluginInfo::NAME}): start prints its URL, status exits 0 running or 1 stopped.
  serve exec starts the server for the service manager. It reads the config file's server.bind (ip:port, default 127.0.0.1 and a port it keeps), server.allow_hosts, server.db, server.backup.{dir,keep,on}, watch.interval, watch.repos and dispatch.review_command / dispatch.round_command / dispatch.round_settle / dispatch.review_settle (set them with config set). The installed socket, the printed URL and the health checks all use the bind; they are read when the server starts, so run serve restart after changing them, and serve install again after changing server.bind.
  The server keeps a daily SQLite backup (14 kept, backups/ next to the database). While the watch_on setting is on (the default) it checks the pull request of every page each watch.interval seconds (default 300; closed ones once a day) and runs sync --key <key> when one changed. With dispatch_on it starts the review command for a pull request that has asked for your review in a watch.repos repository for dispatch.review_settle seconds (default 1800, 30 minutes; 0 = no wait; a request withdrawn in between starts the wait over) and has no page, and with dispatch_rounds the round command when round status <key> exits 0, checked once the pull request has been quiet for dispatch.round_settle seconds (default 1800, 30 minutes; 0 = no wait), so several pushes in a row make one round. One dispatch runs at a time, unattended (REVIEW_PAGE_UNATTENDED=1), logged in <state>/dispatch/. The settings page shows the last backup, the last check and the last 20 dispatches.
  With no site_url (config file or REVIEW_SITE_URL), publish, sync and the rest start it by themselves. The binary is REVIEW_SITE_BIN, server_bin in the config file, ~/.local/bin/review-site, or review-site on PATH.
  config shows each config-file key with where its value comes from, and sets or removes one key without touching the others (extensions takes several paths).
  config --repo reads or writes per-repository settings: built-in defaults, then .review-page.json in the checkout's repository root, then the config file's repos.<owner/name>; later layers win and objects merge.
  repro reproduces a finding with one spec: new/edit keep the spec (and optional patches that remove the code under test) with the review's state, run tests it at the finding's commit, its parent and the PR head (or head and base, or base and head; --without runs it with the code removed) through the repo's runner and writes a verdict record, list shows them, skip records why a finding was not attempted, upload puts the records on the page. run --on fix re-runs a reproduced finding's spec at the PR head (or --head) and compares it with the run that reproduced it: fixed, partly, not_fixed or cant_tell, kept per head in repro/<id>/fix.json; it never changes the record, exits 0 for any answer and 3 when the run at the head did not run. check is the setup gate: a passing and a failing spec must be judged right at the checkout's HEAD without changing the checkout. It needs repro.runner set (config show --repo); exit 0 reproduced or not reproduced, 3 could not check, 1 refused, 2 usage.
  repro published lists the branches each finding's repro was published on. repro clean deletes every branch repro publishing made on origin for the review (exactly <prefix><n>/..., nothing else); --dry-run lists them. Publishing itself happens only in sync --apply public (with repro.publish.auto on, repro upload publishes each reproduced repro first): it pushes the finding's spec and run outputs as one commit (under a removal commit for a removal repro) on a new branch of the PR's repository. A finding needs a repro --title. Keys: repro.publish.branch_prefix, trailers, skip_ci, run_hints, check_command (config show --repo). Exit 4 is a failed delete.
  repro migrate moves a page's runner records from repro/<id> to reproduction/<id>-runner, with this machine's fix results; without --apply it only prints what it would write. It refuses a page where a record names another finding, fails the entry checks or differs from an existing runner doc. Exit 1 when a page was refused.
  round handles a follow-up pass after the PR author pushes or replies: one verdict per reviewer thread, optional new findings r<N>-f<k>, written onto the page. round status exits 0 when a round is due (new commits, or the author commented or reviewed since the last round or the build), 1 when not (also for a closed or merged PR), 3 when gh fails; --json adds the next round number, whether specs can run and the reviewer model. round specs runs the named specs, as they are at the PR head, at the reviewed head and at the head through the repro runner and prints each old and new status. round record writes assess/r<N>-*, findings/r<N>-f* and round/<N> last (a rerun skips what exists), then rounds.json in the state dir; --session (default REVIEW_PAGE_SESSION_ID) records which session ran the round in rounds.json. Keys: round.specs, round.reviewer_model (config show --repo).
  reproduction put adds or replaces one reproduction of a published finding, in the format of docs/reproductions.md, from a JSON file holding one entry of a finding's reproductions list (screenshot paths relative to that file): it writes reproduction/<id>-<name> and one walk doc per screenshot, removes the screenshots of the record it replaces, and refuses (exit 1) a record that breaks the format, a local term, or an unknown finding. reproduction fix records whether a reproduction passes at a newer head: --result fixed, partly, not_fixed or cant_tell, kept per head on the record; --name picks one when the finding has several. fix record and fix plan read it as the spec rung when repro run --on fix has no check at that head.
  review show prints the review as the page holds it: the PR's head, base and merge base, its commits, each finding with its reproductions and their fix results, and the review's checkout (null without one); --json for agents. Exit 0.
  status prints what is known about one review (state dir, url, built head, checkout, live run, whether the page exists on the site); exit 0 whenever it could check.
  list prints every review in the state dir without asking the site.
  settings reads or changes the review server's settings (repro_on_request, repro_attempts, repro_eager, watch_on, dispatch_on, dispatch_rounds, dispatch_reviews_per_day, dispatch_rounds_per_day); they apply to every review on that server, and a server that cannot be asked is exit 3, never a default.
  findings from-code-review maps a code review's reported findings (a JSON array, or an object with a findings array) to a findings.json; each finding's commit is the PR commit that last touched its line (git blame in the current checkout, else the last PR commit touching the file).
  findings merge concatenates the findings of several findings.json files for the same pull request, drops exact duplicates (same file, line and subject), renumbers the ids f1..fN in order and validates the result. --source <skill>=<file> stamps each finding of that file with found_by; --candidates writes the groups of nearby findings that different skills reported. findings combine applies a decisions file of groups judged to be the same issue, folding each group into its first finding.
  findings link turns code references in the explanation, suggestion, reproduction_steps, impact and root_cause of every finding into GitHub permalinks, reading git objects only. --key takes them from the review's checkout (checkout up) and the pull request: the checkout's git directory (a jj workspace's git backend), the head, the merge base, and the base branch's tip as --main when that commit is in the git directory. Otherwise --git-dir is a repository's git directory and --head, --base and --main are shas. A path (spree/admin/x/_form.html.erb:64, player_controller.js lines 23-25) links when it resolves to exactly one file at the finding's commit (--head for a finding without one; exact path, then a unique suffix match, then for a bare file name the one file the PR changed, else the one file of that name in the tree), a constant (`Product::PurgePagesJob`, or Foo::Bar in prose) when its file under lib/ or app/*/ is unique, else the one file anywhere whose path ends in its namespace and name, at its class or module line. A file --main has identical to the finding's commit links at --main's sha, any other at that commit's; line numbers in a file that differs between the finding's commit and --head stay unlinked, since a review may cite either. Fenced code, existing links and URLs are left alone, as is anything ambiguous, missing or outside the file's lines; a second run changes nothing. A finding commit missing from --git-dir is refused. --report writes every link made and every reference left unlinked, with the finding id, field and reason.
  findings link --key K --page does the same to the live docs of a published page, in place: the explanation, suggestion, reproduction_steps, impact and root_cause of each finding, and its body and claude_body only while the body is still Claude's old draft (not one a reviewer wrote or GitHub imported, not a finalized one, not one posted to GitHub), Claude's messages in the question threads, and the evidence and draft_reply of the round assessments (not one already posted). Each doc is written with the version it was read at; one that changed meanwhile is reported and skipped, and the run goes on. --dry-run writes nothing and prints the same summary; --report writes {links, unlinked, conflicts}. A second run changes nothing. review-page answer and round record link their text the same way before writing it, and write it unlinked (printing "not linked: <reason>") when they cannot.
  findings check applies the reproduction rule, which is on only when the repository's reproductions key (config set --repo <owner/repo> reproductions yes) was on when the page was built; a page built before 1.1.0 keeps it on. With it off it prints "reproduction rule: off" and exits 0. With it on, it reads the page's findings and repros and lists every finding Claude wrote that claims behaviour (behavior_claim true) and has neither reproduction steps nor a spec repro that ran (a reproduced or not reproduced record); a dropped finding, a GitHub comment and a page built before the claim was recorded are never listed. It prints one line for each and "N incomplete"; exit 0 when none, 1 when some, 3 when the page cannot be read; --json prints {"incomplete": [{"id", "file", "line", "subject", "reason"}]}.
  findings edit changes only the fields it is given on one finding's doc on the page: --subject <text>, --explanation-file, --impact-file, --steps-file (reproduction steps), --root-cause-file with --root-cause-basis proven|traced|hypothesis (proven needs a reproduced reproduction), --behavior-claim yes|no, --line <head line> (a line of the PR head's file: it is mapped onto the finding's commit and kept against a rebuild) and the walk record --walked seen|not_seen --head <sha> with either --screenshot <jpg|jpeg|webp|png, at most 800 KB, repeatable in step order> or --transcript <file> (the saved requests and responses of a walk with no browser, at most 100 KB) (needs reproduction steps and a head at or after the finding's commit; it writes the reproduction reproduction/<id>-walk, verdict reproduced when seen, one review-app run with the screenshots as walk docs or the transcript as its log, and replaces the previous walk). It refuses (exit 1) with no option, an empty subject, an unknown finding, a GitHub comment, a finalized finding, a finding already posted to GitHub, an empty file, a walk with both screenshots and a transcript or with neither, or a --line that is not a line of the file at the PR head.
  findings show prints one finding of the page: its id, file:line, label, tag and decision, its subject, then its explanation, suggestion, impact, reproduction steps and root cause, each that it has; --json prints those fields as one object. It refuses (exit 1) an unknown finding.
  findings list prints one row per finding of the page in id order: id, tag, decision, the latest fix check (its verdict and head, from fix record) or "not checked", file:line and subject; --json prints the rows with check null when there is none.
  findings drop retires one finding as the page's Dismiss does (decision dropped, dropped_at now), so a rebuild or round does not bring the same issue back; Restore on the page undoes it. It refuses (exit 1) what findings edit refuses: an unknown finding, a GitHub comment, a finalized finding or one already posted to GitHub.
  findings export writes a findings file build --findings accepts, from the page alone: pr, the commits the page has a verdict for, every finding Claude wrote (round findings included, whatever its decision; not GitHub or reviewer comments) with its schema fields, fingerprint and reproductions (screenshots in <file stem>-screenshots/ beside it), and the ruled-out candidates as dropped. A line is written as the line of the PR's current head (asked of GitHub) that build maps back onto the doc's line of its commit; a finding on a commit the PR no longer has, or saved without line_basis, keeps its line. When no head line maps back it warns, naming the finding, and writes the nearest. Use it when the findings file the page was built from is not at hand. It refuses (exit 1) a key with no page or a page whose findings break the schema, and writes nothing then.
  fix walk records a walk of a finding's reproduction steps on the review app at a newer head, to see whether the bug still shows: --head <sha> (the full sha or at least 7 characters of a commit the page lists or its head), --result seen (the bug still shows) or not_seen, and --screenshot <image> as in findings edit, repeatable in step order. It works on findings already posted to GitHub and on commits a force-push rewrote, and it never changes the finding or its reproduction walk: it writes fixwalk/<id> (the latest fix walk, fixed or not_fixed) and one walk/<id>_<head12>-<n> doc per screenshot, and removes the screenshots of the fix walk before it. It refuses (exit 1) an unknown finding, a dropped one, a GitHub comment, a finding without reproduction steps, or a head that is not in the PR.
  fix record combines the proofs that a finding was fixed at a head, strongest first, and writes the outcome to check/<id> (the latest check only): the spec re-run from repro run --on fix at that head (fixed, partly, not_fixed, cant_tell, or none when it was not run there), the fix walk at that head (none when it was walked at another head), and your reading of the diff, given as --reading and its text in --reading-file (linked like round record's evidence). A reading is looks_fixed, looks_not_fixed or cant_tell for a finding that claims behaviour, and checked_in_diff, or looks_not_fixed with the reason in the reading file, for one that does not; the verdict of a finding without a behaviour claim is its reading, which keeps it open when it is looks_not_fixed. The spec decides when it ran, else the walk, else the reading; the reading never says fixed on its own (alone the verdict is looks_fixed, looks_not_fixed or cant_tell). A reading against the deciding proof, or a spec and a walk that disagree, is conflict and is never settled: partly never conflicts. --head is the full sha or at least 7 characters of a commit the page lists or its head. It refuses (exit 1) an unknown finding, a dropped one, a GitHub comment, one that is done on the page (reopen it there first), a reading that does not match the finding's behaviour claim, an empty reading file, or a head that is not in the PR; an unknown --reading value is a usage error (exit 2). It prints the verdict and what decided it.
  fix plan says which proof to run next for each finding, so the order is never yours to choose: a finding that claims no behaviour gets a reading; a finding whose spec repro can be re-run and has no fix check at the head gets repro run --on fix, and one with only a reproduced reproduction and no reproduction fix result at the head gets told to re-run it and record the result with reproduction fix; a blocking behaviour finding with no repro at all gets one written; a decisive spec check gets a reading; otherwise a fix walk on the review app when it has reproduction steps and the review app runs the head, else a reading. A conflict between the spec and the reading gets a fix walk when it can run. It lists only the findings still to check at that head (--head as in fix record, default the page's head) and skips dropped ones, praise, other people's comments, done findings (lifecycle.rb: agreed, marked done, dropped or resolved, with no newer reply from someone else) and findings raised at that head (their doc's raised_at, which build and round record stamp), counted on a last line; run the command each line names, then plan again until it lists none. --json prints head, review_app, raised_at_head and the findings with action, command, url, file, line and subject. Exit 0.
  findings reanchor moves the findings left on rewritten commits, imported GitHub comments included, onto the head's commits after the page was replaced. A line whose text is gone from the head goes to the nearest line that survives, read from the old commit's file (the page's data, else GitHub). It only changes the page, never GitHub; it never moves dropped, finalized or pending findings. Afterwards it drops the rewritten commits (and their texts) no doc on the page mentions any more from the page's review-data.json. --dry-run only prints the plan.
  findings place says which current commit and line now hold the code of each finding, imported GitHub comment and open question thread whose commit a force-push removed (dropped findings excepted), and writes it as display-only place/<collection>_<id> docs: {item, from, commit, line, outdated, how}. A rewritten commit is paired with the current commit of the same title, else the one whose changed lines overlap most (at least half, and clearly more than the next); the line is looked up there by its text, else at the one line of the PR head with that text and the commit that last touched it (how: paired or blame), else the item is outdated. It never changes an item's own commit or line, and never touches GitHub. Docs whose item is on a current commit or gone are deleted. --dry-run prints the lines and writes nothing.
  checkout up makes a checkout of the pull request head and prints its directory (checkout.json in the state dir records it): review.checkout auto adds a detached worktree from your local checkout of the repo (run it inside that checkout), command runs review.checkout_command and takes the last line of its stdout. Running it again at the same head prints the same directory. checkout finish removes the worktree (auto) or runs review.finish_command and forgets the checkout once its directory is gone (command). Keys: review.checkout, review.checkout_command, review.finish_command, review.skills (config show --repo).
  relations runs the relations feed command (relations.cmd, config show --repo) on the pull request's checkout (checkout up) and writes relations.json in the state dir for a later page build; it is skipped when head, merge base and the feed's identity are unchanged, unless --force. A failed run writes the reason to the file and exits 1.
  setup status says what this user still has to do before using the plugin: setup due (nothing set up yet: run the skill's Guided setup), or upgrade due (set up at an older version, and upgrades.json lists keys or settings added since that the user has not set), or nothing due. setup done records this version as set up. Run it first in a session that uses the plugin. While setup or an upgrade is due, every command except setup, config, settings, serve, status and hook exits 4 (blocked) and prints the same list, unless REVIEW_PAGE_UNATTENDED=1.
  hook session-start is for the plugin's SessionStart hook: it reads the hook JSON on stdin, exports REVIEW_PAGE_SESSION_ID (and, from an installed plugin, REVIEW_PAGE_SKILL_VERSION, which makes every command warn when the CLI's version differs from it) to CLAUDE_ENV_FILE and, unless REVIEW_PAGE_UNATTENDED=1, names the version it was updated from and the first line of the new version's CHANGELOG entry once (silent on a first install), restarts an installed service that the plugin update left stale, announces a setup or upgrade that is due (once per plugin version) and prints what is known about the review whose checkout holds the working directory. It never fails: exit 0, with nothing printed on an error.
  threads prints the question threads, sent ones first by their last reviewer message, oldest first; a thread on a commit the PR no longer has gets moved: {from, commit, line, outdated}, where its line is now (placement.rb), outdated true when no current commit holds it. answer appends Claude's reply to one, and warns (without refusing) when the thread is moved, naming where to read. The site address, the address in printed links and the terms list come from site_url, page_url and terms_file in ~/.config/#{GenerateReviewArtifact::PluginInfo::NAME}/config.json ($XDG_CONFIG_HOME if set); REVIEW_SITE_URL, REVIEW_SITE_PAGE_URL and REVIEW_PAGE_TERMS_FILE (or the older GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS) override them.
  Extensions (config file `extensions`, or REVIEW_PAGE_EXTENSIONS) can add verbs and a repro publisher; see registry.rb.
  Exit 0 ok, 1 refused, 2 usage, 3 could not check (gh failed or the site is unreachable).
TEXT

def usage!
  warn USAGE
  extra = GenerateReviewArtifact::Registry.usage_lines
  warn "  from extensions: #{extra.join("\n                   ")}" if extra.any?
  exit 2
end

begin
  GenerateReviewArtifact::RenameMigration.run
rescue SystemCallError => e
  warn "review-page: could not move the #{GenerateReviewArtifact::PluginInfo::FORMER_NAME} folders: #{e.message}"
end

if ARGV.first == 'hook'
  begin
    exit GenerateReviewArtifact::HookCommand.run(ARGV.drop(1))
  rescue GenerateReviewArtifact::ReproUsage => e
    warn "review-page: #{e.message}"
    exit 2
  end
end

skill = ENV.fetch('REVIEW_PAGE_SKILL_VERSION', '')
cli = GenerateReviewArtifact::PluginInfo.version
unless skill.empty? || skill == cli
  warn "review-page: this CLI is #{cli} but the review-page skill loaded in this session is #{skill}; run /plugin update #{GenerateReviewArtifact::PluginInfo::NAME} " \
       'and start a new session, or run the CLI that came with the skill'
end

begin
  GenerateReviewArtifact::Registry.load_extensions
rescue GenerateReviewArtifact::ExtensionError, GenerateReviewArtifact::Config::Invalid => e
  warn "review-page: #{e.message}"
  exit 2
end

command, *arguments = ARGV
if %w[build publish findings repro fix round checkout relations list threads answer sync].include?(command) || GenerateReviewArtifact::Registry.verbs.key?(command)
  gated = GenerateReviewArtifact::SetupCommand.gate
  exit gated unless gated.zero?
end
options = {}
parser = OptionParser.new do |o|
  o.on('--findings FILE') { options[:findings] = it }
  o.on('--out DIR') { options[:out] = it }
  o.on('--dump DIR') { options[:dump] = it }
  o.on('--apply SCOPE', %w[private public]) { options[:apply] = it }
  o.on('--confirm HASH') { options[:confirm] = it }
  o.on('--allow-unproven IDS', Array) { options[:allow_unproven] = it }
  o.on('--dir DIR') { options[:dir] = it }
  o.on('--previous FILE') { options[:previous] = it }
  o.on('--replace') { options[:replace] = true }
  o.on('--no-sync') { options[:sync] = false }
  o.on('--no-place') { options[:place] = false }
  o.on('--page-only') { options[:page_only] = true }
  o.on('--key KEY') { options[:key] = it }
  o.on('--thread ID') { options[:thread] = it }
  o.on('--text-file FILE') { options[:text_file] = it }
  o.on('--json') { options[:json] = true }
  o.on('--repo REPO') { options[:repo] = it }
end
extension_verb = GenerateReviewArtifact::Registry.verbs[command]
own_parser = %w[findings config repro reproduction fix round checkout relations setup pages].include?(command)
begin
  parser.parse!(arguments) unless extension_verb || own_parser
rescue OptionParser::ParseError => e
  warn e.message
  usage!
end
usage! if command == 'sync' && !options[:key] && !(options[:out] && options[:dump])
FileUtils.mkdir_p(options[:out]) if options[:out]
github_for = ->(repo) { GenerateReviewArtifact::GitHub.new(repo) }

begin
  site = GenerateReviewArtifact::Site.new
  case command
  when 'build'
    usage! unless options[:findings]
    doc = JSON.parse(File.read(options[:findings]))
    problems = GenerateReviewArtifact::Schema.problems(doc)
    raise GenerateReviewArtifact::Build::Refused, problems.map { "#{options[:findings]}: #{it}" }.join("\n") if problems.any?
    out = options[:out] || File.join(GenerateReviewArtifact::State.new("#{doc.dig('pr', 'repo')}/#{doc.dig('pr', 'number')}").dir, 'build')
    FileUtils.mkdir_p(out)
    result = GenerateReviewArtifact::Build.new(doc, GenerateReviewArtifact::GitHub.new(doc.dig('pr', 'repo').to_s),
                                                  previous: options[:previous] && JSON.parse(File.read(options[:previous])),
                                                  base_dir: File.dirname(File.expand_path(options[:findings])),
                                                  reproductions: GenerateReviewArtifact::RepoConfig.new(doc.dig('pr', 'repo').to_s).value('reproductions') == true).run
    data = result['review_data']
    File.write(File.join(out, 'review-data.json'), JSON.generate(data))
    File.write(File.join(out, 'index.html'), GenerateReviewArtifact::Commands.render_page(data))
    GenerateReviewArtifact::Commands.highlighter.each { |name, content| File.write(File.join(out, name), content) }
    count = GenerateReviewArtifact::Commands.write_docs(out, result['docs'])
    puts "built ##{data['pr']['number']} at #{data['head']['sha'][0, 10]}: #{data['commits'].size} commits, " \
         "#{data['head']['files'].size} files, #{data['blobs'].size} texts, #{count} db docs"
    app = data['pr']['review_app']
    puts app['url'] ? "review app: #{app['url']}" : "review app: none (#{app['reason']})"
  when 'publish'
    usage! unless options[:dir].nil? ^ options[:key].nil?
    if options[:page_only]
      usage! unless options[:key] && options[:replace]
      GenerateReviewArtifact::Commands.publish_page(site, options[:key])
    else
      dir = options[:dir] || GenerateReviewArtifact::State.new(options[:key]).dir
      GenerateReviewArtifact::Commands.publish(site, dir, github: github_for, replace: options[:replace] || false, sync: options[:sync] != false, place: options[:place] != false)
    end
  when 'findings'
    case arguments.shift
    when 'from-code-review' then GenerateReviewArtifact::FromCodeReview.run(arguments, github_for:)
    when 'merge' then GenerateReviewArtifact::FindingsMerge.run(arguments)
    when 'combine' then GenerateReviewArtifact::FindingsCombine.run(arguments)
    when 'link' then GenerateReviewArtifact::FindingsLink.run(arguments, site:, github_for:)
    when 'reanchor' then GenerateReviewArtifact::FindingsReanchor.run(arguments, site:, github_for:)
    when 'place' then GenerateReviewArtifact::FindingsPlace.run(arguments, site:)
    when 'check'
      code = GenerateReviewArtifact::FindingsCheck.run(arguments, site:)
      exit code unless code.zero?
    when 'edit' then GenerateReviewArtifact::FindingsEdit.run(arguments, site:)
    when 'show' then GenerateReviewArtifact::FindingsShow.show(arguments, site:)
    when 'list' then GenerateReviewArtifact::FindingsShow.list(arguments, site:)
    when 'drop' then GenerateReviewArtifact::FindingsEdit.drop(arguments, site:)
    when 'export' then GenerateReviewArtifact::FindingsExport.run(arguments, site:, github_for:)
    else usage!
    end
  when 'config'
    GenerateReviewArtifact::ConfigCommand.run(arguments)
  when 'repro'
    code = GenerateReviewArtifact::ReproCommand.run(arguments, site:)
    exit code unless code.zero?
  when 'pages'
    code = GenerateReviewArtifact::PagesCommand.run(arguments, site:)
    exit code unless code.zero?
  when 'after-update'
    usage! unless arguments.empty?
    version = GenerateReviewArtifact::PluginInfo.version
    code = GenerateReviewArtifact::AfterUpdate.run(version:, steps: GenerateReviewArtifact::AfterUpdate.steps(site), state_dir: GenerateReviewArtifact::PluginInfo.state_dir)
    exit code unless code.zero?
  when 'fix'
    code = GenerateReviewArtifact::FixCommand.run(arguments, site:, github_for:)
    exit code unless code.zero?
  when 'reproduction'
    GenerateReviewArtifact::ReproductionCommand.run(arguments, site:)
  when 'review'
    GenerateReviewArtifact::ReviewShow.run(arguments, site:)
  when 'round'
    code = GenerateReviewArtifact::RoundCommand.run(arguments, site:, github_for:)
    exit code unless code.zero?
  when 'checkout'
    code = GenerateReviewArtifact::CheckoutCommand.run(arguments, github_for:)
    exit code unless code.zero?
  when 'relations'
    code = GenerateReviewArtifact::RelationsCommand.run(arguments, github_for:)
    exit code unless code.zero?
  when 'setup'
    exit GenerateReviewArtifact::SetupCommand.run(arguments)
  when 'review-app'
    usage! unless arguments.size == 1
    owner, repo, number = GenerateReviewArtifact::State.split(GenerateReviewArtifact::State.parse_ref(arguments.first))
    app = GenerateReviewArtifact::ReviewApp.lookup(GenerateReviewArtifact::GitHub.new("#{owner}/#{repo}"), number.to_i)
    puts app['url'] || "none: #{app['reason']}"
    exit 3 unless app['checked']
    exit 1 unless app['url']
  when 'status'
    usage! unless arguments.size == 1
    GenerateReviewArtifact::Commands.status(site, arguments.first, json: options[:json] || false)
  when 'list'
    usage! unless arguments.empty?
    GenerateReviewArtifact::Commands.list(json: options[:json] || false)
  when 'threads'
    usage! unless options[:key]
    GenerateReviewArtifact::Commands.threads(site, options[:key])
  when 'answer'
    usage! unless options[:key] && options[:thread] && options[:text_file]
    text = GenerateReviewArtifact::FindingsLink.link_answer(site, options[:key], options[:thread], File.read(options[:text_file]).strip, github_for:)
    GenerateReviewArtifact::Commands.answer(site, options[:key], options[:thread], text)
  when 'serve'
    serve = GenerateReviewArtifact::Serve.new
    case arguments.first
    when 'start'
      info = serve.start
      puts info[:url]
      warn(info[:started] ? "started review-site pid #{info[:pid]}" : "already running, pid #{info[:pid]}")
    when 'stop'
      puts(serve.stop ? 'stopped' : 'not running')
    when 'ensure'
      puts serve.ensure_running
    when 'install'
      puts serve.install_service
      warn 'installed: the review server now starts by itself when a link is opened'
    when 'restart'
      puts serve.restart
      warn 'restarted: the server has read the config again'
    when 'uninstall'
      warn(serve.uninstall_service ? 'uninstalled: the server starts on demand again' : 'not installed')
    when 'exec'
      serve.exec_server
    when 'status'
      info = serve.status
      puts(info ? "running #{info[:url]} #{info[:service] ? '(service)' : "pid #{info[:pid]}"}" : 'stopped')
      exit 1 unless info
    else
      usage!
    end
  when 'settings'
    verb = arguments[0] || 'get'
    usage! unless (verb == 'get' && arguments.size <= 2) || (verb == 'set' && arguments.size == 3)
    puts GenerateReviewArtifact::Commands.settings(site, verb, arguments[1], arguments[2])
  when 'sync'
    usage! if options[:apply] == 'public' && options[:confirm].nil?
    usage! if options[:allow_unproven] && options[:apply] != 'public'
    if options[:key]
      GenerateReviewArtifact::Commands.site_sync(site, options[:key], github: github_for, apply: options[:apply], confirm: options[:confirm], allow_unproven: options.fetch(:allow_unproven, []), out: options[:out])
    else
      store = GenerateReviewArtifact::Store.load(options[:dump])
      github = GenerateReviewArtifact::GitHub.new(store.meta.dig('pr', 'repo').to_s)
      result = GenerateReviewArtifact::Sync.new(store, github).run(apply: options[:apply], confirm: options[:confirm], allow_unproven: options.fetch(:allow_unproven, []))
      File.write(File.join(options[:out], 'plan.json'), JSON.pretty_generate(result['plan']))
      count = GenerateReviewArtifact::Commands.write_docs(options[:out], result['docs'], store.versions)
      puts result['report']
      puts "#{count} db writes in #{File.join(options[:out], 'writes.json')}"
      exit 1 if result['refused']
    end
  else
    usage! unless extension_verb
    extension_verb.handler.call(arguments, site:, github_for:)
  end
rescue GenerateReviewArtifact::Build::Refused, GenerateReviewArtifact::Sync::Refused, GenerateReviewArtifact::Commands::Refused, GenerateReviewArtifact::FromCodeReview::Refused => e
  warn "review-page: refused: #{e.message}"
  exit 1
rescue GenerateReviewArtifact::GitHubError, GenerateReviewArtifact::Site::Unreachable => e
  warn "review-page: could not check: #{e.message}"
  exit 3
rescue GenerateReviewArtifact::Site::Error => e
  warn "review-page: refused: #{e.code}: #{e.message}"
  exit 1
rescue GenerateReviewArtifact::ReproUsage => e
  warn "review-page: #{e.message}"
  exit 2
rescue GenerateReviewArtifact::Config::Invalid => e
  warn "review-page: config file is not valid JSON: #{e.message}"
  exit 2
end
