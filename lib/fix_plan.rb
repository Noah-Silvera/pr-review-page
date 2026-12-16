require 'json'
require_relative 'commands'
require_relative 'lifecycle'
require_relative 'proof'
require_relative 'repro_store'
require_relative 'reproduction'
require_relative 'state'

module GenerateReviewArtifact
  module FixPlan
    ID = /\A(?:r(\d+)-)? f(\d+) \z/x
    NOT_DEPLOYED = 'not deployed at this head'.freeze

    module_function

    def plan(site, key, head)
      state = State.new(key)
      app = review_app(site, key, head)
      docs = %w[gh fixwalk check].to_h { |collection| [collection, site.docs(key, collection).to_h { [it['id'], it['data']] }] }
      reproductions = site.docs(key, 'reproduction').map { it['data'] }
      docs['repro'] = Reproduction.runner_records(reproductions)
      docs['reproduction'] = reproductions.group_by { it['finding'] }
      viewer = site.doc(key, 'github', 'snapshot')&.dig('data', 'viewer')
      raised_here, listed = site.docs(key, 'findings').select { listed?(it, docs, viewer) }.partition { it.dig('data', 'raised_at') == head }
      rows = listed.sort_by { order(it['id']) }.filter_map do |doc|
        input = inputs(state, doc, docs, head, app)
        action = decide(input)
        action && row(doc, action, head, app, key, input[:rerun])
      end
      { 'head' => head, 'review_app' => app, 'findings' => rows, 'raised_at_head' => raised_here.size }
    end

    def review_app(site, key, head)
      app = site.doc(key, 'review', 'meta')&.dig('data', 'pr', 'review_app')
      usable = app && app['url'] && app['sha'] == head
      { 'usable' => usable ? app['url'] : nil, 'reason' => app && app['reason'] || NOT_DEPLOYED }
    end

    def listed?(doc, docs, viewer)
      finding = doc['data']
      finding['source'] != 'github' && finding['decision'] != 'dropped' && finding['label'] != 'praise' && finding['tag'] != 'pre-existing' &&
        !Lifecycle.done?(finding:, gh: docs['gh'][doc['id']] || {}, viewer:)
    end

    def order(id)
      match = id.match(ID)
      match ? [0, match[1].to_i, match[2].to_i, id] : [1, 0, 0, id]
    end

    def inputs(state, doc, docs, head, app)
      id = doc['id']
      finding = doc['data']
      local = ReproStore.load_record(state, id)
      page = docs['repro'][id]
      reproducing = [local, page].find { it.is_a?(Hash) && it['verdict'] == 'reproduced' }
      spec = reproducing && reproducing['mode_kind'] != 'removal' && reproducing.dig('expect', 'subject') == 'fail'
      reproductions = Array(docs['reproduction'][id])
      rerun = reproductions.select { Reproduction.reproduced?(it) && it['name'] != Reproduction::RUNNER }.map { it['name'] }.sort
      walk = docs['fixwalk'][id]
      check = docs['check'][id]
      fixed = Reproduction.fix_result(reproductions, head)
      { behaviour: finding['behavior_claim'] != false, blocking: finding['tag'] == 'blocking',
        steps: !finding['reproduction_steps'].to_s.strip.empty?, app: app['usable'],
        spec: spec || rerun.any?, rerun: spec || rerun.empty? ? nil : rerun,
        any_repro: !(local || page || ReproStore.meta(state, id)).nil? || reproductions.any?,
        fix_check: ReproStore.load_fix(state, id)&.dig('checks', head) || (fixed && { 'result' => fixed }),
        walk: walk && walk['head'] == head, check: check && check['head'] == head ? check : nil }
    end

    def decide(input)
      return stale_walk?(input) ? 'read' : (conflict_walk?(input) ? 'walk' : nil) if input[:check]
      return 'read' unless input[:behaviour]
      return 'spec' if input[:spec] && !input[:fix_check]
      return 'write-repro' if !input[:any_repro] && input[:blocking]
      return 'read' if Proof::SPEC_DECISIVE.include?(input[:fix_check]&.fetch('result', nil))
      return 'walk' if walkable?(input) && !input[:walk]

      'read'
    end

    def conflict_walk?(input)
      check = input[:check]
      by = Array(check['decided_by'])
      check['verdict'] == 'conflict' && by.include?('spec') && by.include?('reading') && !by.include?('walk') && !input[:walk] && walkable?(input)
    end

    def stale_walk?(input) = input[:walk] && %w[none not_needed].include?(input[:check].dig('rungs', 'walk', 'status') || 'none')

    def walkable?(input) = input[:steps] && !input[:app].nil?

    def row(doc, action, head, app, key, rerun)
      id = doc['id']
      finding = doc['data']
      command = action == 'spec' && rerun ? rerun_command(key, id, head, rerun) : command(action, key, id, head, finding)
      row = { 'id' => id, 'action' => action, 'command' => command, 'file' => finding['file'], 'line' => finding['line'], 'subject' => finding['subject'] }
      row['url'] = app['usable'] if action == 'walk'
      row
    end

    def rerun_command(key, id, head, names)
      name = names.size == 1 ? '' : " --name #{names.join('|')}"
      "re-run reproduction #{names.join(', ')} at #{head}, then: review-page reproduction fix #{key} #{id} --head #{head} --result fixed|partly|not_fixed|cant_tell#{name}"
    end

    def command(action, key, id, head, finding)
      case action
      when 'spec' then "review-page repro run #{key} #{id} --on fix --head #{head}"
      when 'write-repro' then "write a repro spec, then: review-page repro new #{key} #{id} --spec-path <path> --spec-file <file> ; review-page repro run #{key} #{id} --on #{finding['commit'] || '<finding commit>'}"
      when 'walk' then "review-page fix walk #{key} #{id} --head #{head} --result seen|not_seen --screenshot <image>..."
      else "review-page fix record #{key} #{id} --head #{head} --reading #{finding['behavior_claim'] == false ? 'checked_in_diff|looks_not_fixed' : 'looks_fixed|looks_not_fixed|cant_tell'} --reading-file <file>"
      end
    end

    def print(plan)
      app = plan['review_app']
      puts "head: #{plan['head'][0, 10]}  review app: #{app['usable'] || "none (#{app['reason']})"}"
      plan['findings'].each do |row|
        puts "#{row['id']}  #{row['action']}  #{row['file']}:#{row['line']}  #{row['subject']}"
        puts "  #{row['command']}#{"  (review app: #{row['url']})" if row['url']}"
      end
      puts "#{plan['findings'].size} to check"
      puts "#{plan['raised_at_head']} raised at this head, nothing to check yet" if plan['raised_at_head'].positive?
    end

    def json(plan) = JSON.generate(plan.merge('review_app' => plan['review_app']['usable']))
  end
end
