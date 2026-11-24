require_relative 'rewritten'

module GenerateReviewArtifact
  module Pushes
    module_function

    def changes(before, after)
      shas = before.map { it['sha'] }
      kept = after.map { it['sha'] }
      moved = Rewritten.pairs(before.reject { kept.include?(it['sha']) }, after.reject { shas.include?(it['sha']) }).invert
      after.map do |commit|
        next change(commit, 'unchanged', commit['sha'], 0, 0) if shas.include?(commit['sha'])

        old = moved[commit['sha']] && before.find { it['sha'] == moved[commit['sha']] }
        old ? compare(commit, old) : change(commit, 'new', nil, *size(commit))
      end
    end

    def appends(log, events:, head:, opened_at: nil)
      recorded = heads(log)
      adds = []
      if recorded.empty?
        opened = events.first&.fetch('before') || head
        adds << { 'head' => opened, 'before' => nil, 'at' => opened_at, 'kind' => 'opened', 'source' => 'seen' }
        recorded << opened
      end
      events.each do |event|
        next if recorded.include?(event['after'])

        adds << { 'head' => event['after'], 'before' => recorded.last, 'at' => event['at'], 'kind' => 'force_push', 'source' => 'timeline' }
        recorded << event['after']
      end
      adds << { 'head' => head, 'before' => recorded.last, 'at' => nil, 'kind' => 'push', 'source' => 'seen' } unless recorded.last == head
      adds
    end

    def merge(log, events:, head:, at:, commits:, opened_at: nil)
      adds = appends(log, events:, head:, opened_at:)
      return log if adds.empty?

      pushes = adds.each_with_object(Array(log && log['pushes']).dup) do |add, list|
        now = commits.fetch(add['head'], [])
        previous = list.last
        before = previous && commits.fetch(previous['head'], previous['commits'])
        list << { 'n' => list.size + 1, **add.except('at'), 'at' => add['at'] || at,
                  'commits' => now.map { it.slice('sha', 'title') }, 'changes' => before ? changes(before, now) : [] }
      end
      (log || {}).merge('pushes' => pushes)
    end

    def heads(log) = Array(log && log['pushes']).map { it['head'] }

    def compare(commit, old)
      return change(commit, 'rewritten', old['sha'], nil, nil) if commit['files'].nil? || old['files'].nil?

      now = Rewritten.changed_lines(commit)
      was = Rewritten.changed_lines(old)
      return change(commit, 'rebased', old['sha'], 0, 0) if now == was

      change(commit, 'rewritten', old['sha'], (now - was).size, (was - now).size)
    end

    def change(commit, kind, from, plus, minus) = { 'sha' => commit['sha'], 'title' => commit['title'], 'kind' => kind, 'from' => from, 'plus' => plus, 'minus' => minus }

    def size(commit)
      return [nil, nil] if commit['files'].nil?

      signs = Rewritten.changed_lines(commit).map { it.partition("\t").last[0] }
      [signs.count('+'), signs.count('-')]
    end
  end
end
