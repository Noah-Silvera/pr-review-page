require 'json'
require 'fileutils'
require 'optparse'
require_relative 'github'
require_relative 'build'
require_relative 'store'
require_relative 'sync'
require_relative 'site'
require_relative 'serve'
require_relative 'commands'
require_relative 'run_file'

USAGE = <<~TEXT.freeze
  usage: generate-review-artifact build --findings <findings.json> --out <dir> [--previous <old review-data.json>]
         generate-review-artifact publish --dir <dir> [--replace [--no-sync]]
         generate-review-artifact sync --key <owner/repo/n> [--out <dir>] [--apply private] [--apply public --confirm <hash>]
         generate-review-artifact round --dir <dir> --round N --stack up|static|static_after_wait --assess <assess.json> [--findings <findings.json>]
         generate-review-artifact repro --key <owner/repo/n> --dir <state dir>
         generate-review-artifact threads --key <owner/repo/n>
         generate-review-artifact answer --key <owner/repo/n> --thread <id> --text-file <file>
         generate-review-artifact serve start|stop|status
         generate-review-artifact settings [get [<key>]|set <key> yes|no|<n>]
         generate-review-artifact run-file --record <repro record.json> --label <run> [--repo-url <https://github.com/owner/repo>]
         generate-review-artifact sync --dump <dir> --out <dir> [--apply private] [--apply public --confirm <hash>]
  build writes <out>/review-data.json (publish beside the page) and <out>/writes.json (seed the db). --previous carries
  commits the PR no longer has (and their findings) into rewritten_commits.
  publish puts <dir>/build on the review site (refuses when the page exists), seeds its docs, syncs once, writes <dir>/url.
  publish --replace swaps the files of an existing page: only review/meta is rewritten, missing docs are created, the reviewer's docs stay;
  --no-sync skips the sync (unattended rounds).
  sync --key reads the site, compares it with GitHub, applies what --apply allows and writes the db updates back to the
  site (and <out>/plan.json). sync --dump is the legacy form for claude.ai pages: it reads a db dump and writes <out>/writes.json.
  round records one re-review round on the site (assess docs, new findings, then the round doc last); safe to re-run.
  repro writes each <dir>/repro/<finding>.json to the site doc repro/<finding> (never a finding doc); safe to re-run.
  serve runs a local review-site on 127.0.0.1 for you (a port it keeps across restarts, 15 minutes idle exit, state in ~/.local/state/framework-review-page): start prints its URL, status exits 0 running or 1 stopped.
  With no site_url (config file or REVIEW_SITE_URL), publish, sync and the rest start it by themselves. The binary is REVIEW_SITE_BIN, server_bin in the config file, ~/.local/bin/review-site, or review-site on PATH.
  settings reads or changes the review server's settings (repro_on_request, repro_attempts, repro_eager); they apply to every review on that server, and a server that cannot be asked is exit 3, never a default.
  run-file prints one run of a repro record as Markdown (the repro-runs/<run>.md file).
  threads prints the question threads; answer appends Claude's reply to one. The site address, the address in printed links and the terms list come from site_url, page_url and terms_file in ~/.config/framework-review-page/config.json ($XDG_CONFIG_HOME if set); REVIEW_SITE_URL, REVIEW_SITE_PAGE_URL and GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS override them.
  Exit 0 ok, 1 refused, 2 usage, 3 could not check (gh failed or the site is unreachable).
TEXT

def usage!
  warn USAGE
  exit 2
end

command, *arguments = ARGV
options = {}
parser = OptionParser.new do |o|
  o.on('--findings FILE') { options[:findings] = it }
  o.on('--out DIR') { options[:out] = it }
  o.on('--dump DIR') { options[:dump] = it }
  o.on('--apply SCOPE', %w[private public]) { options[:apply] = it }
  o.on('--confirm HASH') { options[:confirm] = it }
  o.on('--dir DIR') { options[:dir] = it }
  o.on('--previous FILE') { options[:previous] = it }
  o.on('--replace') { options[:replace] = true }
  o.on('--no-sync') { options[:sync] = false }
  o.on('--key KEY') { options[:key] = it }
  o.on('--thread ID') { options[:thread] = it }
  o.on('--round N', Integer) { options[:round] = it }
  o.on('--stack STACK', %w[up static static_after_wait]) { options[:stack] = it }
  o.on('--assess FILE') { options[:assess] = it }
  o.on('--text-file FILE') { options[:text_file] = it }
  o.on('--record FILE') { options[:record] = it }
  o.on('--label RUN') { options[:label] = it }
  o.on('--repo-url URL') { options[:repo_url] = it }
end
begin
  parser.parse!(arguments)
rescue OptionParser::ParseError => e
  warn e.message
  usage!
end
usage! if command == 'build' && !options[:out]
usage! if command == 'sync' && !options[:key] && !(options[:out] && options[:dump])
FileUtils.mkdir_p(options[:out]) if options[:out]
github_for = ->(repo) { GenerateReviewArtifact::GitHub.new(repo) }

begin
  site = GenerateReviewArtifact::Site.new
  case command
  when 'build'
    usage! unless options[:findings]
    doc = JSON.parse(File.read(options[:findings]))
    result = GenerateReviewArtifact::Build.new(doc, GenerateReviewArtifact::GitHub.new(doc.dig('pr', 'repo').to_s),
                                                  previous: options[:previous] && JSON.parse(File.read(options[:previous]))).run
    data = result['review_data']
    File.write(File.join(options[:out], 'review-data.json'), JSON.generate(data))
    File.write(File.join(options[:out], 'index.html'), GenerateReviewArtifact::Commands.render_page(data))
    count = GenerateReviewArtifact::Commands.write_docs(options[:out], result['docs'])
    puts "built ##{data['pr']['number']} at #{data['head']['sha'][0, 10]}: #{data['commits'].size} commits, " \
         "#{data['head']['files'].size} files, #{data['blobs'].size} texts, #{count} db docs"
  when 'publish'
    usage! unless options[:dir]
    GenerateReviewArtifact::Commands.publish(site, options[:dir], github: github_for, replace: options[:replace] || false, sync: options[:sync] != false)
  when 'round'
    usage! unless options[:dir] && options[:round] && options[:stack] && options[:assess]
    GenerateReviewArtifact::Commands.round(site, options[:dir], number: options[:round], stack: options[:stack],
                                           assess: JSON.parse(File.read(options[:assess])),
                                           findings: options[:findings] && JSON.parse(File.read(options[:findings])))
  when 'repro'
    usage! unless options[:key] && options[:dir]
    GenerateReviewArtifact::Commands.repro(site, options[:key], options[:dir])
  when 'threads'
    usage! unless options[:key]
    GenerateReviewArtifact::Commands.threads(site, options[:key])
  when 'answer'
    usage! unless options[:key] && options[:thread] && options[:text_file]
    GenerateReviewArtifact::Commands.answer(site, options[:key], options[:thread], File.read(options[:text_file]).strip)
  when 'serve'
    serve = GenerateReviewArtifact::Serve.new
    case arguments.first
    when 'start'
      info = serve.start
      puts info[:url]
      warn(info[:started] ? "started review-site pid #{info[:pid]}" : "already running, pid #{info[:pid]}")
    when 'stop'
      puts(serve.stop ? 'stopped' : 'not running')
    when 'status'
      info = serve.status
      puts(info ? "running #{info[:url]} pid #{info[:pid]}" : 'stopped')
      exit 1 unless info
    else
      usage!
    end
  when 'settings'
    verb = arguments[0] || 'get'
    usage! unless (verb == 'get' && arguments.size <= 2) || (verb == 'set' && arguments.size == 3)
    puts GenerateReviewArtifact::Commands.settings(site, verb, arguments[1], arguments[2])
  when 'run-file'
    usage! unless options[:record] && options[:label]
    record = JSON.parse(File.read(options[:record]))
    usage! unless record.fetch('runs', {}).key?(options[:label])
    print GenerateReviewArtifact::RunFile.new(record, options[:label], repo_url: options[:repo_url]).to_s
  when 'sync'
    usage! if options[:apply] == 'public' && options[:confirm].nil?
    if options[:key]
      GenerateReviewArtifact::Commands.site_sync(site, options[:key], github: github_for, apply: options[:apply], confirm: options[:confirm], out: options[:out])
    else
      store = GenerateReviewArtifact::Store.load(options[:dump])
      github = GenerateReviewArtifact::GitHub.new(store.meta.dig('pr', 'repo').to_s)
      result = GenerateReviewArtifact::Sync.new(store, github).run(apply: options[:apply], confirm: options[:confirm])
      File.write(File.join(options[:out], 'plan.json'), JSON.pretty_generate(result['plan']))
      count = GenerateReviewArtifact::Commands.write_docs(options[:out], result['docs'], store.versions)
      puts result['report']
      puts "#{count} db writes in #{File.join(options[:out], 'writes.json')}"
      exit 1 if result['refused']
    end
  else
    usage!
  end
rescue GenerateReviewArtifact::Build::Refused, GenerateReviewArtifact::Sync::Refused, GenerateReviewArtifact::Commands::Refused => e
  warn "generate-review-artifact: refused: #{e.message}"
  exit 1
rescue GenerateReviewArtifact::GitHubError, GenerateReviewArtifact::Site::Unreachable => e
  warn "generate-review-artifact: could not check: #{e.message}"
  exit 3
rescue GenerateReviewArtifact::Site::Error => e
  warn "generate-review-artifact: refused: #{e.code}: #{e.message}"
  exit 1
rescue GenerateReviewArtifact::Config::Invalid => e
  warn "generate-review-artifact: config file is not valid JSON: #{e.message}"
  exit 2
end
