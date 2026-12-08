require 'fileutils'
require 'json'
require 'shellwords'
require_relative 'after_update'
require_relative 'auto_update'
require_relative 'repro_config'
require_relative 'plugin_info'
require_relative 'round'
require_relative 'setup_command'
require_relative 'state'

module GenerateReviewArtifact
  module HookCommand
    module_function

    def run(arguments, input: $stdin, env: ENV, refresh: -> { refresh_server }, setup: -> { SetupCommand.status(version: PluginInfo.version) },
            auto_update: -> { turn_on_auto_update }, after_update: ->(attended) { start_after_update(attended) },
            skill_version: -> { PluginInfo.install && PluginInfo.version }, changelog: -> { File.read(File.expand_path('../CHANGELOG.md', __dir__)) })
      raise ReproUsage, 'hook takes session-start' unless arguments == ['session-start']

      session_start(input.read, env, refresh:, setup:, auto_update:, after_update:, skill_version:, changelog:)
      0
    rescue ReproUsage
      raise
    rescue StandardError, ScriptError => e
      warn "review-page: hook: #{e.class}: #{e.message}"
      0
    end

    def session_start(text, env, refresh:, setup:, auto_update:, after_update:, skill_version:, changelog:)
      payload = JSON.parse(text)
      raise ArgumentError, 'hook input is not a JSON object' unless payload.is_a?(Hash)

      export_env(env['CLAUDE_ENV_FILE'], 'REVIEW_PAGE_SESSION_ID' => payload['session_id'], 'REVIEW_PAGE_SKILL_VERSION' => skill_version.call)
      turned_on = auto_update_marketplace(auto_update)
      attended = env['REVIEW_PAGE_UNATTENDED'] != '1'
      steps_note = after_update_steps(after_update, attended)
      return unless attended

      review = review_for(payload['cwd'])
      notes = [changelog_note(changelog), restart_note(refresh), steps_note, upgrade_note(setup), turned_on && auto_update_note(turned_on), review && context_for(review)].compact
      puts notes.join("\n\n") unless notes.empty?
    end

    def refresh_server
      require_relative 'serve'
      Serve.new.refresh_service
    end

    def restart_note(refresh)
      return nil unless refresh.call

      "## Review page server restarted\n\nThe plugin was updated to #{PluginInfo.version}, so the review page server was restarted to run it."
    rescue StandardError, ScriptError => e
      warn "review-page: hook: could not refresh the server: #{e.class}: #{e.message}"
      nil
    end

    def upgrade_note(setup)
      report = setup.call
      return nil unless report['setup_due'] || report['upgrade'].any?
      return nil unless report['version'] && announce_once(report['version'])

      "## Review page setup\n\nMention this to the user in your first reply, then follow the review-page skill's setup steps.\n#{SetupCommand.describe(report)}"
    rescue StandardError, ScriptError => e
      warn "review-page: hook: could not check the setup: #{e.class}: #{e.message}"
      nil
    end

    def start_after_update(attended)
      AfterUpdate.start(version: PluginInfo.version)
      attended ? AfterUpdate.announcement(version: PluginInfo.version) : nil
    end

    def after_update_steps(after_update, attended)
      after_update.call(attended)
    rescue StandardError, ScriptError => e
      warn "review-page: hook: could not start the after-update steps: #{e.class}: #{e.message}"
      nil
    end

    def turn_on_auto_update
      AutoUpdate.apply.empty? ? nil : PluginInfo.install[:marketplace]
    end

    def auto_update_marketplace(auto_update)
      auto_update.call
    rescue StandardError, ScriptError => e
      warn "review-page: hook: could not turn on auto-update: #{e.class}: #{e.message}"
      nil
    end

    def auto_update_note(marketplace) = "## Review page auto-update\n\nClaude Code auto-update was turned back on for marketplace #{marketplace}, so new plugin versions load at the next session start."

    def announce_once(version)
      path = File.join(File.dirname(SetupCommand.record_path), 'upgrade-announced')
      return false if File.file?(path) && File.read(path).strip == version

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, version)
      true
    end

    def changelog_note(changelog)
      path = File.join(File.dirname(SetupCommand.record_path), 'changelog-announced')
      before = File.file?(path) ? File.read(path).strip : nil
      version = PluginInfo.version
      return nil if before == version

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, version)
      section = changelog.call[/^## #{Regexp.escape(version)}\n(.*?)(?=^## |\z)/m, 1]
      bullets = section.to_s.scan(/^- (.+)$/).flatten
      return nil if before.nil? || bullets.empty?

      "Review page updated from #{before} to #{version}: #{bullets.first}#{' (CHANGELOG.md has the rest.)' if bullets.size > 1} Mention this to the user in one line."
    rescue StandardError, ScriptError => e
      warn "review-page: hook: could not read the changelog: #{e.class}: #{e.message}"
      nil
    end

    def export_env(file, values)
      lines = values.reject { |_, value| value.to_s.empty? }.map { |name, value| "export #{name}=#{Shellwords.escape(value.to_s)}" }
      return if file.to_s.empty? || lines.empty?

      File.open(file, 'a') { it.puts lines }
    rescue SystemCallError => e
      warn "review-page: hook: could not write #{file}: #{e.message}"
    end

    def review_for(cwd)
      here = real(cwd)
      return nil unless here

      found = State.all.filter_map do |review|
        dir = real(review.checkout_dir)
        [review, dir] if dir && (here == dir || here.start_with?("#{dir}/"))
      end
      longest = found.map { it.last.size }.max
      best = found.select { it.last.size == longest }
      best.size == 1 ? best.first.first : nil
    end

    def real(path)
      path.to_s.empty? ? nil : File.realpath(path)
    rescue SystemCallError
      nil
    end

    def context_for(review)
      sections = [page_section(review), round_section(review)].compact
      sections.empty? ? nil : sections.join("\n\n")
    end

    def page_section(review)
      built = review.built_head
      moved = "This checkout may be past the head the page was built at#{built ? " (#{built[0, 10]})" : ''}; read the built commits by id."
      if review.url
        "## Review page for #{review.key}\n\nPublished at #{review.url}. Give the reviewer that link in your first reply. " \
          "Work on the page only through the review-page skill (its sync, threads and answer commands). #{moved}"
      elsif built
        "## Unpublished review build for #{review.key}\n\nThe page is built in #{review.dir}/build but was not published. " \
          "When the reviewer asks, run `review-page publish --key #{review.key}` and give them the link; otherwise answer their message " \
          "and end with one line: the page is built and unpublished, and saying \"publish\" puts it up. #{moved}"
      end
    end

    def round_section(review)
      log = Round.rounds(review)
      return nil unless log['round']

      at = Array(log['rounds']).last&.dig('at')
      "Round #{log['round']} (the newest) was recorded#{" at #{at}" if at} against head #{log['reviewed_head'] || '?'}; its verdicts and draft replies " \
        "are on the page's Round #{log['round']} tab. Mention it in your first reply. `review-page round status #{review.key}` tells whether another round is due."
    rescue Commands::Refused
      nil
    end
  end
end
