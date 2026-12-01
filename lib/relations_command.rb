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
      exe = config.value('relations.exe') || raise(Refused, 'relations.exe is not set: point it at the rubydex-xref executable (config set --repo relations.exe <path>)')
      exe = File.expand_path(exe, start)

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
      settings = settings(config, start)
      gems, gem_paths = analyse_gems(settings, checkout['dir'])
      identity = { 'head_sha' => head, 'merge_base' => merge_base, 'digest' => digest(settings), 'gems_sha' => gem_paths && Digest::SHA256.hexdigest(gem_paths) }
      path = File.join(state.dir, 'relations.json')
      cached = cached(path)
      if !force && cached && cached['version'] == 3 && cached.key?('outside') && cached.key?('js') && cached.dig('js', 'source') != 'failed' && cached.key?('gems') && cached.dig('gems', 'source') != 'failed' && cached['source'] == 'xref' && identity.all? { |key, value| cached[key] == value }
        puts path
        return 0
      end

      result = analyse(exe, settings, checkout['dir'], gem_paths)
      if result.is_a?(String)
        write(path, { 'version' => 3, 'source' => 'failed', 'reason' => result }.merge(identity, 'built_at' => Time.now.utc.iso8601))
        warn result
        return 1
      end

      js, js_edges = analyse_js(settings, checkout['dir'])
      kept = js_edges.reject { it['kind'] == 'js.import' && it.dig('to', 'path') == 'package.json' && !manifest_lines.include?(it.dig('to', 'line')) }
      js['manifest_dropped'] = js_edges.size - kept.size if js['source'] == 'js-xref'
      warn "js-xref: #{js['reason']}" if js['source'] == 'failed'
      folded = XrefRelations.fold(result['edges'] + kept, changed:, read: ->(file) { read_text(checkout['dir'], file) })
      outside = write_outside(state.dir, checkout['dir'], folded['edges'], changed, gem_paths, settings['gems_private'])
      write(path, { 'version' => 3, 'source' => 'xref' }.merge(identity, 'built_at' => Time.now.utc.iso8601,
                                                                'walk_errors' => result.dig('stats', 'walk_errors'),
                                                                'plugins' => result.dig('stats', 'plugins'),
                                                                'unmapped' => folded['unmapped'], 'edges' => folded['edges'], 'outside' => outside, 'js' => js, 'gems' => gems))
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

    def write_outside(state_dir, dir, edges, changed, gem_paths = nil, gems_private = [])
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
      gem_dirs = gem_paths.to_s.lines.map(&:strip).reject(&:empty?).to_h { [File.basename(it), it] }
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

    def settings(config, start)
      {
        'exe' => File.expand_path(config.value('relations.exe'), start),
        'ruby' => config.value('relations.ruby'),
        'gem_path' => config.value('relations.gem_path'),
        'plugin_paths' => Array(config.value('relations.plugin_paths')).map { File.expand_path(it, start) },
        'plugins' => Array(config.value('relations.plugins')),
        'rules' => Array(config.value('relations.rules')).map { File.expand_path(it, start) },
        'js_exe' => config.value('relations.js_exe') && File.expand_path(config.value('relations.js_exe'), start),
        'node' => config.value('relations.node'),
        'gems_cmd' => Array(config.value('relations.gems_cmd')),
        'gems_private' => config.value('relations.gems_private'),
        'timeout' => config.value('relations.timeout')
      }
    end

    def digest(settings)
      rules = settings['rules'].map { File.file?(it) ? Digest::SHA256.file(it).hexdigest : nil }
      Digest::SHA256.hexdigest(JSON.generate([settings, rules, code_digest(settings), *js_digest(settings)]))
    end

    def code_digest(settings)
      roots = [File.dirname(File.dirname(settings['exe'])), *settings['plugin_paths']]
      roots << File.dirname(File.dirname(settings['js_exe'])) if settings['js_exe']
      roots = roots.uniq.select { Dir.glob(File.join(it, '{*.gemspec,package.json}')).any? }
      files = roots.flat_map { Dir.glob(File.join(it, '{lib,exe,bin}/**/*')) } + [settings['exe'], settings['js_exe']].compact
      pairs = files.uniq.select { File.file?(it) }.sort.map { [it, Digest::SHA256.file(it).hexdigest] }
      gems = settings['gem_path'].to_s.split(File::PATH_SEPARATOR).flat_map { Dir.glob(File.join(it, 'gems', '*')) }.map { File.basename(it) }.sort
      Digest::SHA256.hexdigest(JSON.generate([pairs, gems]))
    end

    def js_digest(settings)
      js_exe = settings['js_exe']
      return [] unless js_exe

      lock = File.join(File.dirname(File.dirname(js_exe)), 'package-lock.json')
      [File.file?(lock) ? Digest::SHA256.file(lock).hexdigest : nil, node_version(settings)]
    end

    def node_version(settings)
      out, status = Open3.capture2(env(settings), settings['node'], '--version', unsetenv_others: true, err: File::NULL, stdin_data: '')
      status.success? ? out.strip : nil
    rescue SystemCallError
      nil
    end

    def analyse_js(settings, dir)
      js_exe = settings['js_exe']
      return [{ 'source' => 'off' }, []] unless js_exe

      result = run_js(js_exe, settings, dir)
      return [{ 'source' => 'failed', 'reason' => result }, []] if result.is_a?(String)

      [{ 'source' => 'js-xref', 'edges' => result['edges'].size }, result['edges']]
    end

    def run_js(js_exe, settings, dir)
      return "#{js_exe} does not exist" unless File.file?(js_exe)

      Dir.mktmpdir('relations-js') do |tmp|
        out = File.join(tmp, 'out.json')
        err = File.join(tmp, 'err.txt')
        result = execute([settings['node'], js_exe, dir, out], env(settings), err, settings['timeout'])
        return result.error if result.error
        return "timed out after #{settings['timeout']} s" if result.timed_out
        return failure_reason(err, result.exit, nil) unless result.exit.zero?

        data = parse(out)
        return data if data.is_a?(String)

        errors = data['errors']
        return data unless errors.is_a?(Array) && errors.any?

        first = errors.first
        "could not parse #{errors.size} files, first #{first['path']}: #{first['message']}"[0, 200]
      end
    end

    def analyse_gems(settings, dir)
      return [{ 'source' => 'off' }, nil] if settings['gems_cmd'].empty?

      Dir.mktmpdir('relations-gems') do |tmp|
        paths = File.join(tmp, 'paths.txt')
        stdout = File.join(tmp, 'stdout.txt')
        err = File.join(tmp, 'err.txt')
        result = execute([*settings['gems_cmd'], dir, '--paths-out', paths], env(settings), err, settings['timeout'], stdout)
        reason = result.error || (result.timed_out ? "timed out after #{settings['timeout']} s" : nil) || (result.exit.zero? ? nil : failure_reason(err, result.exit, nil))
        reason ||= "#{settings['gems_cmd'].first} wrote no paths file" unless File.file?(paths)
        return [{ 'source' => 'failed', 'reason' => reason }, nil] if reason

        text = File.binread(paths)
        summary = JSON.parse(File.readlines(stdout).map(&:strip).reject(&:empty?).last.to_s)
        missing = summary.is_a?(Hash) && summary['missing'].is_a?(Array) ? summary['missing'] : []
        [{ 'source' => 'store', 'paths' => text.lines.size, 'missing' => missing }, text]
      rescue JSON::ParserError
        [{ 'source' => 'store', 'paths' => text.lines.size, 'missing' => [] }, text]
      end
    end

    def analyse(exe, settings, dir, gem_paths = nil)
      return "#{exe} does not exist" unless File.file?(exe)

      Dir.mktmpdir('relations') do |tmp|
        out = File.join(tmp, 'out.json')
        err = File.join(tmp, 'err.txt')
        gems_file = File.join(tmp, 'gems.txt')
        File.binwrite(gems_file, gem_paths) if gem_paths
        argv = [settings['ruby'], exe, '--no-plugins', *settings['plugin_paths'].flat_map { ['--plugin-path', it] },
                *settings['plugins'].flat_map { ['--plugin', it] }, *settings['rules'].flat_map { ['--rules', it] },
                *(gem_paths ? ['--gem-paths', gems_file, '--gem-edges'] : []), dir, out]
        result = execute(argv, env(settings), err, settings['timeout'])
        return result.error if result.error
        return "timed out after #{settings['timeout']} s" if result.timed_out
        return failure_reason(err, result.exit) unless result.exit.zero?

        parse(out)
      end
    end

    def env(settings)
      base = ENV.to_h.slice('PATH', 'HOME', 'LANG')
      settings['gem_path'] ? base.merge('GEM_PATH' => settings['gem_path']) : base
    end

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

    def failure_reason(err, code, preferred = 'rubydex-xref:')
      lines = File.binread(err).force_encoding('UTF-8').scrub.lines.map(&:strip).reject(&:empty?)
      line = (preferred && lines.reverse.find { it.start_with?(preferred) }) || lines.last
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
