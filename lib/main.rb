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
require_relative 'registry'
require_relative 'from_code_review'
require_relative 'config_command'

USAGE = <<~TEXT.freeze
  usage: generate-review-artifact build --findings <findings.json> --out <dir> [--previous <old review-data.json>]
         generate-review-artifact publish --dir <dir> [--replace [--no-sync]]
         generate-review-artifact sync --key <owner/repo/n> [--out <dir>] [--apply private] [--apply public --confirm <hash>]
         generate-review-artifact findings from-code-review --input <report.json> --repo <owner/name> --pr <n> --out <findings.json> [--tag blocking|non-blocking|if-minor]
         generate-review-artifact threads --key <owner/repo/n>
         generate-review-artifact answer --key <owner/repo/n> --thread <id> --text-file <file>
         generate-review-artifact serve start|stop|status|ensure|install|uninstall
         generate-review-artifact config show|set <key> <value>|unset <key>
         generate-review-artifact settings [get [<key>]|set <key> yes|no|<n>]
         generate-review-artifact sync --dump <dir> --out <dir> [--apply private] [--apply public --confirm <hash>]
  build writes <out>/review-data.json (publish beside the page) and <out>/writes.json (seed the db). --previous carries
  commits the PR no longer has (and their findings) into rewritten_commits.
  publish puts <dir>/build on the review site (refuses when the page exists), seeds its docs, syncs once, writes <dir>/url.
  publish --replace swaps the files of an existing page: only review/meta is rewritten, missing docs are created, the reviewer's docs stay;
  --no-sync skips the sync.
  sync --key reads the site, compares it with GitHub, applies what --apply allows and writes the db updates back to the
  site (and <out>/plan.json). sync --dump is the legacy form for claude.ai pages: it reads a db dump and writes <out>/writes.json.
  serve ensure prints the server's URL, starting it if needed; serve install makes the user's service manager (systemd user units, launchd) own the port and start the server on the first request, so links survive restarts and idle exits (serve exec is what that service runs); serve uninstall goes back to starting on demand.
  serve runs a local review-site on 127.0.0.1 for you (a port it keeps across restarts, 15 minutes idle exit, state in ~/.local/state/framework-review-page): start prints its URL, status exits 0 running or 1 stopped.
  With no site_url (config file or REVIEW_SITE_URL), publish, sync and the rest start it by themselves. The binary is REVIEW_SITE_BIN, server_bin in the config file, ~/.local/bin/review-site, or review-site on PATH.
  config shows each config-file key with where its value comes from, and sets or removes one key without touching the others (extensions takes several paths).
  settings reads or changes the review server's settings (repro_on_request, repro_attempts, repro_eager); they apply to every review on that server, and a server that cannot be asked is exit 3, never a default.
  findings from-code-review maps a code review's reported findings to a findings.json; each finding's commit is the PR commit that last touched its line (git blame in the current checkout, else the last PR commit touching the file).
  threads prints the question threads; answer appends Claude's reply to one. The site address, the address in printed links and the terms list come from site_url, page_url and terms_file in ~/.config/framework-review-page/config.json ($XDG_CONFIG_HOME if set); REVIEW_SITE_URL, REVIEW_SITE_PAGE_URL and GENERATE_REVIEW_ARTIFACT_LOCAL_TERMS override them.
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
  GenerateReviewArtifact::Registry.load_extensions
rescue GenerateReviewArtifact::ExtensionError, GenerateReviewArtifact::Config::Invalid => e
  warn "generate-review-artifact: #{e.message}"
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
  o.on('--text-file FILE') { options[:text_file] = it }
end
extension_verb = GenerateReviewArtifact::Registry.verbs[command]
own_parser = command == 'findings'
begin
  parser.parse!(arguments) unless extension_verb || own_parser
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
  when 'findings'
    usage! unless arguments.shift == 'from-code-review'
    GenerateReviewArtifact::FromCodeReview.run(arguments, github_for:)
  when 'config'
    GenerateReviewArtifact::ConfigCommand.run(arguments)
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
    when 'ensure'
      puts serve.ensure_running
    when 'install'
      puts serve.install_service
      warn 'installed: the review server now starts by itself when a link is opened'
    when 'uninstall'
      warn(serve.uninstall_service ? 'uninstalled: the server starts on demand again' : 'not installed')
    when 'exec'
      serve.exec_server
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
    usage! unless extension_verb
    extension_verb.handler.call(arguments, site:, github_for:)
  end
rescue GenerateReviewArtifact::Build::Refused, GenerateReviewArtifact::Sync::Refused, GenerateReviewArtifact::Commands::Refused, GenerateReviewArtifact::FromCodeReview::Refused => e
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
