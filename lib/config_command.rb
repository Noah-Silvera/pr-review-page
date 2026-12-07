require 'json'
require 'fileutils'
require 'tmpdir'
require_relative 'auto_update'
require_relative 'config'
require_relative 'local_terms'
require_relative 'plugin_info'
require_relative 'commands'
require_relative 'repo_config'

module GenerateReviewArtifact
  # `config show|set|unset`: reads and writes the keys of the config file, so a person (or Claude
  # on their behalf) never edits the JSON by hand. Only the key asked for changes.
  module ConfigCommand
    Refused = Commands::Refused

    KEYS = {
      'site_url' => { env: 'REVIEW_SITE_URL', kind: :url, about: 'address of an existing review server; unset = start one on 127.0.0.1 when needed' },
      'page_url' => { env: 'REVIEW_SITE_PAGE_URL', kind: :url, about: 'address printed in links when it differs from site_url' },
      'server_bin' => { env: 'REVIEW_SITE_BIN', kind: :file, about: 'a local server binary; unset = download the pinned release' },
      'terms_file' => { env: LocalTerms::ENV_NAMES, kind: :file, about: 'terms that must not appear in a comment, one per line; unset = no check' },
      'extensions' => { env: 'REVIEW_PAGE_EXTENSIONS', kind: :files, about: 'Ruby files that add verbs or a repro publisher; unset = none' }
    }.freeze
    SERVER_KEYS = {
      'server.bind' => { kind: :bind, about: 'ip:port the local server listens on; unset = 127.0.0.1 and a port it keeps' },
      'server.allow_hosts' => { kind: :strings, about: 'Host headers the server accepts; unset = the bind and localhost with its port' },
      'server.db' => { kind: :path, about: 'the server database file; unset = reviews.sqlite3 in the state directory' },
      'server.backup.on' => { kind: :bool, about: 'daily database backup; unset = yes' },
      'server.backup.dir' => { kind: :path, about: 'where backups go; unset = backups next to the database' },
      'server.backup.keep' => { kind: :int, range: 1..365, about: 'backups kept; unset = 14' },
      'watch.interval' => { kind: :int, range: 60..86_400, about: 'seconds between GitHub checks of known pages; unset = 300' },
      'watch.repos' => { kind: :strings, about: 'owner/name repos searched for review requests; unset = none' },
      'dispatch.review_command' => { kind: :command, about: "JSON argv started for a new review request ({key} {owner} {repo} {number} {url}); unset = claude -p /#{PluginInfo::NAME}:review {key}" },
      'dispatch.review_settle' => { kind: :int, range: 0..86_400, about: 'seconds a review request must stand before a review starts, 0 = no wait; unset = 1800' },
      'dispatch.round_settle' => { kind: :int, range: 0..86_400, about: 'seconds a pull request must stay unchanged before a round starts, 0 = no wait; unset = 1800' },
      'dispatch.round_command' => { kind: :command, about: "JSON argv started for a new review round; unset = claude -p /#{PluginInfo::NAME}:round {key}" }
    }.freeze
    USER_KEYS = {
      'auto_update' => { kind: :bool, about: 'keep Claude Code auto-update on for the marketplace this plugin was installed from; unset = left alone' }
    }.freeze
    NESTED_KEYS = SERVER_KEYS.merge(USER_KEYS).freeze
    USAGE = 'config show | config set <key> <value> | config unset <key>   (keys: site_url page_url server_bin terms_file extensions auto_update server.bind server.allow_hosts server.db server.backup.on server.backup.dir server.backup.keep watch.interval watch.repos dispatch.review_command dispatch.round_command dispatch.round_settle dispatch.review_settle; extensions and the list keys take several values)'.freeze

    REPRODUCTIONS_ON = <<~TEXT.freeze

      The page shows only the reproductions your reviews make, so tell your review agent how to
      make them. Paste this into your review skill or agent rules, with your own way of reproducing:

        When a finding of a review on %<repo>s claims behaviour, reproduce it before publishing:
        <how: a test, a script, a walk through the review app>. Record every attempt, including
        one that did not reproduce, in the finding's reproductions list in findings.json, in the
        format of the pr-review-page plugin's docs/reproductions.md, or add it after publishing
        with `review-page reproduction put`.
    TEXT
    REPO_USAGE = 'config show --repo <owner/name> | config set --repo <owner/name> <key> <value...> | config unset --repo <owner/name> <key>'.freeze

    module_function

    def run(arguments, repo: nil)
      arguments, repo = split_repo(arguments) unless repo
      return run_repo(arguments, repo) if repo

      verb, key, *values = arguments
      case verb
      when 'show' then raise Refused, USAGE unless key.nil?
      when 'set' then raise Refused, USAGE if key.nil? || values.empty?
      when 'unset' then raise Refused, USAGE if key.nil? || !values.empty?
      else raise Refused, USAGE
      end
      raise Refused, "unknown key #{key.inspect}. #{USAGE}" if key && !KEYS.key?(key) && !NESTED_KEYS.key?(key)

      send("do_#{verb}", key, values)
    end

    def split_repo(arguments)
      if arguments[1] == '--repo' && arguments.size > 2
        [[arguments[0], *arguments.drop(3)], arguments[2]]
      elsif arguments.size > 2 && arguments[-2] == '--repo'
        [arguments.first(arguments.size - 2), arguments.last]
      else
        [arguments, nil]
      end
    end

    def run_repo(arguments, repo)
      raise Refused, "--repo must be owner/name, not #{repo.inspect}" unless repo.match?(%r{\A[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\z})

      verb, key, *values = arguments
      case verb
      when 'show' then raise Refused, REPO_USAGE unless key.nil?
      when 'set' then raise Refused, REPO_USAGE if key.nil? || values.empty?
      when 'unset' then raise Refused, REPO_USAGE if key.nil? || !values.empty?
      else raise Refused, REPO_USAGE
      end
      raise Refused, "unknown key #{key.inspect}; known: #{RepoConfig::KEYS.keys.join(' ')}" if key && !RepoConfig::KEYS.key?(key)

      send("repo_#{verb}", repo, key, values)
    end

    def repo_show(repo, _key, _values)
      info = RepoConfig.new(repo)
      explained = info.explain
      explained[:known].each do |entry|
        from = entry[:layer] ? "#{entry[:layer]} #{entry[:source]}" : 'default'
        puts "#{entry[:key]}: #{entry[:value].nil? ? '(not set)' : JSON.generate(entry[:value])} [#{from}] #{entry[:about]}"
      end
      explained[:unknown].each { puts "#{it[:key]}: ignored, not a known key (#{it[:layer]})" }
      puts info.team_note
    end

    def repo_set(repo, key, values)
      value = repo_value(key, RepoConfig::KEYS.fetch(key), values)
      user = Config.values
      write(user.merge('repos' => RepoConfig.merge(user['repos'].is_a?(Hash) ? user['repos'] : {}, { repo => RepoConfig.nest(key, value) })))
      puts "#{repo} #{key} set to #{JSON.generate(value)}"
      puts format(REPRODUCTIONS_ON, repo:) if key == 'reproductions' && value == true
    end

    def repo_unset(repo, key, _values)
      user = Config.values
      repos = user['repos'].is_a?(Hash) ? user['repos'] : {}
      if RepoConfig.dig(repos[repo] || {}, key).nil?
        puts "#{repo} #{key} was not set"
        return
      end
      pruned = prune(repos, [repo, *key.split('.')])
      write(pruned.empty? ? user.except('repos') : user.merge('repos' => pruned))
      puts "#{repo} #{key} removed"
    end

    def prune(hash, path)
      head, *rest = path
      child = rest.empty? ? nil : prune(hash[head], rest)
      child.nil? || child.empty? ? hash.except(head) : hash.merge(head => child)
    end

    def repo_value(key, spec, values)
      many = %i[strings command].include?(spec[:kind])
      raise Refused, "#{key} takes one value" if !many && values.size != 1
      return json_list(key, spec[:kind], values) if values.size == 1 && %i[strings command commands].include?(spec[:kind]) && (values.first.start_with?('[') || spec[:kind] == :commands)

      case spec[:kind]
      when :bool then { 'yes' => true, 'true' => true, 'no' => false, 'false' => false }.fetch(values.first) { raise Refused, "#{key}: #{values.first} is not yes or no" }
      when :int then values.first.match?(/\A\d+\z/) ? values.first.to_i : raise(Refused, "#{key}: #{values.first} is not a whole number")
      when :enum then spec[:values].include?(values.first) ? values.first : raise(Refused, "#{key} must be one of #{spec[:values].join(', ')}")
      when :path then File.expand_path(values.first)
      else many ? values : values.first
      end
    end

    def json_list(key, kind, values)
      list = JSON.parse(values.first)
      shape = kind == :commands ? list.is_a?(Array) && list.all? { |entry| string_list?(entry) } : string_list?(list)
      raise Refused, "#{key} must be #{kind == :commands ? 'a JSON array of arrays of strings' : 'a JSON array of strings'}" unless shape
      raise Refused, "#{key} must not be empty" if kind == :command && list.empty?

      list
    rescue JSON::ParserError => e
      raise Refused, "#{key}: #{e.message}"
    end

    def string_list?(list) = list.is_a?(Array) && list.all?(String)

    def do_show(_key, _values)
      file = Config.values
      KEYS.each do |name, spec|
        env = Array(spec[:env]).find { ENV[it] }
        from = if env then "environment #{env}" elsif file.key?(name) then 'config file' else 'default' end
        value = (env && ENV[env]) || file[name]
        puts "#{name}: #{value.nil? ? '(not set)' : JSON.generate(value)} [#{from}] #{spec[:about]}"
      end
      NESTED_KEYS.each do |name, spec|
        value = Config.dig(*name.split('.'))
        puts "#{name}: #{value.nil? ? '(not set)' : JSON.generate(value)} [#{value.nil? ? 'default' : 'config file'}] #{spec[:about]}"
      end
      puts "config file: #{Config.path}"
    end

    def do_set(key, values)
      return set_nested(key, values) if NESTED_KEYS.key?(key)

      kind = KEYS.fetch(key)[:kind]
      raise Refused, "#{key} takes one value" if kind != :files && values.size != 1

      value = kind == :files ? values.map { File.expand_path(it) } : check(key, kind, values.first)
      write(Config.values.merge(key => value))
      puts "#{key} set to #{JSON.generate(value)}"
    end

    def set_nested(key, values)
      spec = NESTED_KEYS.fetch(key)
      value = repo_value(key, spec, values)
      value = File.expand_path(value) if spec[:kind] == :path
      check_nested(key, spec, value)
      write(RepoConfig.merge(Config.values, RepoConfig.nest(key, value)))
      puts "#{key} set to #{JSON.generate(value)}"
      report_auto_update if key == 'auto_update' && value
    end

    def report_auto_update
      changed = AutoUpdate.apply
      if changed.any?
        puts "auto-update turned on for marketplace #{PluginInfo.install[:marketplace]}: #{changed.join(', ')}"
      elsif AutoUpdate.applicable?
        puts 'auto-update was already on for this marketplace'
      else
        puts 'not applicable: this copy was not installed from a GitHub marketplace, so there is nothing to turn on'
      end
    end

    def check_nested(key, spec, value)
      case spec[:kind]
      when :bind then raise Refused, "#{key} must be ip:port, such as 127.0.0.1:4310" unless value.match?(/\A(\[[0-9a-fA-F:.]+\]|[0-9.]+):\d{1,5}\z/) && value.rpartition(':').last.to_i.between?(1, 65_535)
      when :int then raise Refused, "#{key} must be between #{spec[:range].min} and #{spec[:range].max}" unless spec[:range].cover?(value)
      end
      raise Refused, "#{key}: owner/name entries only" if key == 'watch.repos' && !value.all? { it.match?(%r{\A[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\z}) }
    end

    def do_unset(key, _values)
      current = Config.values
      if NESTED_KEYS.key?(key)
        if RepoConfig.dig(current, key).nil?
          puts "#{key} was not set"
        else
          write(prune(current, key.split('.')))
          puts "#{key} removed"
        end
        return
      end
      unless current.key?(key)
        puts "#{key} was not set"
        return
      end
      write(current.except(key))
      puts "#{key} removed"
    end

    def check(key, kind, value)
      case kind
      when :url
        raise Refused, "#{key} must start with http:// or https://" unless value.match?(%r{\Ahttps?://[^\s/]+})

        value.chomp('/')
      when :file
        path = File.expand_path(value)
        raise Refused, "#{key}: #{path} is not a file" unless File.file?(path)

        path
      end
    end

    def write(hash)
      path = Config.path
      FileUtils.mkdir_p(File.dirname(path))
      Dir.mktmpdir('config', File.dirname(path)) do |tmp|
        file = File.join(tmp, 'config.json')
        File.write(file, "#{JSON.pretty_generate(hash)}\n")
        File.rename(file, path)
      end
    end
  end
end
