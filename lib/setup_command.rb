require 'json'
require 'fileutils'
require 'time'
require_relative 'config'
require_relative 'plugin_info'
require_relative 'repro_config'

module GenerateReviewArtifact
  module SetupCommand
    UPGRADES = File.join(__dir__, 'upgrades.json')

    module_function

    def run(arguments, out: $stdout, version: PluginInfo.version, upgrades: UPGRADES, update: -> { PluginInfo.update }, now: Time.now)
      json = arguments.include?('--json')
      case arguments - ['--json']
      when ['status']
        report = status(version:, upgrades:).merge('update' => update.call)
        out.puts(json ? JSON.pretty_generate(report) : describe(report))
      when ['done']
        raise ReproUsage, 'setup done: this copy has no plugin version to record' unless version

        FileUtils.mkdir_p(File.dirname(record_path))
        File.write(record_path, JSON.pretty_generate('version' => version, 'at' => now.utc.iso8601))
        out.puts "setup recorded at #{version}"
      else
        raise ReproUsage, 'setup takes status [--json] or done'
      end
      0
    end

    def status(version:, upgrades: UPGRADES)
      set_up_at = File.file?(record_path) ? JSON.parse(File.read(record_path))['version'] : nil
      setup_due = set_up_at.nil? && !File.file?(Config.path)
      {
        'version' => version,
        'set_up_at' => set_up_at,
        'setup_due' => setup_due,
        'upgrade' => setup_due || version.nil? ? [] : pending(set_up_at || '0.0.0', version, upgrades)
      }
    end

    def gate(env: ENV, out: $stderr, version: PluginInfo.version, upgrades: UPGRADES)
      return 0 if env['REVIEW_PAGE_UNATTENDED'] == '1'

      report = status(version:, upgrades:)
      return 0 unless report['setup_due'] || report['upgrade'].any?

      out.puts 'review-page: blocked: no other review-page command runs until this is answered with the user ' \
               "and `review-page setup done` has run.\n#{describe(report)}"
      4
    rescue JSON::ParserError, SystemCallError
      0
    end

    def pending(from, to, upgrades)
      JSON.parse(File.read(upgrades)).filter_map do |entry|
        next unless PluginInfo.newer?(entry['version'], from) && !PluginInfo.newer?(entry['version'], to)

        keys = Array(entry['keys']).select { Config.dig(*it.split('.')).nil? }
        settings = Array(entry['settings'])
        entry.merge('keys' => keys, 'settings' => settings) unless keys.empty? && settings.empty?
      end
    end

    def describe(report)
      lines = []
      if report['setup_due']
        lines << 'setup due: the review page has not been set up for this user. ' \
                 "Run the skill's Guided setup with the user, then `review-page setup done`."
      elsif report['upgrade'].any?
        lines << "upgrade due: set up at #{report['set_up_at'] || 'an earlier version'}, now #{report['version']}. " \
                 'Ask the user about each item below the way Guided setup does, then run `review-page setup done`:'
        report['upgrade'].each do |entry|
          names = entry['keys'].map { "key #{it}" } + entry['settings'].map { "setting #{it}" }
          lines << "  - #{entry['version']}: #{names.join(', ')}: #{entry['note']}"
        end
      end
      if (update = report['update'])
        lines << "update available: #{update['latest']} (this is #{update['version']}). Tell the user to run " \
                 "#{update['commands'].map { "`#{it}`" }.join(', then ')}, and to start a new session."
      end
      lines.empty? ? "nothing due (#{report['version']})" : lines.join("\n")
    end

    def record_path = File.join(ENV['XDG_STATE_HOME'] || File.expand_path('~/.local/state'), 'framework-review-page', 'setup.json')
  end
end
