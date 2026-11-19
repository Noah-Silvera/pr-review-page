require 'set'
require_relative '../github'

class FakeGitHub
  attr_reader :owner, :name, :calls
  attr_accessor :comments, :texts, :patches, :empty_reviews, :hidden, :resolved

  def initialize(viewer: 'viewer', head: 'h1', comments: [], texts: {}, patches: {}, empty_reviews: [], hidden: [], resolved: [])
    @owner = 'acme'
    @name = 'shop'
    @viewer = viewer
    @head = head
    @comments = comments
    @texts = texts
    @patches = patches
    @empty_reviews = empty_reviews
    @hidden = hidden
    @resolved = resolved
    @calls = []
    @next_id = 900
  end

  def graphql(query, **variables)
    @calls << [query[/\A\s*(query|mutation)[^{]*\{\s*(\w+)/, 2], variables]
    case @calls.last.first
    when 'viewer' then read_state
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
                     'review' => input[:pullRequestReviewId], 'state' => 'PENDING', 'author' => @viewer, 'commit' => @head }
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

  def rest_all(_path) = @patches.map { |path, patch| { 'filename' => path, 'patch' => patch } }

  def rest(_path, method: 'GET', body: nil)
    @calls << ['rest', method, body]
    id = (@next_id += 1)
    @comments << { 'id' => "N#{id}", 'databaseId' => id, 'path' => body[:path], 'line' => body[:line], 'body' => body[:body],
                   'review' => "R#{id}", 'state' => 'COMMENTED', 'author' => @viewer, 'commit' => @head }
    { 'id' => id }
  end

  def text_at(path, ref) = @texts[[path, ref]] || @texts[path]

  def mutations = @calls.map(&:first).reject { %w[viewer rest node].include?(it) }

  private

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
      reviews << { 'id' => review['id'], 'state' => review['state'], 'author' => { 'login' => @viewer }, 'comments' => { 'nodes' => [] } } if reviews.none? { it['id'] == review['id'] }
    end
    if @pending_review && reviews.none? { it['id'] == @pending_review }
      reviews << { 'id' => @pending_review, 'state' => 'PENDING', 'author' => { 'login' => @viewer }, 'comments' => { 'nodes' => [] } }
    end
    threads = @comments.reject { it['reply_to'] }.map do |c|
      { 'id' => "PRRT_#{c['databaseId']}", 'isResolved' => @resolved.include?("PRRT_#{c['databaseId']}"), 'comments' => { 'nodes' => [{ 'databaseId' => c['databaseId'] }] } }
    end
    { 'viewer' => { 'login' => @viewer },
      'repository' => { 'pullRequest' => { 'id' => 'PR1', 'state' => 'OPEN', 'headRefOid' => @head, 'reviews' => { 'nodes' => reviews },
                                                'reviewThreads' => { 'nodes' => threads } } } }
  end
end
