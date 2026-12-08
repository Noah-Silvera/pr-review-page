require 'set'
require_relative '../github'

class FakeGitHub
  attr_reader :owner, :name, :calls, :requests
  attr_accessor :comments, :issue_comments, :texts, :patches, :empty_reviews, :hidden, :resolved, :force_pushes, :pr_commits, :commit_files, :compares, :forgotten

  def initialize(viewer: 'viewer', head: 'h1', comments: [], issue_comments: [], texts: {}, patches: {}, empty_reviews: [], hidden: [], resolved: [], force_pushes: [], pr_commits: [], commit_files: {}, compares: {}, forgotten: [])
    @owner = 'acme'
    @name = 'shop'
    @viewer = viewer
    @head = head
    @comments = comments
    @issue_comments = issue_comments
    @texts = texts
    @patches = patches
    @empty_reviews = empty_reviews
    @hidden = hidden
    @resolved = resolved
    @force_pushes = force_pushes
    @pr_commits = pr_commits
    @commit_files = commit_files
    @compares = compares
    @forgotten = forgotten
    @calls = []
    @requests = []
    @next_id = 900
  end

  def graphql(query, **variables)
    @calls << [query[/\A\s*(query|mutation)[^{]*\{\s*(\w+)/, 2], variables]
    case @calls.last.first
    when 'viewer' then read_state
    when 'repository' then timeline
    when 'node'
      raise GenerateReviewArtifact::GitHubError, "gh api graphql --input -: gh: Could not resolve to a node with the global id of '#{variables[:id]}'." if @comments.none? { it['id'] == variables[:id] }

      { 'node' => { 'id' => variables[:id] } }
    when 'addPullRequestReview'
      return { 'addPullRequestReview' => { 'pullRequestReview' => { 'id' => 'R-new', 'url' => 'u' } } } unless variables[:commit]

      @pending_review = 'R-new'
      { 'addPullRequestReview' => { 'pullRequestReview' => { 'id' => 'R-new' } } }
    when 'addPullRequestReviewThread'
      input = variables[:input]
      id = (@next_id += 1)
      @comments << { 'id' => "N#{id}", 'databaseId' => id, 'path' => input[:path], 'line' => input[:line], 'body' => input[:body],
                     'review' => input[:pullRequestReviewId], 'state' => 'PENDING', 'author' => @viewer, 'commit' => @head, 'side' => input[:side] }
      { 'addPullRequestReviewThread' => { 'thread' => { 'comments' => { 'nodes' => [{ 'databaseId' => id }] } } } }
    when 'addPullRequestReviewThreadReply'
      id = (@next_id += 1)
      root = @comments.find { "PRRT_#{it['databaseId']}" == variables[:thread] }
      @comments << { 'id' => "N#{id}", 'databaseId' => id, 'path' => root && root['path'], 'line' => root && root['line'], 'body' => variables[:body],
                     'review' => variables[:review], 'state' => 'PENDING', 'author' => @viewer, 'commit' => @head, 'reply_to' => root && root['databaseId'] }
      { 'addPullRequestReviewThreadReply' => { 'comment' => { 'id' => "N#{id}", 'databaseId' => id, 'url' => "url#{id}" } } }
    when 'updatePullRequestReviewComment'
      @comments.find { it['id'] == variables[:id] }['body'] = variables[:body]
      {}
    when 'deletePullRequestReviewComment'
      @comments.reject! { it['id'] == variables[:id] }
      {}
    when 'submitPullRequestReview'
      @comments.each { it['state'] = 'COMMENTED' if it['review'] == variables[:id] }
      {}
    end
  end

  def rest_all(path)
    @requests << ['GET', path]
    return @pr_commits.map { rest_commit(it) } if path.end_with?('/commits')

    @patches.map { |file, patch| { 'filename' => file, 'patch' => patch } }
  end

  def rest(path, method: 'GET', body: nil)
    @requests << [method, path]
    return rest_get(path) if method == 'GET' && path.match?(%r{\A(commits|compare)/})

    @calls << ['rest', method, body]
    id = (@next_id += 1)
    if path.match?(%r{\Aissues/\d+/comments\z})
      @issue_comments << { 'databaseId' => id, 'body' => body[:body], 'author' => @viewer }
      return { 'id' => id, 'html_url' => "iurl#{id}" }
    end

    @comments << { 'id' => "N#{id}", 'databaseId' => id, 'path' => body[:path], 'line' => body[:line], 'body' => body[:body],
                   'review' => "R#{id}", 'state' => 'COMMENTED', 'author' => @viewer, 'commit' => @head, 'side' => body[:side] }
    { 'id' => id }
  end

  def text_at(path, ref) = @texts[[path, ref]] || @texts[path]

  def mutations = @calls.map(&:first).reject { %w[viewer rest node repository].include?(it) }

  private

  def timeline
    nodes = @force_pushes.map do |push|
      { 'createdAt' => push['at'], 'beforeCommit' => push['before'] && { 'oid' => push['before'] }, 'afterCommit' => { 'oid' => push['after'] } }
    end
    { 'repository' => { 'pullRequest' => { 'createdAt' => 'opened-at', 'timelineItems' => { 'nodes' => nodes } } } }
  end

  def rest_commit(commit)
    { 'sha' => commit['sha'], 'commit' => { 'message' => "#{commit['title']}\n\nbody", 'author' => { 'name' => commit['author'] } }, 'author' => { 'login' => commit['author'] } }
  end

  def rest_get(path)
    kind, rest = path.split('/', 2)
    return { 'sha' => rest, 'files' => @commit_files.fetch(rest, {}).map { |file, patch| { 'filename' => file, 'patch' => patch } } } if kind == 'commits'

    sha = rest.split('...').last
    raise GenerateReviewArtifact::GitHubError, "gh api repos/acme/shop/compare/#{rest}: Not Found" if @forgotten.include?(sha)

    { 'commits' => @compares.fetch(sha, []).map { rest_commit(it) } }
  end

  def read_state
    reviews = @comments.reject { @hidden.include?(it['id']) }.group_by { it['review'] }.map do |review_id, comments|
      {
        'id' => review_id, 'state' => comments.first['state'], 'author' => { 'login' => comments.first['author'] },
        'submittedAt' => comments.first['submitted_at'],
        'comments' => { 'nodes' => comments.map do |c|
          { 'id' => c['id'], 'databaseId' => c['databaseId'], 'path' => c['path'], 'line' => c['line'], 'originalLine' => c['line'],
            'body' => c['body'], 'url' => "url#{c['databaseId']}", 'subjectType' => 'LINE', 'createdAt' => c['created_at'], 'replyTo' => c['reply_to'] && { 'databaseId' => c['reply_to'] },
            'author' => { 'login' => c['author'] }, 'commit' => { 'oid' => c['commit'] }, 'originalCommit' => { 'oid' => c['commit'] } }
        end }
      }
    end
    @empty_reviews.each do |review|
      next unless reviews.none? { it['id'] == review['id'] }

      reviews << { 'id' => review['id'], 'databaseId' => review['databaseId'], 'state' => review['state'], 'body' => review['body'], 'url' => review['databaseId'] && "rurl#{review['databaseId']}",
                   'submittedAt' => review['submitted_at'], 'author' => { 'login' => review['author'] || @viewer, '__typename' => review['bot'] ? 'Bot' : 'User' }, 'comments' => { 'nodes' => [] } }
    end
    if @pending_review && reviews.none? { it['id'] == @pending_review }
      reviews << { 'id' => @pending_review, 'state' => 'PENDING', 'author' => { 'login' => @viewer }, 'comments' => { 'nodes' => [] } }
    end
    threads = @comments.reject { it['reply_to'] }.map do |c|
      { 'id' => "PRRT_#{c['databaseId']}", 'isResolved' => @resolved.include?("PRRT_#{c['databaseId']}"), 'diffSide' => c['side'] || 'RIGHT', 'comments' => { 'nodes' => [{ 'databaseId' => c['databaseId'] }] } }
    end
    { 'viewer' => { 'login' => @viewer },
      'repository' => { 'pullRequest' => { 'id' => 'PR1', 'state' => 'OPEN', 'headRefOid' => @head, 'reviews' => { 'nodes' => reviews },
                                                'reviewThreads' => { 'nodes' => threads }, 'comments' => { 'nodes' => issue_nodes } } } }
  end

  def issue_nodes
    @issue_comments.map do |c|
      { 'id' => "IC_#{c['databaseId']}", 'databaseId' => c['databaseId'], 'body' => c['body'], 'url' => "iurl#{c['databaseId']}", 'createdAt' => c['created_at'],
        'author' => { 'login' => c['author'], '__typename' => c['bot'] ? 'Bot' : 'User' } }
    end
  end
end
