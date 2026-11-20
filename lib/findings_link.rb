require 'json'
require 'optparse'
require_relative 'code_links'
require_relative 'commands'
require_relative 'findings_merge'
require_relative 'gem_links'
require_relative 'github'
require_relative 'repro_vcs'
require_relative 'schema'
require_relative 'state'

module GenerateReviewArtifact
  module FindingsLink
    Refused = Commands::Refused

    USAGE = 'findings link --findings <findings.json> --out <findings.json> (--key <owner/repo/n> | --git-dir <dir> --head <sha> --base <sha> [--main <sha>]) [--report <file>]'.freeze
    FIELDS = %w[discussion suggestion reproduction_steps].freeze

    module_function

    def run(arguments, github_for: ->(repo) { GitHub.new(repo) }, gem_fetcher: GemLinks::Fetcher.new)
      options = {}
      rest = OptionParser.new do |o|
        %w[findings out key git-dir head base main report].each { |name| o.on("--#{name} VALUE") { options[name] = it } }
      end.parse(arguments)
      shas = %w[git-dir head base main].select { options[it] }
      raise Refused, USAGE unless options['findings'] && options['out'] && rest.empty?
      raise Refused, USAGE unless options['key'] ? shas.empty? : %w[git-dir head base].all? { options[it] }

      options.merge!(from_checkout(options['key'], github_for)) if options['key']

      doc = FindingsMerge.read(options['findings'])
      pr = doc['pr'] || options['key'] && key_pr(options['key'])
      repo = pr&.dig('repo')
      raise Refused, "#{options['findings']} has no pr.repo" unless repo.is_a?(String) && !repo.empty?

      gems = GemLinks.new(fetcher: gem_fetcher, cache_dir: File.join(ENV['XDG_CACHE_HOME'] || File.expand_path('~/.cache'), 'framework-review-page', 'gems'))
      code_links = CodeLinks.new(git_dir: options['git-dir'], repo:, head: options['head'], base: options['base'], main: options['main'], check: github_check(github_for), gems:)
      result, report = link(doc, code_links)
      problems = Schema.problems(result.merge('pr' => pr))
      raise Refused, problems.join("\n") if problems.any?

      File.write(options['out'], JSON.pretty_generate(result))
      File.write(options['report'], JSON.pretty_generate(report)) if options['report']
      changed = report['links'].map { it['id'] }.uniq.size
      puts "#{report['links'].size} links in #{changed} findings written to #{options['out']} (#{report['unlinked'].size} left unlinked)"
    rescue OptionParser::ParseError, Errno::ENOENT => e
      raise Refused, "#{e.message}. #{USAGE}"
    end

    def from_checkout(key, github_for)
      state = State.new(key)
      dir = state.checkout_dir || raise(Refused, "no checkout for #{key}; run checkout up #{key} first")
      git_dir = git_dir(dir)
      owner, name, number = State.split(key)
      github = github_for.call("#{owner}/#{name}")
      pr = github.rest("pulls/#{number}")
      head = pr['head']['sha']
      tip = pr['base']['sha']
      base = github.rest("compare/#{tip}...#{head}")['merge_base_commit']['sha']
      { 'git-dir' => git_dir, 'head' => head, 'base' => base, 'main' => (tip if commit?(git_dir, tip)) }
    end

    def key_pr(key)
      owner, name, number = State.split(key)
      { 'repo' => "#{owner}/#{name}", 'number' => number.to_i }
    end

    def git_dir(dir)
      git = File.exist?(File.join(dir, '.git'))
      out, err, status = ReproVcs.capture(*(git ? ['git', '-C', dir, 'rev-parse', '--path-format=absolute', '--git-common-dir'] : ['jj', '-R', dir, 'git', 'root']))
      raise Refused, "#{dir}: no git directory: #{err.strip}" unless status.success? && !out.strip.empty?

      File.expand_path(out.strip, dir)
    end

    def github_check(github_for)
      clients = {}
      lambda do |repo, sha, path, blob|
        github = clients[repo] ||= github_for.call(repo)
        github.rest("contents/#{ERB::Util.url_encode(path).gsub('%2F', '/')}?ref=#{sha}")['sha'] == blob ? nil : 'not on GitHub'
      rescue GitHubError => e
        e.message.include?('HTTP 404') ? 'not on GitHub' : 'could not check GitHub'
      end
    end

    def commit?(git_dir, sha) = ReproVcs.capture('git', '--git-dir', git_dir, 'cat-file', '-e', "#{sha}^{commit}")[2].success?

    def link(doc, code_links)
      report = { 'links' => [], 'unlinked' => [] }
      findings = Array(doc['findings']).map do |finding|
        FIELDS.each_with_object(finding.dup) do |field, rewritten|
          next unless finding[field].is_a?(String)

          result = code_links.rewrite(finding[field], at: finding['commit'])
          rewritten[field] = result['text']
          %w[links unlinked].each { |kind| report[kind].concat(result[kind].map { it.merge('id' => finding['id'], 'field' => field) }) }
        end
      end
      [doc.merge('findings' => findings), report]
    end
  end
end
