require 'json'
require 'tmpdir'
require_relative '../build'
require_relative '../commands'

module SampleReview
  FILE = "a\nb\ntarget\nc\n".freeze
  KEY = 'acme/shop/7'.freeze

  class PrGitHub
    attr_reader :compared, :owner, :name, :graphql_calls

    def initialize(sha:, text:, base_ref: 'main', base_sha: 'b0')
      @sha = sha
      @text = text
      @base_ref = base_ref
      @base_sha = base_sha
      @owner = 'acme'
      @name = 'shop'
    end

    def graphql(_query, **_variables)
      (@graphql_calls ||= []) << 1
      { 'repository' => { 'pullRequest' => { 'headRefOid' => @sha, 'timelineItems' => { 'nodes' => [
        { 'deployment' => { 'environment' => 'qa-pr-7', 'commitOid' => @sha, 'latestStatus' => { 'state' => 'SUCCESS', 'environmentUrl' => 'https://qa-pr-7.example.com/' } } }
      ] } } } }
    end

    def rest(path)
      case path
      when 'pulls/7' then { 'title' => 't', 'body' => '', 'html_url' => 'u', 'user' => { 'login' => 'me' }, 'base' => { 'sha' => @base_sha, 'ref' => @base_ref }, 'head' => { 'sha' => @sha, 'ref' => 'topic' } }
      when %r{\Acompare/} then (@compared = path) && { 'merge_base_commit' => { 'sha' => 'b0' } }
      when %r{\Acommits/} then { 'files' => [file_json] }
      end
    end

    def rest_all(path)
      path.end_with?('/commits') ? [{ 'sha' => @sha, 'commit' => { 'message' => "title #{@sha}\n\nbody" }, 'author' => { 'login' => 'me' } }] : [file_json]
    end

    def text_at(_path, _ref) = @text

    private

    def file_json = { 'filename' => 'app.rb', 'status' => 'modified', 'patch' => '@@ -1 +1 @@', 'sha' => "blob-#{@sha}" }
  end

  module_function

  def doc(commit)
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [],
      'findings' => [{ 'id' => 'f1', 'commit' => commit, 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified',
                       'file' => 'app.rb', 'line' => 3, 'subject' => 's', 'explanation' => 'd', 'impact' => 'charges twice', 'behavior_claim' => true,
                       'reproduction_steps' => '1. add two items' }] }
  end

  def page_doc(commit)
    doc(commit).merge('findings' => [
      { 'id' => 'f1', 'commit' => commit, 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'file' => 'app.rb', 'line' => 3,
        'subject' => 'The total counts the target line twice', 'explanation' => 'The loop adds the target line, then adds it again after the loop.',
        'impact' => 'Every cart with that line is charged twice.', 'behavior_claim' => true, 'reproduction_steps' => "1. Add two items.\n2. Open the cart.\n3. See the total doubled." },
      { 'id' => 'f2', 'commit' => commit, 'label' => 'suggestion', 'tag' => 'non-blocking', 'confidence' => 'plausible', 'file' => 'app.rb', 'line' => 1,
        'subject' => 'Name the first step', 'explanation' => 'A one-letter name hides what the first line does.', 'impact' => 'Readers have to trace it.', 'behavior_claim' => false },
      { 'id' => 'f3', 'commit' => commit, 'label' => 'question', 'tag' => 'if-minor', 'confidence' => 'plausible', 'file' => 'app.rb', 'line' => 2,
        'subject' => 'Is the second step still needed', 'explanation' => 'Nothing reads what it sets.', 'impact' => 'Dead code to maintain.', 'behavior_claim' => false }
    ])
  end

  def seed(site, sha: 'c1')
    github = PrGitHub.new(sha:, text: FILE)
    result = GenerateReviewArtifact::Build.new(page_doc(sha), github, terms: []).run
    Dir.mktmpdir('review-page-seed') do |out|
      data = result['review_data']
      File.write(File.join(out, 'review-data.json'), JSON.generate(data))
      File.write(File.join(out, 'index.html'), GenerateReviewArtifact::Commands.render_page(data))
      GenerateReviewArtifact::Commands.highlighter.each { |name, content| File.write(File.join(out, name), content) }
      GenerateReviewArtifact::Commands.write_docs(out, result['docs'])
      GenerateReviewArtifact::Commands.publish(site, out, github: ->(_repo) { github }, sync: false)
    end
    "#{site.page_base}/r/#{KEY}/"
  end
end
