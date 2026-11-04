require 'json'
require 'shellwords'
require_relative 'repro_config'
require_relative 'round'
require_relative 'state'

module GenerateReviewArtifact
  module HookCommand
    module_function

    def run(arguments, input: $stdin, env: ENV)
      raise ReproUsage, 'hook takes session-start' unless arguments == ['session-start']

      session_start(input.read, env)
      0
    rescue ReproUsage
      raise
    rescue StandardError, ScriptError => e
      warn "review-page: hook: #{e.class}: #{e.message}"
      0
    end

    def session_start(text, env)
      payload = JSON.parse(text)
      raise ArgumentError, 'hook input is not a JSON object' unless payload.is_a?(Hash)

      export_session_id(payload['session_id'], env['CLAUDE_ENV_FILE'])
      return if env['REVIEW_PAGE_UNATTENDED'] == '1'

      review = review_for(payload['cwd'])
      context = review && context_for(review)
      puts context if context
    end

    def export_session_id(id, file)
      return if file.to_s.empty? || id.to_s.empty?

      File.open(file, 'a') { it.puts "export REVIEW_PAGE_SESSION_ID=#{Shellwords.escape(id.to_s)}" }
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
