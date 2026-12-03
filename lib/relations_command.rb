require 'json'
require 'digest'
require 'fileutils'
require 'tmpdir'
require 'open3'
require 'time'
require 'set'
require_relative 'github'
require_relative 'repo_config'
require_relative 'state'
require_relative 'lsp_rows'
require_relative 'checkout_command'
require_relative 'xref_relations'

module GenerateReviewArtifact
  module RelationsCommand
    Refused = Commands::Refused
    Exec = Struct.new(:exit, :timed_out, :error)
    OUTSIDE_FILE_MAX = 400_000
    OUTSIDE_TOTAL_MAX = 12_000_000

    module_function

    def run(arguments, github_for: ->(repo) { GitHub.new(repo) }, start: Dir.pwd)
      force = arguments.include?('--force')
      rest = arguments - ['--force']
      raise ReproUsage, 'relations takes one <owner/repo/number | PR URL | number> and optionally --force' unless rest.size == 1

      state = State.new(State.parse_ref(rest.first))
      repo = CheckoutCommand.repo_of(state)
      config = RepoConfig.new(repo, checkout: start)
      settings = settings(config)
      raise Refused, 'relations.cmd is not set: point it at a relations feed command (config set --repo relations.cmd ...)' if settings['cmd'].empty?

      checkout = CheckoutCommand.recorded(state)
      raise Refused, "no checkout recorded for #{state.key}: run checkout up first" unless checkout && File.directory?(checkout['dir'].to_s)

      github = github_for.call(repo)
      number = CheckoutCommand.number_of(state)
      pull = github.rest("pulls/#{number}")
      head = pull.dig('head', 'sha')
      raise Refused, "checkout of #{state.key} is at #{checkout['head_sha']} but the pull request head is #{head}: run checkout finish, then checkout up" unless checkout['head_sha'] == head

      merge_base = github.rest("compare/#{pull.dig('base', 'sha')}...#{head}")['merge_base_commit']['sha']
      files = github.rest_all("pulls/#{number}/files")
      changed = files.map { it['filename'] }
      manifest_lines = added_lines(files.find { it['filename'] == 'package.json' }&.dig('patch'))
      identity = { 'head_sha' => head, 'merge_base' => merge_base }
      feed_identity, identity_failure = identify(settings)
      path = File.join(state.dir, 'relations.json')
      if identity_failure
        write(path, { 'version' => 4, 'source' => 'failed', 'reason' => identity_failure }.merge(identity, 'built_at' => Time.now.utc.iso8601))
        warn identity_failure
        return 1
      end

      identity['digest'] = digest(settings, feed_identity)
      cached = cached(path)
      if !force && cached && cached['version'] == 4 && cached.key?('outside') && cached.key?('js') && cached.dig('js', 'source') != 'failed' && cached.key?('gems') && cached.dig('gems', 'source') != 'failed' && cached['source'] == 'xref' && identity.all? { |key, value| cached[key] == value }
        puts path
        return 0
      end

      result = feed(settings, checkout['dir'], changed)
      if result.is_a?(String)
        write(path, { 'version' => 4, 'source' => 'failed', 'reason' => result }.merge(identity, 'built_at' => Time.now.utc.iso8601))
        warn result
        return 1
      end

      js = result['js'].is_a?(Hash) ? result['js'] : { 'source' => 'off' }
      gems = result['gems'].is_a?(Hash) ? result['gems'] : { 'source' => 'off' }
      edges = result['edges']
      kept = edges.reject { it['kind'] == 'js.import' && it.dig('to', 'path') == 'package.json' && !manifest_lines.include?(it.dig('to', 'line')) }
      js['manifest_dropped'] = edges.size - kept.size if js['source'] == 'js-xref'
      warn "js-xref: #{js['reason']}" if js['source'] == 'failed'
      folded = XrefRelations.fold(kept, changed:, read: ->(file) { read_text(checkout['dir'], file) })
      outside = write_outside(state.dir, checkout['dir'], folded['edges'], changed, Array(gems['dirs']), settings['gems_private'])
      write(path, { 'version' => 4, 'source' => 'xref' }.merge(identity, 'built_at' => Time.now.utc.iso8601,
                                                                'walk_errors' => result.dig('stats', 'walk_errors'),
                                                                'plugins' => result.dig('stats', 'plugins'),
                                                                'unmapped' => folded['unmapped'], 'dropped' => result['dropped'], 'edges' => folded['edges'], 'outside' => outside, 'js' => js, 'gems' => gems.except('dirs'), 'gaps' => Array(result.dig('official', 'gaps'))))
      puts path
      0
    end

    def added_lines(patch)
      lines = Set.new
      line = 0
      patch.to_s.each_line do |text|
        if (header = text.match(/\A@@ -\d+(?:,\d+)? \+(\d+)/))
          line = header[1].to_i
        elsif text.start_with?('+')
          lines << line
          line += 1
        elsif text.start_with?(' ')
          line += 1
        end
      end
      lines
    end

    def write_outside(state_dir, dir, edges, changed, gem_dir_list = [], gems_private = [])
      counts = Hash.new(0)
      edges.each do |edge|
        gem = edge['to']['gem']
        counts[edge['from']['path']] += 1 unless changed.include?(edge['from']['path'])
        if gem
          counts["gem:#{gem}/#{edge['to']['path']}"] += 1
        elsif !changed.include?(edge['to']['path'])
          counts[edge['to']['path']] += 1
        end
      end
      gem_dirs = gem_dir_list.map(&:to_s).reject(&:empty?).to_h { [File.basename(it), it] }
      texts = {}
      total = 0
      counts.sort_by { |file, count| [-count, file] }.each do |file, _|
        text = if file.start_with?('gem:')
                 gem, path = file.delete_prefix('gem:').split('/', 2)
                 gems_private.include?(gem[/\A(.*?)-\d/, 1] || gem) || !gem_dirs.key?(gem) ? nil : read_text(gem_dirs[gem], path)
               else
                 read_text(dir, file)
               end
        next if text.nil? || text.bytesize > OUTSIDE_FILE_MAX
        break if total + text.bytesize > OUTSIDE_TOTAL_MAX

        total += text.bytesize
        texts[file] = text
      end
      names = texts.transform_values { "rel-#{Digest::SHA256.hexdigest(it)[0, 16]}.txt" }
      swap_related_files(state_dir, texts.to_h { |file, text| [names[file], text] })
      names
    end

    def swap_related_files(state_dir, files)
      FileUtils.mkdir_p(state_dir)
      fresh = Dir.mktmpdir('related-files-new', state_dir)
      files.each { |name, text| File.write(File.join(fresh, name), text) }
      File.chmod(0o755, fresh)
      target = File.join(state_dir, 'related-files')
      old = "#{target}-old.#{Process.pid}"
      File.rename(target, old) if File.exist?(target)
      File.rename(fresh, target)
      FileUtils.rm_rf(old)
    end

    def settings(config)
      {
        'cmd' => Array(config.value('relations.cmd')),
        'gems_private' => config.value('relations.gems_private'),
        'timeout' => config.value('relations.timeout')
      }
    end

    def digest(settings, identity)
      Digest::SHA256.hexdigest(JSON.generate([settings['cmd'], identity, settings['gems_private'], settings['timeout']]))
    end

    def identify(settings)
      Dir.mktmpdir('relations-identity') do |tmp|
        stdout = File.join(tmp, 'stdout.txt')
        err = File.join(tmp, 'err.txt')
        result = execute([*settings['cmd'], '--identity'], env, err, settings['timeout'], stdout)
        reason = result.error || (result.timed_out ? "timed out after #{settings['timeout']} s" : nil) || (result.exit.zero? ? nil : failure_reason(err, result.exit))
        reason ? [nil, reason] : [File.binread(stdout).force_encoding('UTF-8').scrub.strip, nil]
      end
    end

    def feed(settings, dir, changed)
      Dir.mktmpdir('relations') do |tmp|
        out = File.join(tmp, 'out.json')
        err = File.join(tmp, 'err.txt')
        list = File.join(tmp, 'changed.txt')
        File.write(list, changed.map { "#{it}\n" }.join)
        result = execute([*settings['cmd'], dir, '--changed', list, '--out', out], env, err, settings['timeout'])
        return result.error if result.error
        return "timed out after #{settings['timeout']} s" if result.timed_out
        return failure_reason(err, result.exit) unless result.exit.zero?

        data = parse(out)
        next data if data.is_a?(String)

        gems = data['gems'].is_a?(Hash) ? data['gems'] : {}
        edges, dropped = LspRows.edges(data['edges'], dir, Array(gems['dirs']))
        data.merge('edges' => edges, 'dropped' => dropped)
      end
    end

    def env = ENV.to_h.slice('PATH', 'HOME', 'LANG')

    def execute(argv, env, err, timeout, stdout = nil)
      pid = Process.spawn(env, *argv, unsetenv_others: true, in: File::NULL, out: stdout ? [stdout, 'w'] : File::NULL, err: [err, 'w'], pgroup: true)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        done, status = Process.wait2(pid, Process::WNOHANG)
        return Exec.new(status.exitstatus || 128 + status.termsig, false, nil) if done

        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.02
      end
      begin
        Process.kill('KILL', -pid)
      rescue Errno::ESRCH
        nil
      end
      Process.wait(pid)
      Exec.new(nil, true, nil)
    rescue SystemCallError => e
      Exec.new(nil, false, "could not start #{argv.first}: #{e.message}")
    end

    def failure_reason(err, code)
      lines = File.binread(err).force_encoding('UTF-8').scrub.lines.map(&:strip).reject(&:empty?)
      line = lines.last
      line ? "#{line[0, 200]} (exit #{code})" : "exited #{code}"
    end

    def parse(out)
      data = JSON.parse(File.read(out))
      data.is_a?(Hash) && data['edges'].is_a?(Array) ? data : 'output was not the expected JSON'
    rescue JSON::ParserError, SystemCallError
      'output was not valid JSON'
    end

    def read_text(dir, file)
      text = File.read(File.join(dir, file))
      text.force_encoding('UTF-8').scrub
    rescue SystemCallError
      nil
    end

    def cached(path)
      data = JSON.parse(File.read(path))
      data.is_a?(Hash) ? data : nil
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def write(path, data)
      FileUtils.mkdir_p(File.dirname(path))
      tmp = "#{path}.#{Process.pid}.#{rand(1_000_000)}"
      File.write(tmp, "#{JSON.generate(data)}\n")
      File.rename(tmp, path)
    end
  end
end
