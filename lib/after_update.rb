require 'fileutils'
require 'json'
require 'rbconfig'
require 'time'
require_relative 'pages_command'
require_relative 'plugin_info'
require_relative 'repro_migrate'

module GenerateReviewArtifact
  module AfterUpdate
    BIN = File.expand_path('../bin/review-page', __dir__)

    module_function

    def steps(site)
      [
        { id: 'page-code', once: false, call: -> { PagesCommand.run(%w[refresh], site:) } },
        { id: 'repro-docs-2.0', once: true, call: -> { ReproMigrate.run(%w[--all --apply], site:) } }
      ]
    end

    def due?(version:, state_dir: PluginInfo.state_dir)
      record = read(state_dir)
      record['version'] != version || record.fetch('steps', {}).any? { |_, result| !result['ok'] }
    end

    def start(version:, state_dir: PluginInfo.state_dir, installed: PluginInfo.install, spawn: method(:spawn_runner))
      spawn.call(File.join(state_dir, 'after-update.log')) if installed && due?(version:, state_dir:)
    end

    def run(version:, steps:, state_dir:, out: $stdout)
      FileUtils.mkdir_p(state_dir)
      File.open(File.join(state_dir, 'after-update.lock'), File::RDWR | File::CREAT) do |lock|
        unless lock.flock(File::LOCK_EX | File::LOCK_NB)
          out.puts 'after-update: already running'
          return 0
        end

        record = read(state_dir)
        results = record.fetch('steps', {})
        steps.each do |step|
          before = results[step[:id]]
          next if before&.dig('ok') && (step[:once] || before['version'] == version)

          results[step[:id]] = attempt(step, version, before, out)
        end
        write(state_dir, record.merge('version' => version, 'steps' => results))
        results.values.all? { it['ok'] } ? 0 : 1
      end
    end

    def announcement(version:, state_dir: PluginInfo.state_dir)
      record = read(state_dir)
      fresh = record.fetch('steps', {}).reject { |_, result| result['ok'] || result['announced'] }
      return nil if fresh.empty?

      fresh.each_value { it['announced'] = true }
      write(state_dir, record)
      lines = fresh.map { |id, result| "- #{id}: failed (#{result['error']})" }
      "## Review page update steps\n\nAfter the update to #{version}, these steps failed; they run again at the next session start. " \
        "Mention this to the user. The log is #{File.join(state_dir, 'after-update.log')}, and `review-page after-update` runs them now.\n#{lines.join("\n")}"
    end

    def attempt(step, version, before, out)
      error = begin
        code = step[:call].call
        code.to_i.zero? ? nil : "exit #{code}"
      rescue StandardError => e
        "#{e.class}: #{e.message}"
      end
      out.puts(error ? "#{step[:id]}: failed (#{error})" : "#{step[:id]}: done")
      result = { 'version' => version, 'ok' => error.nil?, 'at' => Time.now.utc.iso8601, 'error' => error }.compact
      before && !before['ok'] && before['error'] == error && before['announced'] ? result.merge('announced' => true) : result
    end

    def spawn_runner(log)
      FileUtils.mkdir_p(File.dirname(log))
      pid = Process.spawn(RbConfig.ruby, BIN, 'after-update', in: File::NULL, out: [log, 'a'], err: [log, 'a'], pgroup: true)
      Process.detach(pid)
    end

    def read(state_dir)
      JSON.parse(File.read(File.join(state_dir, 'after-update.json')))
    rescue Errno::ENOENT, JSON::ParserError
      {}
    end

    def write(state_dir, record)
      path = File.join(state_dir, 'after-update.json')
      File.write("#{path}.tmp", JSON.pretty_generate(record))
      File.rename("#{path}.tmp", path)
    end
  end
end
