require 'minitest/autorun'
require_relative '../store'
require_relative '../sync'
require 'tmpdir'
require 'fileutils'
require_relative '../commands'
require_relative 'fake_github'
require_relative 'fake_site'

class SyncPushesTest < Minitest::Test
  ONE = "@@ -0,0 +1,2 @@\n+one\n+two".freeze
  TWO = "@@ -0,0 +1,2 @@\n+one\n+changed".freeze
  THREE = "@@ -0,0 +1 @@\n+three".freeze
  FOUR = "@@ -0,0 +1 @@\n+four".freeze

  def pull(sha, title, author = 'bob') = { 'sha' => sha, 'title' => title, 'author' => author }

  def github(head, **options) = FakeGitHub.new(head:, texts: {}, patches: {}, **options)

  def run_sync(github, docs = {}, review_data: nil, meta_commits: nil)
    pcommit = docs.select { |path, _| path.start_with?('pcommit/') }.transform_keys { it.delete_prefix('pcommit/') }
    meta = { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'head_sha' => 'h0', 'base' => 'main' } }
    meta['commits'] = meta_commits if meta_commits
    store = GenerateReviewArtifact::Store.new(meta:, findings: {}, pushes: docs['pushes/log'], pcommit:, review_data:)
    result = GenerateReviewArtifact::Sync.new(store, github, clock: -> { 'now' }, terms: [], publisher: Object.new).run
    [result, docs.merge(result['docs'])]
  end

  def written(result) = result['docs'].keys - ['github/snapshot']

  def problems(result) = result['plan']['problems']

  def fetched(github) = github.requests.map(&:last)

  def opened
    gh = github('h1', pr_commits: [pull('a', 'Add a')], commit_files: { 'a' => { 'a.rb' => ONE } })
    run_sync(gh)
  end

  def test_the_first_sync_records_the_opened_push_and_saves_the_commit
    result, = opened

    assert_equal ['pcommit/a', 'pushes/log'], written(result).sort
    assert_equal({ 'sha' => 'a', 'title' => 'Add a', 'message' => "Add a\n\nbody", 'author' => 'bob', 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }] }, result['docs']['pcommit/a'])
    assert_equal [[1, 'h1', nil, 'opened-at', 'opened', 'seen', [{ 'sha' => 'a', 'title' => 'Add a', 'message' => "Add a\n\nbody" }], []]],
                 result['docs']['pushes/log']['pushes'].map { it.values_at('n', 'head', 'before', 'at', 'kind', 'source', 'commits', 'changes') }
  end

  def test_a_second_sync_with_nothing_new_asks_only_for_the_timeline_and_writes_nothing
    _, docs = opened
    gh = github('h1', pr_commits: [pull('a', 'Add a')], commit_files: { 'a' => { 'a.rb' => ONE } })
    result, = run_sync(gh, docs)

    assert_empty written(result)
    assert_equal %w[viewer repository], gh.calls.map(&:first)
    assert_equal ['pulls/7/files'], fetched(gh)
  end

  def test_a_plain_push_between_syncs_is_recorded_as_a_seen_push
    _, docs = opened
    gh = github('h2', pr_commits: [pull('a', 'Add a'), pull('b', 'Add b')], commit_files: { 'b' => { 'b.rb' => THREE } })
    result, = run_sync(gh, docs)

    assert_equal ['pcommit/b', 'pushes/log'], written(result).sort
    push = result['docs']['pushes/log']['pushes'].last
    assert_equal [2, 'h2', 'h1', 'now', 'push', 'seen'], push.values_at('n', 'head', 'before', 'at', 'kind', 'source')
    assert_equal [['a', 'unchanged', 'a', 0, 0], ['b', 'new', nil, 1, 0]], push['changes'].map { it.values_at('sha', 'kind', 'from', 'plus', 'minus') }
    assert_equal ['pulls/7/files', 'pulls/7/commits', 'commits/b'], fetched(gh)
  end

  def force_pushed
    _, docs = run_sync(github('h1', pr_commits: [pull('a', 'Add a'), pull('b', 'Add b'), pull('c', 'Add c')],
                                    commit_files: { 'a' => { 'a.rb' => ONE }, 'b' => { 'b.rb' => ONE }, 'c' => { 'c.rb' => THREE } }))
    gh = github('h2', force_pushes: [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }],
                      pr_commits: [pull('a', 'Add a'), pull('b2', 'Add b'), pull('c2', 'Add c'), pull('d', 'Add d')],
                      commit_files: { 'b2' => { 'b.rb' => TWO }, 'c2' => { 'c.rb' => THREE }, 'd' => { 'd.rb' => FOUR } })
    [*run_sync(gh, docs), gh]
  end

  def test_a_force_push_records_what_became_of_each_commit
    result, = force_pushed
    push = result['docs']['pushes/log']['pushes'].last

    assert_equal [2, 'h2', 'h1', 't2', 'force_push', 'timeline'], push.values_at('n', 'head', 'before', 'at', 'kind', 'source')
    assert_equal [['a', 'unchanged', 'a', 0, 0], ['b2', 'rewritten', 'b', 1, 1], ['c2', 'rebased', 'c', 0, 0], ['d', 'new', nil, 1, 0]],
                 push['changes'].map { it.values_at('sha', 'kind', 'from', 'plus', 'minus') }
  end

  def test_a_force_push_saves_only_the_commit_versions_not_saved_before
    result, = force_pushed

    assert_equal ['pcommit/b2', 'pcommit/c2', 'pcommit/d', 'pushes/log'], written(result).sort
  end

  def test_running_again_after_a_force_push_writes_nothing
    _, docs, gh = force_pushed
    again = github('h2', force_pushes: gh.force_pushes, pr_commits: gh.pr_commits, commit_files: gh.commit_files)
    result, = run_sync(again, docs)

    assert_empty written(result)
    assert_equal ['pulls/7/files'], fetched(again)
  end

  def test_a_saved_commit_is_never_written_again
    _, docs, = force_pushed
    gh = github('h3', pr_commits: [pull('b2', 'Add b')], commit_files: { 'b2' => { 'b.rb' => FOUR } })
    result, = run_sync(gh, docs)

    assert_equal ['pushes/log'], written(result)
    assert_equal ['pulls/7/files', 'pulls/7/commits'], fetched(gh)
  end

  def test_a_commit_the_page_already_holds_is_neither_fetched_nor_saved
    held = { 'sha' => 'a', 'title' => 'Add a', 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }] }
    gh = github('h1', pr_commits: [pull('a', 'Add a')])
    result, = run_sync(gh, review_data: { 'commits' => [held] }, meta_commits: [{ 'sha' => 'a', 'title' => 'Add a' }])

    assert_equal ['pushes/log'], written(result)
    assert_equal ['pulls/7/files', 'pulls/7/commits'], fetched(gh)
  end

  def test_a_held_commit_without_a_message_gets_the_listed_message_in_the_log
    held = { 'sha' => 'a', 'title' => 'Add a', 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }] }
    result, = run_sync(github('h1', pr_commits: [pull('a', 'Add a')]), review_data: { 'commits' => [held] }, meta_commits: [{ 'sha' => 'a', 'title' => 'Add a' }])

    assert_equal [[{ 'sha' => 'a', 'title' => 'Add a', 'message' => "Add a\n\nbody" }]], result['docs']['pushes/log']['pushes'].map { it['commits'] }
  end

  def test_the_commits_the_page_holds_supply_the_files_a_force_push_is_compared_with
    held = { 'sha' => 'b', 'title' => 'Add b', 'files' => [{ 'path' => 'b.rb', 'patch' => ONE }] }
    log = { 'pushes' => [{ 'n' => 1, 'head' => 'h1', 'before' => nil, 'at' => 't', 'kind' => 'opened', 'source' => 'seen', 'commits' => [{ 'sha' => 'b', 'title' => 'Add b' }], 'changes' => [] }] }
    gh = github('h2', force_pushes: [{ 'before' => 'h1', 'after' => 'h2', 'at' => 't2' }], pr_commits: [pull('b2', 'Add b')], commit_files: { 'b2' => { 'b.rb' => ONE } })
    result, = run_sync(gh, { 'pushes/log' => log }, review_data: { 'rewritten_commits' => [held] })

    assert_equal [['b2', 'rebased', 'b', 0, 0]], result['docs']['pushes/log']['pushes'].last['changes'].map { it.values_at('sha', 'kind', 'from', 'plus', 'minus') }
  end

  def test_a_before_head_github_forgot_is_recorded_without_commits_and_the_sync_goes_on
    gh = github('h2', force_pushes: [{ 'before' => 'old', 'after' => 'h2', 'at' => 't2' }], forgotten: ['old'],
                      pr_commits: [pull('a', 'Add a')], commit_files: { 'a' => { 'a.rb' => ONE } })
    result, = run_sync(gh)
    pushes = result['docs']['pushes/log']['pushes']

    assert_equal [['old', 'opened', []], ['h2', 'force_push', [{ 'sha' => 'a', 'title' => 'Add a', 'message' => "Add a\n\nbody" }]]], pushes.map { it.values_at('head', 'kind', 'commits') }
    assert_equal 1, problems(result).count { it.start_with?('pushes: ') && it.include?('Not Found') }
    assert_includes written(result), 'pcommit/a'
    assert_equal false, result['refused']
  end

  def test_a_github_error_in_the_push_step_is_one_problem_line_and_writes_nothing
    gh = github('h1')
    gh.define_singleton_method(:timeline) { raise GenerateReviewArtifact::GitHubError, 'rate limited' }
    result, = run_sync(gh)

    assert_empty written(result)
    assert_equal ['pushes: rate limited'], problems(result)
  end

  def test_the_dump_carries_the_push_docs_and_the_page_commits_into_the_store
    site = FakeSite.new
    key = 'acme/shop/7'
    site.put_page(key, { 'review-data.json' => JSON.generate('commits' => [{ 'sha' => 'a', 'files' => [] }], 'blobs' => { 'x' => 'y' }) })
    site.touch(key, 'review/meta', { 'pr' => { 'number' => 7 } })
    site.touch(key, 'pushes/log', { 'pushes' => [] })
    site.touch(key, 'pcommit/a', { 'sha' => 'a' })
    Dir.mktmpdir do |dir|
      GenerateReviewArtifact::Commands.dump(site, key, dir)
      store = GenerateReviewArtifact::Store.load(dir)

      assert_equal({ 'pushes' => [] }, store.pushes)
      assert_equal({ 'a' => { 'sha' => 'a' } }, store.pcommit)
      assert_equal({ 'commits' => [{ 'sha' => 'a', 'files' => [] }] }, store.review_data)
    end
  end
end
