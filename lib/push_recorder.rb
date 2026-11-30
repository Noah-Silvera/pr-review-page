require_relative 'github'
require_relative 'pushes'

module GenerateReviewArtifact
  class PushRecorder
    TIMELINE = <<~GRAPHQL.freeze
      query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){createdAt timelineItems(itemTypes:[HEAD_REF_FORCE_PUSHED_EVENT],first:100){nodes{... on HeadRefForcePushedEvent{createdAt beforeCommit{oid} afterCommit{oid}}}}}}}
    GRAPHQL

    def initialize(store, github, at:)
      @store = store
      @github = github
      @at = at
      @docs = {}
      @problems = []
    end

    def run(head)
      log = @store.pushes
      events, opened_at = timeline
      adds = Pushes.appends(log, events:, head:, opened_at:)
      unless adds.empty?
        commits = adds.map { it['head'] }.uniq.to_h { [it, commits_at(it, head)] }
        @docs['pushes/log'] = Pushes.merge(log, events:, head:, at: @at, commits: commits.merge(previous(log)), opened_at:)
      end
      [@docs, @problems]
    rescue GitHubError => e
      [{}, ["pushes: #{e.message}"]]
    end

    private

    def pr = @store.meta['pr']

    def timeline
      data = @github.graphql(TIMELINE, owner: @github.owner, name: @github.name, number: pr['number']).dig('repository', 'pullRequest')
      events = Array(data&.dig('timelineItems', 'nodes')).filter_map do |node|
        { 'before' => node.dig('beforeCommit', 'oid'), 'after' => node.dig('afterCommit', 'oid'), 'at' => node['createdAt'] } if node.dig('afterCommit', 'oid')
      end
      [events, data&.dig('createdAt')]
    end

    def previous(log)
      last = Array(log && log['pushes']).last
      last ? { last['head'] => last['commits'].map { stored(it)&.merge(it.slice('message')) || it } } : {}
    end

    def commits_at(sha, head) = listed(sha, head).map { detail(it) }

    def listed(sha, head)
      return @github.rest_all("pulls/#{pr['number']}/commits").map { summary(it) } if sha == head

      @github.rest("compare/#{pr['base']}...#{sha}")['commits'].map { summary(it) }
    rescue GitHubError => e
      raise if sha == head

      @problems << "pushes: #{e.message}"
      []
    end

    def summary(commit)
      { 'sha' => commit['sha'], 'title' => commit['commit']['message'].lines.first.to_s.chomp, 'message' => commit['commit']['message'],
        'author' => commit.dig('author', 'login') || commit.dig('commit', 'author', 'name') }
    end

    def detail(summary)
      sha = summary['sha']
      return stored(summary).merge(summary.slice('message')) if stored(summary)

      files = @github.rest("commits/#{sha}")['files'].map { { 'path' => it['filename'], 'patch' => it['patch'] } }
      @docs["pcommit/#{sha}"] = summary.merge('files' => files)
    end

    def stored(commit) = @store.pcommit[commit['sha']] || @docs["pcommit/#{commit['sha']}"] || page_commits[commit['sha']]

    def page_commits
      @page_commits ||= [@store.review_data, @store.meta].flat_map { Array(it&.dig('commits')) + Array(it&.dig('rewritten_commits')) }
                                                         .each_with_object({}) { |commit, found| found[commit['sha']] ||= commit }
    end
  end
end
