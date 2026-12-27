# pr-review-page

**[See the walkthrough →](https://noah-silvera.github.io/pr-review-page/)** One finding on a real
Solidus pull request, from opening the review to posting the comment.

Check an AI code review before anyone else sees it.

This is a Claude Code plugin. It takes the findings from a pull request review and puts them on a
private page, beside the code. I read each one, question it, write the comment and decide what to
post. The plugin then makes GitHub match those decisions.

![One finding on the review page, with the diff beside it](docs/images/finding.png)

The screenshot uses an invented pull request.

## Why

An AI reviewer hands me a list of findings. I still have to check each one, say it in my own words
and put it on the right line. I wanted one place to do that, where nothing reaches the author
until I say so.

## How a review goes

1. Run `/pr-review-page:review <PR>` with a number, URL or `owner/repo/number`. It checks out the
   pull request, runs Claude Code's `/code-review` on it and gives you a link.
2. Read each finding beside its code, with the impact and the root cause.
3. Ask Claude about any line or finding.
4. Write the comment. The box starts empty, and Claude fills it only if you ask.
5. Approve, dismiss or park the finding. Ask Claude to "sync the review" to add approved comments
   to your pending GitHub review, which only you can see.
6. Post. Claude shows the exact text and waits for your go in chat.

After the author pushes or replies, run `/pr-review-page:round <PR>` to check each thread and fix.

## Install

You need Claude Code, Ruby 3.4 or newer on your `PATH`, and a signed-in GitHub CLI (`gh auth
status`) with access to the repositories you review. It runs on macOS and Linux, Intel or ARM.
There are no gems to install.

```sh
claude plugin marketplace add Noah-Silvera/pr-review-page#stable
claude plugin install pr-review-page@pr-review-page
```

Start a new session. Claude walks you through setup, and every option has a default you can keep.
Say yes to auto-update, because Claude Code leaves it off for plugins from other marketplaces.

## What it runs on your machine

- A session-start hook that runs `review-page hook session-start`.
- A small server on `127.0.0.1` that holds your pages. The first command that needs it downloads
  the executable from this repository's releases and checks it against the checksum in
  `server.json`. Its source is in `server/`.
- `git` and `gh` commands against the repositories you review.
- A background sync for pages whose pull request changed. You can turn it off. Starting review
  sessions automatically is off until you turn it on.

## Bring your own review

The plugin does not decide what a review looks for. Whatever reviews the pull request writes a
`findings.json`, and the plugin builds the page from it. Set `review.skills` for a repository to
run your own review skills as well as, or instead of, `/code-review`.

- [docs/findings.md](docs/findings.md) describes the file.
- [docs/reproductions.md](docs/reproductions.md) describes how a finding records what was run to
  show it is real.
- [docs/relations.md](docs/relations.md) describes the optional feed behind the Related tab, with
  an example in `examples/`.

## Develop

[AGENTS.md](AGENTS.md) covers the layout, the Ruby and Rust test suites, the version rule and how
the `stable` branch moves.
