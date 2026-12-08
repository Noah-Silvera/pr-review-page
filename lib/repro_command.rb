require 'optparse'
require_relative 'repro_check'
require_relative 'repro_migrate'
require_relative 'repro_publisher'
require_relative 'repro_run'
require_relative 'repro_store'
require_relative 'repro_upload'
require_relative 'state'

module GenerateReviewArtifact
  module ReproCommand
    VERBS = %w[new edit list run check upload skip clean published migrate].freeze
    CONTENT = { '--path' => :spec_path, '--file' => :spec_file, '--command' => :command, '--spec-path' => :spec_path, '--spec-file' => :spec_file, '--claim-file' => :claim_file, '--without-patch' => :without_patch,
                '--removal-title' => :removal_title, '--breaks-patch' => :breaks_patch, '--breaks-title' => :breaks_title, '--title' => :title }.freeze
    RUN = { '--on' => :on, '--base' => :base, '--head' => :head }.freeze
    CHECK = { '--repo' => :repo, '--path' => :spec_path, '--spec-path' => :spec_path, '--pass-file' => :pass_file, '--fail-file' => :fail_file, '--patch' => :patch, '--config' => :config }.freeze

    module_function

    def run(arguments, site:)
      verb, *rest = arguments
      raise ReproUsage, "repro takes one of #{VERBS.join(' ')}" unless VERBS.include?(verb)

      send("do_#{verb}", rest, site)
    end

    def do_new(rest, site)
      options, (key, id) = parse(rest, CONTENT, arity: 2)
      review = state(key)
      ReproStore.check_id!(id)
      check_finding!(site, review.key, id)
      ReproStore.create(review, id, options)
      0
    end

    def check_finding!(site, key, id)
      return unless site.doc(key, 'review', 'meta') && !site.doc(key, 'findings', id)

      raise Commands::Refused, "no finding #{id} on #{key}'s page; a repro belongs to one of its findings (repro upload refuses one without)"
    rescue Site::Unreachable => e
      warn "review-page: could not check that #{id} is a finding on the page (#{e.message}); repro upload checks it"
    end

    def do_edit(rest, _site)
      options, (key, id) = parse(rest, CONTENT, arity: 2)
      ReproStore.edit(state(key), id, options)
      0
    end

    def do_list(rest, _site)
      _options, args = parse(rest, {}, arity: 1)
      ReproStore.list(state(args.first))
      0
    end

    def do_skip(rest, _site)
      options, (key, id) = parse(rest, { '--reason' => :reason }, arity: 2)
      ReproStore.skip(state(key), id, options[:reason])
      0
    end

    def do_published(rest, _site)
      _options, args = parse(rest, {}, arity: 1)
      ReproStore.published(state(args.first)).each { |id, entry| puts "#{id}  #{entry['branch']}  #{entry['sha'].to_s[0, 10]}  #{entry['at']}" }
      0
    end

    def do_clean(rest, _site)
      options, args = parse(rest, {}, arity: 1, flags: %w[--dry-run])
      review = state(args.first)
      refs = ReproPublisher.new(review.key.split('/').first(2).join('/')).clean(review.key.split('/').last, dry_run: options[:'dry-run'] || false)
      puts refs.empty? ? "no repro branches for #{review.key} on origin" : refs.map { "#{options[:'dry-run'] ? 'would delete' : 'deleted'} #{it}" }
      0
    rescue ReproPublisher::PushFailed => e
      warn "review-page: #{e.message}"
      4
    rescue ReproPublisherError => e
      warn "review-page: refused: #{e.message}"
      1
    end

    def do_upload(rest, site)
      _options, args = parse(rest, {}, arity: 1)
      review = state(args.first)
      ReproUpload.call(site, review.key, review.dir)
      0
    end

    def do_migrate(rest, site) = ReproMigrate.run(rest, site:)

    def do_check(rest, _site)
      options, = parse(rest, CHECK, arity: 0)
      ReproCheck.call(options)
      0
    end

    def do_run(rest, site)
      options, (key, id) = parse(rest, RUN, arity: 2, repeated: '--expect', flags: %w[--without])
      state = state(key)
      repo = state.key.split('/').first(2).join('/')
      record, path = ReproRun.new(state:, id:, repo:, options:, site:).call
      return fix_summary(id, record, path) if options[:on] == 'fix'
      return kept_summary(id, record) if record['failed_attempt']

      detail = record['mode_kind'] ? "sanity #{record['sanity']} · sensitivity #{record['sensitivity']}" : record['qualifier']
      puts "#{id}: #{record['verdict']} (#{detail}, #{record['level']}) record #{path}"
      puts "#{id}: write manual steps on the review app: review-page findings edit #{state.key} #{id} --steps-file <file>" if record['verdict'] == 'reproduced'
      record['verdict'] == 'could_not_check' ? 3 : 0
    end

    def kept_summary(id, record)
      puts "#{id}: could_not_check (#{record.dig('failed_attempt', 'reason')})"
      puts "#{id}: kept the #{record['verdict']} record; this attempt's runs are in #{record.dig('failed_attempt', 'runs')}"
      3
    end

    def fix_summary(id, check, path)
      puts "#{id}: fix check at #{check['head'][0, 10]}: #{check['result']} (was #{check['was'][0, 10]}) record #{path}"
      return 0 if check['ran']

      puts "#{id}: the run at the head did not run: #{check['reason']}"
      3
    end

    def state(ref) = State.new(State.parse_ref(ref))

    def parse(arguments, valued, arity:, repeated: nil, flags: [])
      options = {}
      parser = OptionParser.new do |o|
        valued.each { |flag, name| o.on("#{flag} VALUE") { options[name] = it } }
        o.on("#{repeated} VALUE") { (options[:expect] ||= []) << it } if repeated
        flags.each { |flag| o.on(flag) { options[flag.delete_prefix('--').to_sym] = true } }
      end
      rest = parser.parse(arguments)
      raise ReproUsage, "expected #{arity} argument(s), got #{rest.size}: #{rest.join(' ')}" unless rest.size == arity

      [options, rest]
    rescue OptionParser::ParseError => e
      raise ReproUsage, e.message
    end
  end
end
