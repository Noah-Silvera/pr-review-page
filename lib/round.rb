require 'json'
require 'time'
require 'fileutils'
require_relative 'commands'
require_relative 'schema'
require_relative 'local_terms'
require_relative 'repo_config'
require_relative 'reproduction'
require_relative 'site'
require_relative 'state'

module GenerateReviewArtifact
  module Round
    Refused = Commands::Refused

    VERDICTS = ['addressed', 'partly', 'pushed back: sound', 'pushed back: unsound', 'asks you a question', 'untouched', "outdated, can't tell"].freeze
    SPECS = ['red→green', 'still red', 'not run', 'n/a'].freeze
    MODES = %w[ran static unchecked].freeze
    STATIC_REASON = 'no specs were run'.freeze
    UNCHECKED_REASON = 'round specs could not check them'.freeze
    COUNT_KEYS = { 'addressed' => 'addressed', 'partly' => 'partly', 'pushed back: sound' => 'pushed_back', 'pushed back: unsound' => 'pushed_back',
                   'asks you a question' => 'question', 'untouched' => 'untouched', "outdated, can't tell" => 'outdated' }.freeze

    module_function

    def record(site, state, number:, specs:, head:, assess:, static_reason: nil, findings: nil, session: nil, linker: nil, terms: LocalTerms.load, clock: -> { Time.now.utc.iso8601 }, replace: false)
      raise Refused, '--replace records a ran round: pass --specs ran' if replace && specs != 'ran'

      review = review_data(state) || raise(Refused, "no built review for #{state.key}: run build first")
      refuse_unchecked!(state, number) if specs == 'ran'
      key = Commands.key_for(review)
      verdicts, summary = verdicts_of(assess, specs)
      dismissed = site.docs(key, 'findings').map { it['data'] }
      new_findings = findings_of(findings, review, number).reject { Dismissed.match?(it, dismissed) }
      own_text = -> { [review['pr']['title'], *Array(review['commits']).map { it['message'] }, *review['blobs']&.values].join("\n") }
      entries = verdicts.map { |v| ["assess/r#{number}-#{v['index']} evidence", v['evidence']] }
      reproductions = reproductions_of(findings, new_findings)
      entries += [['summary', summary]] + Schema.leak_entries(new_findings) + reproductions.flat_map { |id, list| Reproduction.leak_entries(id, list) }
      leaks = LocalTerms.problems(entries, terms, own_text)
      raise Refused, leaks.join("\n") if leaks.any?

      reproduction_docs = reproduction_docs(reproductions, clock.call)

      session = session.to_s.strip.empty? ? nil : session.strip
      existing = site.doc(key, 'round', number.to_s)
      existing = drop_round(site, key, number, existing) if existing && replace
      if existing
        update_rounds(state, number:, head:, session:, at: existing.dig('data', 'created_at') || clock.call)
        puts "round #{number} already recorded"
        return
      end
      verdicts = link_verdicts(verdicts, linker) if linker
      counts = counts_of(verdicts, new_findings)
      docs = verdicts.map { |v| ["assess/r#{number}-#{v['index']}", v.except('index').merge('round' => number)] } +
             new_findings.map { ["findings/#{it['id']}", it.merge('raised_at' => head)] } + reproduction_docs.to_a
      docs.each { |path, data| create_once(site, key, path, data) }
      now = clock.call
      round_doc = { 'round' => number, 'specs' => specs, 'static' => specs == 'static', 'unchecked' => specs == 'unchecked',
                    'static_reason' => reason_of(specs, static_reason),
                    'counts' => counts, 'summary' => summary, 'head' => head, 'created_at' => now }
      round_doc['spec_count'] = spec_results(state, number).size if specs == 'ran'
      created = create_once(site, key, "round/#{number}", round_doc)
      update_rounds(state, number:, head:, session:, at: now, replace:)
      puts created ? "round #{number}: #{counts.map { |name, n| "#{n} #{name}" }.join(', ')} (specs #{specs})" : "round #{number} already recorded"
      puts "#{site.page_base}/r/#{key}/"
    end

    def drop_round(site, key, number, existing)
      raise Refused, "round #{number} already ran: --replace replaces only a static or unchecked round" unless existing.dig('data', 'static') || existing.dig('data', 'unchecked')

      assess = site.docs(key, 'assess').select { it['id'].start_with?("r#{number}-") }
      ops = assess.map { { 'op' => 'delete', 'collection' => 'assess', 'id' => it['id'], 'if_version' => it['version'] } }
      site.write(key, ops + [{ 'op' => 'delete', 'collection' => 'round', 'id' => number.to_s, 'if_version' => existing['version'] }])
      nil
    end

    def reason_of(specs, text)
      default = { 'static' => STATIC_REASON, 'unchecked' => UNCHECKED_REASON }[specs]
      default && text.to_s.strip.then { it.empty? ? default : it }
    end

    def spec_results(state, number)
      file = File.join(state.dir, 'round-specs', number.to_s, 'results.json')
      File.exist?(file) ? JSON.parse(File.read(file)) : []
    end

    def refuse_unchecked!(state, number)
      failed = spec_results(state, number).select { it['result'] == 'error' }.map { it['path'] }
      raise Refused, "round specs could not check #{failed.join(', ')} for round #{number}: record it with --specs unchecked" if failed.any?
    end

    def verdicts_of(assess, specs)
      errors = []
      list = Array(assess['verdicts']).each_with_index.map do |verdict, i|
        where = "verdicts[#{i}]"
        errors << "#{where}.draft_reply is no longer accepted; a round writes the verdict and evidence, and the reviewer writes the reply" if verdict.key?('draft_reply')
        errors << "#{where}.thread is required" if verdict['thread'].to_s.strip.empty?
        errors << "#{where}.verdict #{verdict['verdict'].inspect} not in #{VERDICTS.join('|')}" unless VERDICTS.include?(verdict['verdict'])
        errors << "#{where}.specs #{verdict['specs'].inspect} not in #{SPECS.join('|')}" unless verdict['specs'].nil? || SPECS.include?(verdict['specs'])
        claimed = specs == 'ran' || ['not run', 'n/a'].include?(verdict['specs']) ? verdict['specs'] : 'not run'
        verdict.slice('thread', 'verdict', 'evidence').merge('specs' => claimed, 'index' => i + 1)
      end
      raise Refused, errors.join("\n") if errors.any?

      [list, assess['summary'].to_s]
    end

    def link_verdicts(verdicts, linker)
      verdicts.map { |verdict| verdict['evidence'].is_a?(String) ? verdict.merge('evidence' => linker.call(verdict['evidence'])) : verdict }
    end

    def findings_of(findings, review, number)
      return [] unless findings

      doc = Schema.normalize('pr' => review['pr'], 'findings' => findings['findings'])
      errors = Schema.problems(doc)
      Array(doc['findings']).each do |finding|
        errors << "#{finding['id']}: id must be r#{number}-f<k>" unless finding['id'].to_s.match?(/\Ar#{number}-f\d+\z/)
      end
      raise Refused, errors.join("\n") if errors.any?

      Array(doc['findings']).map do |finding|
        finding.slice('id', 'label', 'tag', 'deferred_to', 'confidence', 'subject', 'explanation', 'impact', 'root_cause', 'root_cause_basis', 'behavior_claim', 'reproduction_steps', 'suggestion', 'suggestion_code', 'ask_starters', 'file', 'line', 'commit', 'line_text', 'found_by', 'merged_from').merge(
          'line_text' => finding['line_text'] || head_line(review, finding['file'], finding['line'])
        ).merge(
          'source' => 'claude', 'author' => nil, 'decision' => 'open', 'body' => '', 'claude_body' => nil, 'reason' => nil, 'round' => number
        )
      end
    end

    def reproductions_of(findings, new_findings)
      kept = new_findings.map { it['id'] }
      Array(findings && findings['findings']).select { it.is_a?(Hash) && kept.include?(it['id']) && it['reproductions'].is_a?(Array) }.to_h { [it['id'], it['reproductions']] }
    end

    def reproduction_docs(reproductions, at)
      reproductions.flat_map { |id, list| list.map { Reproduction.docs(id, it, at:) } }.reduce({}, :merge)
    rescue Reproduction::Invalid => e
      raise Refused, e.message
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

    def update_rounds(state, number:, head:, session:, at:, replace: false)
      list = Array(rounds(state)['rounds'])
      list = list.reject { it['round'] == number } if replace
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
  end
end
