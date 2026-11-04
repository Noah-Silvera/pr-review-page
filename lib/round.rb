require 'json'
require 'time'
require 'fileutils'
require_relative 'commands'
require_relative 'schema'
require_relative 'local_terms'
require_relative 'repo_config'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module Round
    Refused = Commands::Refused

    VERDICTS = ['addressed', 'partly', 'pushed back: sound', 'pushed back: unsound', 'asks you a question', 'untouched', "outdated, can't tell"].freeze
    SPECS = ['red→green', 'still red', 'not run', 'n/a'].freeze
    MODES = %w[ran static].freeze
    STATIC_REASON = 'no specs were run'.freeze
    COUNT_KEYS = { 'addressed' => 'addressed', 'partly' => 'partly', 'pushed back: sound' => 'pushed_back', 'pushed back: unsound' => 'pushed_back',
                   'asks you a question' => 'question', 'untouched' => 'untouched', "outdated, can't tell" => 'outdated' }.freeze

    module_function

    def record(site, state, number:, specs:, head:, assess:, static_reason: nil, findings: nil, session: nil, terms: LocalTerms.load, clock: -> { Time.now.utc.iso8601 })
      review = review_data(state) || raise(Refused, "no built review for #{state.key}: run build first")
      key = Commands.key_for(review)
      verdicts, summary = verdicts_of(assess, specs)
      new_findings = findings_of(findings, review, number)
      own_text = -> { [review['pr']['title'], *Array(review['commits']).map { it['message'] }, *review['blobs']&.values].join("\n") }
      entries = verdicts.flat_map { |v| [["assess/r#{number}-#{v['index']} evidence", v['evidence']], ["assess/r#{number}-#{v['index']} draft_reply", v['draft_reply']]] }
      entries += [['summary', summary]] + new_findings.map { [it['id'], it['body']] }
      leaks = LocalTerms.problems(entries, terms, own_text)
      raise Refused, leaks.join("\n") if leaks.any?

      session = session.to_s.strip.empty? ? nil : session.strip
      existing = site.doc(key, 'round', number.to_s)
      if existing
        update_rounds(state, number:, head:, session:, at: existing.dig('data', 'created_at') || clock.call)
        puts "round #{number} already recorded"
        return
      end
      counts = counts_of(verdicts, new_findings)
      docs = verdicts.map { |v| ["assess/r#{number}-#{v['index']}", v.except('index').merge('round' => number)] } +
             new_findings.map { ["findings/#{it['id']}", it] }
      docs.each { |path, data| create_once(site, key, path, data) }
      now = clock.call
      round_doc = { 'round' => number, 'specs' => specs, 'static' => specs == 'static', 'static_reason' => specs == 'static' ? (static_reason.to_s.strip.then { it.empty? ? STATIC_REASON : it }) : nil,
                    'counts' => counts, 'summary' => summary, 'created_at' => now }
      round_doc['resume'] = fill(resume_template(state), session:, state:) if session
      created = create_once(site, key, "round/#{number}", round_doc)
      update_rounds(state, number:, head:, session:, at: now)
      puts created ? "round #{number}: #{counts.map { |name, n| "#{n} #{name}" }.join(', ')} (specs #{specs})" : "round #{number} already recorded"
      puts "#{site.page_base}/r/#{key}/"
    end

    def verdicts_of(assess, specs)
      errors = []
      list = Array(assess['verdicts']).each_with_index.map do |verdict, i|
        where = "verdicts[#{i}]"
        errors << "#{where}.thread is required" if verdict['thread'].to_s.strip.empty?
        errors << "#{where}.verdict #{verdict['verdict'].inspect} not in #{VERDICTS.join('|')}" unless VERDICTS.include?(verdict['verdict'])
        errors << "#{where}.specs #{verdict['specs'].inspect} not in #{SPECS.join('|')}" unless verdict['specs'].nil? || SPECS.include?(verdict['specs'])
        claimed = specs == 'ran' || ['not run', 'n/a'].include?(verdict['specs']) ? verdict['specs'] : 'not run'
        verdict.slice('thread', 'verdict', 'evidence', 'draft_reply').merge('specs' => claimed, 'index' => i + 1)
      end
      raise Refused, errors.join("\n") if errors.any?

      [list, assess['summary'].to_s]
    end

    def findings_of(findings, review, number)
      return [] unless findings

      doc = { 'pr' => review['pr'], 'findings' => findings['findings'] }
      errors = Schema.problems(doc)
      Array(findings['findings']).each do |finding|
        errors << "#{finding['id']}: id must be r#{number}-f<k>" unless finding['id'].to_s.match?(/\Ar#{number}-f\d+\z/)
      end
      raise Refused, errors.join("\n") if errors.any?

      Array(findings['findings']).map do |finding|
        body = Schema.body_for(finding)
        finding.slice('id', 'label', 'tag', 'confidence', 'subject', 'discussion', 'suggestion', 'suggestion_code', 'file', 'line', 'commit', 'line_text').merge(
          'line_text' => finding['line_text'] || head_line(review, finding['file'], finding['line'])
        ).merge(
          'source' => 'claude', 'author' => nil, 'decision' => 'open', 'body' => body, 'claude_body' => body, 'reason' => nil, 'round' => number
        )
      end
    end

    def head_line(review, path, line)
      blob = Array(review.dig('head', 'files')).find { it['path'] == path }&.dig('blob')
      text = blob && review.dig('blobs', blob)
      text && line ? text.split("\n")[line.to_i - 1] : nil
    end

    def counts_of(verdicts, new_findings)
      counts = COUNT_KEYS.values.uniq.to_h { [it, 0] }
      verdicts.each { counts[COUNT_KEYS.fetch(it['verdict'])] += 1 }
      counts.merge('new_findings' => new_findings.size)
    end

    def create_once(site, key, path, data)
      collection, id = path.split('/', 2)
      site.write(key, [{ 'op' => 'create', 'collection' => collection, 'id' => id, 'data' => data }])
      true
    rescue Site::Error => e
      raise unless e.code == 'exists'

      false
    end

    def review_data(state)
      file = File.join(state.dir, 'build', 'review-data.json')
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def rounds_path(state) = File.join(state.dir, 'rounds.json')

    def rounds(state)
      File.file?(rounds_path(state)) ? JSON.parse(File.read(rounds_path(state))) : {}
    rescue JSON::ParserError => e
      raise Refused, "#{rounds_path(state)} is not valid JSON: #{e.message}"
    end

    def next_round(log) = [log['round'], *Array(log['rounds']).map { it['round'] }].compact.max.to_i + 1

    def update_rounds(state, number:, head:, session:, at:)
      list = Array(rounds(state)['rounds'])
      return if list.any? { it['round'] == number }

      data = { 'round' => number, 'reviewed_head' => head, 'claude_session_id' => session,
               'rounds' => list + [{ 'round' => number, 'head' => head, 'session' => session, 'at' => at }] }
      FileUtils.mkdir_p(state.dir)
      tmp = "#{rounds_path(state)}.#{Process.pid}.#{rand(1_000_000)}"
      File.write(tmp, "#{JSON.pretty_generate(data)}\n")
      File.rename(tmp, rounds_path(state))
    end

    def repo_of(state) = state.key.split('/').first(2).join('/')

    def config_of(state) = RepoConfig.new(repo_of(state), checkout: state.checkout_dir || Dir.pwd)

    def resume_template(state) = config_of(state).value('round.resume_command')

    def fill(template, session:, state:)
      values = { 'session' => session, 'key' => state.key, 'number' => state.key.split('/').last, 'dir' => state.checkout_dir.to_s }.compact
      template.gsub(/\{(\w+)\}/) { values.fetch(Regexp.last_match(1)) { Regexp.last_match(0) } }
    end
  end
end
