# pr-review-page

A Claude Code plugin that turns a pull request review into a private, editable page. The
reviewer reads each finding beside the code, edits the comment, asks Claude about any line, and
decides what to post; the plugin then makes GitHub match those decisions, adding to the
reviewer's pending review and posting only on an explicit go.

## What you need

- Claude Code, signed in.
- Ruby 3.4 or newer as `ruby` on your `PATH` (`ruby -v`). The plugin uses only Ruby's standard
  library, so there are no gems to install.
- The GitHub CLI, signed in (`gh auth status`), with access to the repositories you review.
- Read access to this repository. It is private, and Claude Code clones it with your git
  credentials; `gh auth setup-git` lets git use your `gh` sign-in.
- macOS or Linux, on Apple silicon, Intel or ARM. The review server ships as an executable for
  each.

## Install

```
claude plugin marketplace add Noah-Silvera/pr-review-page#stable
claude plugin install pr-review-page@pr-review-page
```

`#stable` follows the `stable` branch, which moves only to commits that passed every check.
Then start a new Claude Code session. The first command that needs the review server downloads
its executable from this repository's releases and checks it against the checksum in
`server.json`.

## Set up

In that first session the plugin notices it has not been set up, and Claude walks you through
the options one at a time: auto-update, where the server listens, a service so page links
survive restarts, backups, and per-repository settings such as reproductions. Everything has a
working default, so you can skip any of it. `review-page config show` lists every setting and
where its value comes from.

Say yes to auto-update. Claude Code leaves it off for plugins outside its own marketplace; with
it on, a new version loads at the start of your next session. After an update the plugin brings
your existing pages up to date by itself, and if that fails, your next session tells you.

## Use

- `/pr-review-page:review <PR>` takes a pull request number, URL or `owner/repo/number`. It
  checks out the pull request's files, runs Claude Code's `/code-review` on them, and publishes
  the findings as a page. Claude gives you the link.
- The page is served by a small server on your own machine (`127.0.0.1` unless you chose
  otherwise in setup), so the link opens in a browser on that machine.
- Approving a finding on the page adds it to your pending review on GitHub, which only you can
  see. Nothing is posted for others to read until you tell Claude to post.
- `/pr-review-page:round <PR>` runs a follow-up round after the author pushes or replies.
- Ask Claude to "sync the review" to bring GitHub and the page in line.
- `review-page` is the plugin's command line. Claude runs it for you inside a session; ask for
  what you want rather than typing it in your own terminal, where it is not on the `PATH`.

To have a repository's reviews run other review skills as well as, or instead of,
`/code-review`, change its `review.skills` setting; setup asks about it.

## Bring your own review

The plugin does not decide what a review looks for. Whatever reviews the pull request writes a
`findings.json`, and the plugin builds the page from it:

- `docs/findings.md`: the findings file.
- `docs/reproductions.md`: how a finding records what was run to show it is real.
- `docs/relations.md`: the optional feed command behind the page's Related tab, with a worked
  example in `examples/`.

## Develop

See `AGENTS.md` for the layout, the two test suites, the version rule and how `stable` moves.
