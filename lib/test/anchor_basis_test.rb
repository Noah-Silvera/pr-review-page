require 'minitest/autorun'
require_relative '../build'
require_relative '../store'
require_relative '../sync'
require_relative 'fake_github'

class AnchorBasisTest < Minitest::Test
  Build = GenerateReviewArtifact::Build
  Anchor = GenerateReviewArtifact::Anchor

  class StackGitHub
    attr_reader :owner, :name

    def initialize(head:, texts:, patches: {})
      @head = head
      @texts = texts
      @patches = patches
      @owner = 'acme'
      @name = 'shop'
    end

    def graphql(_query, **_variables) = { 'repository' => { 'pullRequest' => { 'headRefOid' => @head, 'timelineItems' => { 'nodes' => [] } } } }

    def rest(path)
      case path
      when 'pulls/7' then { 'title' => 't', 'body' => '', 'html_url' => 'u', 'user' => { 'login' => 'me' }, 'base' => { 'sha' => 'b0', 'ref' => 'main' }, 'head' => { 'sha' => @head, 'ref' => 'topic' } }
      when %r{\Acompare/} then { 'merge_base_commit' => { 'sha' => 'b0' } }
      when %r{\Acommits/(.+)} then { 'files' => [file_json(Regexp.last_match(1))] }
      end
    end

    def rest_all(path)
      return [file_json(@head).merge('sha' => 'blob-head')] if path.end_with?('/files')

      @texts.keys.reject { it == 'b0' }.map { |sha| { 'sha' => sha, 'commit' => { 'message' => "title #{sha}" }, 'author' => { 'login' => 'me' } } }
    end

    def text_at(_path, ref) = @texts[ref]

    private

    def file_json(sha) = { 'filename' => 'app.rb', 'status' => 'modified', 'patch' => @patches[sha], 'sha' => "blob-#{sha}" }
  end

  C1_PATCH = "@@ -0,0 +1,5 @@\n+a\n+b\n+meant\n+}\n+c".freeze
  C1_TEXT = "a\nb\nmeant\n}\nc\n".freeze
  HEAD_TEXT = "new\n#{C1_TEXT}".freeze

  def doc(*findings)
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [],
      'findings' => findings.each_with_index.map do |(commit, line), index|
        { 'id' => "f#{index + 1}", 'commit' => commit, 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified',
          'file' => 'app.rb', 'line' => line, 'subject' => 's', 'discussion' => 'd', 'impact' => 'i', 'behavior_claim' => false }
      end }
  end

  def build(findings, c1: C1_TEXT, head: HEAD_TEXT, patches: { 'c1' => C1_PATCH })
    github = StackGitHub.new(head: 'c2', texts: { 'c1' => c1, 'c2' => head }, patches:)
    Build.new(doc(*findings), github, terms: []).run['docs'].select { |path, _| path.start_with?('findings/') }.transform_keys { it.delete_prefix('findings/') }
  end

  def anchor(docs, texts)
    github = FakeGitHub.new(head: 'c2', texts:, patches: { 'app.rb' => '@@ -1 +1 @@' })
    store = GenerateReviewArtifact::Store.new(meta: { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'head_sha' => 'c2' } },
                                              findings: docs.transform_values { it.merge('decision' => 'approved', 'body' => 'my comment') }, gh: {}, assess: {}, gh_reply: {}, submit: nil, snapshot: nil, repro: {})
    GenerateReviewArtifact::Sync.new(store, github, clock: -> { 'now' }, terms: [], publisher: Object.new).run['plan']
  end

  def test_a_head_line_is_saved_as_the_line_of_the_commit_it_names
    finding = build([['c1', 4]])['f1']

    assert_equal [3, 'meant', 'commit'], finding.values_at('line', 'line_text', 'line_basis')
  end

  def test_sync_places_that_finding_on_the_meant_head_line_though_the_commit_text_there_is_a_brace
    docs = build([['c1', 4]])
    plan = anchor(docs, { ['app.rb', 'c1'] => C1_TEXT, ['app.rb', 'c2'] => HEAD_TEXT })

    assert_equal [4], plan['actions'].map { it['line'] }
    assert_empty plan['problems']
  end

  def test_a_blank_line_at_the_head_number_does_not_hide_the_meant_line
    c1 = "a\nb\nmeant\n\nc\n"
    docs = build([['c1', 4]], c1:, head: "new\n#{c1}")
    plan = anchor(docs, { ['app.rb', 'c1'] => c1, ['app.rb', 'c2'] => "new\n#{c1}" })

    assert_equal [3, 'meant'], docs['f1'].values_at('line', 'line_text')
    assert_equal [4], plan['actions'].map { it['line'] }
    assert_empty plan['problems']
  end

  def test_three_findings_whose_commit_text_at_the_head_line_is_empty_a_call_and_a_brace_all_anchor
    c1 = "meant one\n\nmeant two\nthis.pause();\nmeant three\n}\ntail\n"
    head = "new\n#{c1}"
    docs = build([['c1', 2], ['c1', 4], ['c1', 6]], c1:, head:, patches: { 'c1' => "@@ -0,0 +1,7 @@\n+meant one\n+\n+meant two\n+this.pause();\n+meant three\n+}\n+tail" })
    plan = anchor(docs, { ['app.rb', 'c1'] => c1, ['app.rb', 'c2'] => head })

    assert_equal [[1, 'meant one'], [3, 'meant two'], [5, 'meant three']], %w[f1 f2 f3].map { docs[it].values_at('line', 'line_text') }
    assert_equal [2, 4, 6], plan['actions'].map { it['line'] }
    assert_empty plan['problems']
  end

  def test_a_line_the_commit_added_but_not_the_mapped_head_line_is_read_as_a_commit_line
    c1 = "a\nb\nc\nd\ne\n"
    docs = build([['c1', 3]], c1:, head: "x\ny\n#{c1}", patches: { 'c1' => "@@ -1,2 +1,5 @@\n a\n b\n+c\n+d\n+e" })

    assert_equal [3, 'c'], docs['f1'].values_at('line', 'line_text')
  end

  def test_the_mapped_head_line_wins_when_the_commit_added_both
    c1 = "a\nb\nc\nd\ne\n"
    docs = build([['c1', 3]], c1:, head: "x\ny\n#{c1}", patches: { 'c1' => "@@ -0,0 +1,5 @@\n+a\n+b\n+c\n+d\n+e" })

    assert_equal [1, 'a'], docs['f1'].values_at('line', 'line_text')
  end

  def test_a_line_only_the_commit_has_is_still_built
    c1 = "a\nb\nc\nd\ne\nf\n"
    docs = build([['c1', 6]], c1:, head: "a\nb\n")

    assert_equal [6, 'f'], docs['f1'].values_at('line', 'line_text')
  end

  def test_a_line_that_is_in_neither_the_head_nor_the_commit_is_refused
    error = assert_raises(Build::Refused) { build([['c1', 99]]) }

    assert_equal 'f1: app.rb:99 is not a line of the PR head c2 nor of c1', error.message
  end

  def test_a_finding_on_the_head_commit_keeps_its_line
    docs = build([['c2', 4]])

    assert_equal [4, 'meant', 'commit'], docs['f1'].values_at('line', 'line_text', 'line_basis')
  end

  def test_follow_maps_the_line_then_falls_back_to_a_unique_text_and_never_guesses
    from = "a\nb\nmeant\n}\n"
    to = "new\na\nb\nmeant\n}\n"

    assert_equal 4, Anchor.follow(from, to, 3, 'meant')
    assert_equal 1, Anchor.follow(from, to, 4, 'new')
    assert_nil Anchor.follow("a\nb\n", "c\n}\nd\n}\n", 1, '}')
    assert_nil Anchor.follow(from, to, 3, nil)
  end

  def test_head_to_commit_reads_the_head_line_and_maps_it
    assert_equal 3, Anchor.head_to_commit(HEAD_TEXT, C1_TEXT, 4)
    assert_nil Anchor.head_to_commit(HEAD_TEXT, C1_TEXT, 99)
  end
end
