require 'json'
require 'open3'
require_relative 'config'

module GenerateReviewArtifact
  class RepoConfig
    TEAM_FILE = '.review-page.json'.freeze

    KEYS = {
      'local_dir' => { kind: :path, default: nil, about: 'your clone of this repository, used when a command does not run inside one' },
      'remote' => { kind: :string, default: 'origin', about: 'the git remote that names this repository in your clones: a clone is matched against it and pull request heads are fetched from it; read from your user config only' },
      'reproductions' => { kind: :bool, default: false, about: 'the reproduction rule: a finding that claims behaviour needs reproduction steps or a reproduction that ran before it posts; taken when the page is built' },
      'repro.runner' => { kind: :enum, values: %w[auto command none], default: 'none', about: 'how reproductions run; none = off' },
      'repro.classifier' => { kind: :enum, values: %w[junit exit_code rspec], default: 'exit_code', about: 'how a reproduction run is judged: junit reads the JUnit XML report written to {report}, exit_code the exit status, rspec the RSpec JSON report written to {json_out} (RSpec projects only)' },
      'repro.guidance' => { kind: :string, default: nil, about: "where this repo's spec-writing guidance lives" },
      'repro.setup' => { kind: :commands, default: [], about: 'commands run in the temporary checkout before the test, each an argument list' },
      'repro.test_command' => { kind: :command, default: nil, about: 'auto runner: the test command, with {path} (the reproduction file, repository-relative), {report} or {json_out}; a reproduction can set its own with repro new --command' },
      'repro.command' => { kind: :command, default: nil, about: 'command runner: one command per run, with {rev} {spec_file} {spec_path} {patch} {json_out} {repo_dir}' },
      'repro.timeout' => { kind: :int, default: 1800, about: 'seconds a reproduction run may take' },
      'repro.display_command' => { kind: :string, default: nil, about: 'the test command shown to readers, with {path}' },
      'repro.publish.branch_prefix' => { kind: :string, default: nil, about: 'prefix of the branches reproductions are published on; unset = <your GitHub login>/repro/' },
      'repro.publish.trailers' => { kind: :strings, default: [], about: 'lines added last to every published commit message' },
      'repro.publish.skip_ci' => { kind: :bool, default: true, about: 'add [skip ci] to published commit messages' },
      'repro.publish.auto' => { kind: :bool, default: false, about: 'publish each reproduced repro to its branch when repro upload runs, without waiting for a sync' },
      'repro.publish.run_hints' => { kind: :strings, default: ['git'], about: 'how the message tells readers to run the spec: git, jj or both' },
      'repro.publish.check_command' => { kind: :command, default: nil, about: 'run before every publish with the message file and each published file appended; non-zero refuses' },
      'round.specs' => { kind: :enum, values: %w[auto static], default: 'auto', about: 'auto = a round runs specs when there is new code and a repro runner; static = never' },
      'round.reviewer_model' => { kind: :string, default: nil, about: "model that re-reviews new code in a round; unset = the session's model" },
      'review.skills' => { kind: :strings, default: ['code-review'], about: 'skills a review runs against the pull request, in order; each result is merged into one page' },
      'review.checkout' => { kind: :string, default: 'auto', about: 'auto = a detached worktree of the pull request head from your local checkout; command = review.checkout_command makes it' },
      'review.checkout_command' => { kind: :command, default: nil, about: 'command checkout: prints the checkout directory as its last stdout line; {key} {owner} {repo} {number} {head_ref} {head_sha}' },
      'review.files_checkout_command' => { kind: :command, default: nil, about: 'command checkout: what checkout up --files-only runs, for work that only reads files (relations); same placeholders and output as review.checkout_command; unset = review.checkout_command' },
      'review.checkout_timeout' => { kind: :int, default: 1800, about: 'seconds review.checkout_command or review.finish_command may take; the whole process group is stopped after that' },
      'review.finish_command' => { kind: :command, default: nil, about: 'command checkout: run by checkout finish; same placeholders plus {dir}' },
      'relations.cmd' => { kind: :strings, default: [], about: 'relations feed command (docs/relations.md); run as <command...> --identity and <command...> <checkout> --changed <file> --out <file>; empty = relations refuses' },
      'relations.gems_private' => { kind: :strings, default: %w[sidekiq-pro sidekiq-ent], about: "gems whose files are never put on the page; their Related rows still show; empty = every gem's file can open" },
      'relations.timeout' => { kind: :int, default: 900, about: 'seconds the relations feed command may take' }
    }.freeze

    attr_reader :repo

    def initialize(repo, checkout: Dir.pwd, keys: KEYS)
      @repo = repo
      @checkout = checkout
      @keys = keys
    end

    def self.root_of(start)
      dir = File.expand_path(start)
      loop do
        return dir if File.exist?(File.join(dir, '.git')) || File.exist?(File.join(dir, '.jj'))

        parent = File.dirname(dir)
        return nil if parent == dir

        dir = parent
      end
    end

    def self.origin_repo(root, remote = 'origin')
      out, status = Open3.capture2e('git', '-C', root, 'remote', 'get-url', remote)
      return nil unless status.success?

      match = out.strip.match(%r{github\.com[:/]([^/\s]+)/([^/\s]+?)(?:\.git)?/?\z})
      match && "#{match[1]}/#{match[2]}"
    rescue Errno::ENOENT
      nil
    end

    def self.origin_mismatch(root, repo, remote = new(repo, checkout: root).remote)
      actual = origin_repo(root, remote)
      actual && !actual.casecmp?(repo) ? "checkout is #{actual}" : nil
    end

    def self.nest(path, value) = path.split('.').reverse.reduce(value) { |inner, part| { part => inner } }

    def self.dig(hash, path) = path.split('.').reduce(hash) { |node, part| node.is_a?(Hash) ? node[part] : nil }

    def self.merge(base, over)
      base.merge(over) { |_key, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? merge(a, b) : b }
    end

    def self.leaves(hash, prefix = nil)
      hash.flat_map do |key, value|
        path = [prefix, key].compact.join('.')
        value.is_a?(Hash) && value.any? ? leaves(value, path) : [path]
      end
    end

    def value(key) = self.class.dig(merged, key)

    def layers
      @layers ||= [default_layer, *team_layer, user_layer]
    end

    def explain
      known = @keys.map do |key, spec|
        layer = layers.reverse.find { !self.class.dig(it[:values], key).nil? }
        { key:, value: layer && self.class.dig(layer[:values], key), layer: layer && layer[:name], source: layer && layer[:source], about: spec[:about] }
      end
      unknown = layers.flat_map do |layer|
        self.class.leaves(layer[:values]).reject { @keys.key?(it) }.map { |key| { key:, layer: layer[:name], source: layer[:source] } }
      end
      { known:, unknown: }
    end

    def team_note
      return "team file: #{team_path}" if team_path && !team_skip
      return "team file #{team_path} skipped: #{team_skip}" if team_skip

      "no #{TEAM_FILE} found from #{@checkout}"
    end

    def remote = self.class.dig(self.class.merge(default_layer[:values], user_layer[:values]), 'remote') || 'origin'

    private

    def merged = layers.reduce({}) { |acc, layer| self.class.merge(acc, layer[:values]) }

    def default_layer
      values = @keys.reduce({}) { |acc, (key, spec)| spec[:default].nil? ? acc : self.class.merge(acc, self.class.nest(key, spec[:default])) }
      { name: 'default', source: 'built in', values:, skipped: nil }
    end

    def team_layer
      return [] unless team_path

      return [{ name: 'repo file', source: team_path, values: {}, skipped: team_skip }] if team_skip

      [{ name: 'repo file', source: team_path, values: read_json(team_path), skipped: nil }]
    end

    def user_layer
      repos = Config.values['repos']
      values = repos.is_a?(Hash) && repos[repo].is_a?(Hash) ? repos[repo] : {}
      { name: 'user config', source: "repos.#{repo} in #{Config.path}", values:, skipped: nil }
    end

    def read_json(path)
      parsed = JSON.parse(File.read(path))
      raise Config::Invalid, "#{path}: expected a JSON object" unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError => e
      raise Config::Invalid, "#{path}: #{e.message}"
    end

    def team_path
      return @team_path if defined?(@team_path)

      root = checkout_root
      file = root && File.join(root, TEAM_FILE)
      @team_path = file && File.file?(file) ? file : nil
    end

    def team_skip
      return @team_skip if defined?(@team_skip)

      @team_skip = team_path && origin_mismatch
    end

    def checkout_root = self.class.root_of(@checkout)

    def origin_mismatch = self.class.origin_mismatch(checkout_root, repo, remote)
  end
end
