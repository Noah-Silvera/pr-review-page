require 'minitest/autorun'
require 'json'
require 'tmpdir'
require 'fileutils'
require_relative '../build'

class BuildTest < Minitest::Test
  Build = GenerateReviewArtifact::Build
  FILE = "a\nb\ntarget\nc\n".freeze
  NEW_FILE = "a\nb\nretargeted\nc\n".freeze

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

  def doc(commit)
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [],
      'findings' => [{ 'id' => 'f1', 'commit' => commit, 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified',
                       'file' => 'app.rb', 'line' => 3, 'subject' => 's', 'explanation' => 'd', 'impact' => 'charges twice', 'behavior_claim' => true,
                       'reproduction_steps' => '1. add two items' }] }
  end

  def test_a_pull_request_stacked_on_another_branch_is_diffed_against_that_base
    github = PrGitHub.new(sha: 'c1', text: FILE, base_ref: 'layer-1', base_sha: 'stacked-base')
    data = Build.new(doc('c1'), github, terms: []).run['review_data']

    assert_equal 'compare/stacked-base...c1', github.compared
    assert_equal 'layer-1', data['pr']['base']
  end

  def test_the_review_app_of_the_head_is_recorded_in_the_data_and_the_meta_doc_from_one_lookup
    github = PrGitHub.new(sha: 'c1', text: FILE)
    result = Build.new(doc('c1'), github, terms: []).run
    expected = { 'url' => 'https://qa-pr-7.example.com/', 'environment' => 'qa-pr-7', 'sha' => 'c1', 'checked' => true }

    assert_equal expected, result['review_data']['pr']['review_app']
    assert_equal expected, result['docs']['review/meta']['pr']['review_app']
    assert_equal 1, github.graphql_calls.size
  end

  class RelatedGitHub < PrGitHub
    def rest_all(path)
      return super if path.end_with?('/commits')

      [file_for('app/models/a_thing.rb', 'a'), file_for('app/models/b_thing.rb', 'b')]
    end

    def rest(path) = path.start_with?('commits/') ? { 'files' => [] } : super

    def text_at(path, _ref) = path.include?('a_thing') ? "class AThing\nend\n" : "class BThing\n  AThing\nend\n"

    def file_for(name, sha) = { 'filename' => name, 'status' => 'added', 'patch' => '@@', 'sha' => sha }
  end

  def with_relations_cache(edges)
    Dir.mktmpdir do |home|
      saved = ENV['XDG_STATE_HOME']
      ENV['XDG_STATE_HOME'] = home
      dir = GenerateReviewArtifact::State.new('acme/shop/7').dir
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, 'relations.json'), JSON.generate('version' => 2, 'source' => 'xref', 'head_sha' => 'c1', 'merge_base' => 'b0', 'built_at' => 't', 'plugins' => [], 'walk_errors' => 0, 'edges' => edges))
      yield
    ensure
      saved ? ENV['XDG_STATE_HOME'] = saved : ENV.delete('XDG_STATE_HOME')
    end
  end

  def test_the_plugin_that_built_the_page_is_recorded_for_its_copy_prompts
    result = Build.new(doc('c1'), PrGitHub.new(sha: 'c1', text: FILE), terms: []).run
    expected = { 'name' => 'pr-review-page', 'repository' => 'https://github.com/Noah-Silvera/pr-review-page' }

    assert_equal expected, result['review_data']['pr']['plugin']
    assert_equal expected, result['docs']['review/meta']['pr']['plugin']
  end

  def test_the_reproduction_rule_is_recorded_off_unless_the_repository_turned_it_on
    off = Build.new(doc('c1'), PrGitHub.new(sha: 'c1', text: FILE), terms: []).run
    on = Build.new(doc('c1'), PrGitHub.new(sha: 'c1', text: FILE), terms: [], reproductions: true).run

    assert_equal [false, false], [off['review_data']['pr']['reproductions'], off['docs']['review/meta']['pr']['reproductions']]
    assert_equal [true, true], [on['review_data']['pr']['reproductions'], on['docs']['review/meta']['pr']['reproductions']]
  end

  def test_regex_related_files_are_recorded_as_possible_relations_beside_the_cache
    with_relations_cache([]) do
      result = Build.new(doc('c1'), RelatedGitHub.new(sha: 'c1', text: FILE), terms: []).run
      edge = result['review_data']['relations'].first

      assert_equal 1, result['review_data']['relations'].size
      assert_equal [%w[app/models/b_thing.rb app/models/a_thing.rb constant], 2, false, 'regex'], [[edge['from']['path'], edge['to']['path'], edge['kind']], edge['from']['line'], edge['sure'], edge['basis']]
    end
  end

  def test_the_relations_source_is_recorded_and_says_why_there_are_no_relations
    Dir.mktmpdir do |home|
      saved = ENV['XDG_STATE_HOME']
      ENV['XDG_STATE_HOME'] = home
      result = Build.new(doc('c1'), RelatedGitHub.new(sha: 'c1', text: FILE), terms: []).run

      assert_equal({ 'source' => 'none', 'reason' => 'review-page relations was not run for this review' }, result['review_data']['relations_source'])
      assert_empty result['review_data']['relations']
    ensure
      saved ? ENV['XDG_STATE_HOME'] = saved : ENV.delete('XDG_STATE_HOME')
    end
  end

  def test_a_relations_file_for_the_head_supplies_the_edges
    edge = { 'from' => { 'path' => 'x.rb', 'line' => 1 }, 'to' => { 'path' => 'y.rb', 'line' => 1 }, 'kind' => 'constant', 'why' => 'Y', 'sure' => true, 'count' => 1 }
    with_relations_cache([edge]) do
      result = Build.new(doc('c1'), RelatedGitHub.new(sha: 'c1', text: FILE), terms: []).run

      assert_equal [edge, 'xref'], [result['review_data']['relations'].find { it['from']['path'] == 'x.rb' }, result['review_data']['relations_source']['source']]
    end
  end

  def previous
    Build.new(doc('c1'), PrGitHub.new(sha: 'c1', text: FILE), terms: []).run
  end

  class RefGitHub < PrGitHub
    attr_reader :fetched

    def text_at(path, ref)
      return @text if path == 'app.rb'

      (@fetched ||= []) << [path, ref]
      raise GenerateReviewArtifact::GitHubError, 'HTTP 500' if path == 'lib/boom.rb'

      "x = #{ref}\n" * 30
    end
  end

  REF = 'https://github.com/acme/shop/blob/abc1234/app/x.rb#L10-L12'.freeze

  def ref_doc(text)
    doc('c1').tap { it['findings'][0]['explanation'] = text }
  end

  def test_a_same_repo_code_link_stores_its_file_and_lines
    text = "See [x.rb:10-12](#{REF}), [refund](https://github.com/solidusio/solidus/blob/v4.1/core/refund.rb#L5) and [boom](https://github.com/acme/shop/blob/abc1234/lib/boom.rb#L1)."
    github = RefGitHub.new(sha: 'c1', text: FILE)
    data = Build.new(ref_doc(text), github, terms: []).run['review_data']

    assert_equal({ REF => { 'path' => 'app/x.rb', 'sha' => 'abc1234', 'blob' => 'abc1234:app/x.rb', 'start' => 10, 'end' => 12 } }, data['refs'])
    assert_equal "x = abc1234\n" * 30, data['blobs']['abc1234:app/x.rb']
    assert_equal [['app/x.rb', 'abc1234'], ['lib/boom.rb', 'abc1234']], github.fetched
  end

  def test_a_rebuild_carries_a_stored_link_forward_without_fetching
    first = Build.new(ref_doc("See #{REF}."), RefGitHub.new(sha: 'c1', text: FILE), terms: []).run['review_data']
    github = RefGitHub.new(sha: 'c1', text: FILE)
    again = Build.new(ref_doc("Still #{REF} and https://github.com/acme/shop/blob/abc1234/app/y.rb#L3."), github, terms: [], previous: first).run['review_data']

    assert_equal first['refs'][REF], again['refs'][REF]
    assert_equal first['blobs']['abc1234:app/x.rb'], again['blobs']['abc1234:app/x.rb']
    assert_equal [['app/y.rb', 'abc1234']], github.fetched
    assert_equal({ 'path' => 'app/y.rb', 'sha' => 'abc1234', 'blob' => 'abc1234:app/y.rb', 'start' => 3, 'end' => 3 },
                 again['refs']['https://github.com/acme/shop/blob/abc1234/app/y.rb#L3'])
  end

  def test_referenced_code_is_not_the_prs_own_text_for_the_local_terms_check
    error = assert_raises(Build::Refused) { Build.new(ref_doc("x = abc1234 at #{REF}"), RefGitHub.new(sha: 'c1', text: FILE), terms: ['abc1234']).run }
    assert_match(/abc1234/, error.message)
  end

  def test_a_bad_escape_or_trailing_punctuation_in_a_code_link_does_not_fail_the_build
    text = "See https://github.com/acme/shop/blob/abc1234/app/x.rb, and [bad](https://github.com/acme/shop/blob/abc1234/a%zz.rb#L1)."
    github = RefGitHub.new(sha: 'c1', text: FILE)
    data = Build.new(ref_doc(text), github, terms: []).run['review_data']

    assert_equal ['https://github.com/acme/shop/blob/abc1234/app/x.rb'], data['refs'].keys
    assert_equal [['app/x.rb', 'abc1234']], github.fetched
  end

  def test_a_code_link_in_the_root_cause_stores_its_file
    source = doc('c1')
    source['findings'][0].merge!('root_cause' => "Set at #{REF}", 'root_cause_basis' => 'traced')
    data = Build.new(source, RefGitHub.new(sha: 'c1', text: FILE), terms: []).run['review_data']

    assert_equal [REF], data['refs'].keys
  end

  def test_a_link_to_a_directory_reads_as_no_text
    github = GenerateReviewArtifact::GitHub.new('acme/shop', runner: ->(_args, _input) { '[{"type":"file","name":"x.rb"}]' })

    assert_nil github.text_at('app', 'abc1234')
  end

  def rebuild(commit, previous: nil)
    Build.new(doc(commit), PrGitHub.new(sha: 'c2', text: NEW_FILE), terms: [], previous:).run
  end

  def test_found_by_and_merged_from_reach_the_finding_doc
    source = doc('c1')
    source['findings'][0].merge!('found_by' => %w[a b], 'merged_from' => [{ 'found_by' => ['c'], 'subject' => 's2', 'explanation' => 'd2' }])
    finding = Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: []).run['docs']['findings/f1']

    assert_equal %w[a b], finding['found_by']
    assert_equal 's2', finding['merged_from'][0]['subject']
  end

  def built(source) = Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: []).run['docs']['findings/f1']

  def test_the_finding_doc_carries_the_fields_and_no_claude_draft
    source = doc('c1')
    source['findings'][0].merge!('root_cause' => 'stale flag', 'root_cause_basis' => 'traced')
    finding = built(source)

    assert_equal ['d', 'charges twice', 'stale flag', 'traced'], finding.values_at('explanation', 'impact', 'root_cause', 'root_cause_basis')
    assert_equal '', finding['body']
    assert_nil finding['claude_body']
  end

  def test_the_finding_doc_carries_a_fingerprint_of_its_file_and_subject_only
    first = built(doc('c1'))
    reworded = doc('c1')
    reworded['findings'][0].merge!('explanation' => 'worded differently', 'subject' => first['subject'].upcase + '.')
    other = doc('c1')
    other['findings'][0].merge!('subject' => 'a different issue')

    assert_match(/\A\h{16}\z/, first['fingerprint'])
    assert_equal first['fingerprint'], built(reworded)['fingerprint']
    refute_equal first['fingerprint'], built(other)['fingerprint']
  end

  def test_a_findings_file_written_with_discussion_builds_the_same_doc
    old = doc('c1')
    old['findings'][0]['discussion'] = old['findings'][0].delete('explanation')

    assert_equal built(doc('c1')), built(old)
    refute built(old).key?('discussion')
  end

  def test_a_dropped_entry_written_with_discussion_keeps_its_text_as_explanation
    source = doc('c1').merge('dropped' => [{ 'subject' => 's', 'reason' => 'r', 'discussion' => 'why' }])
    dropped = Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: []).run['docs']['findings/dropped-1']

    assert_equal 'why', dropped['explanation']
    refute dropped.key?('discussion')
  end

  def test_a_ruled_out_candidate_carries_the_text_of_its_pr_head_line
    source = doc('c1').merge('dropped' => [{ 'subject' => 's', 'reason' => 'r', 'file' => 'app.rb', 'line' => 3 }])
    dropped = Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: []).run['docs']['findings/dropped-1']

    assert_equal [nil, 3, 'target', 'head'], dropped.values_at('commit', 'line', 'line_text', 'line_basis')
  end

  def test_a_ruled_out_candidate_off_the_pr_head_keeps_its_line_unanchored
    source = doc('c1').merge('dropped' => [{ 'subject' => 's', 'reason' => 'r', 'file' => 'app.rb', 'line' => 99 }, { 'subject' => 's', 'reason' => 'r' }])
    docs = Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: []).run['docs']

    assert_equal [[nil, nil], [nil, nil]], docs.values_at('findings/dropped-1', 'findings/dropped-2').map { it.values_at('line_text', 'line_basis') }
  end

  def test_root_cause_without_a_basis_a_bad_basis_and_proven_are_refused
    [{ 'root_cause' => 'x' }, { 'root_cause' => 'x', 'root_cause_basis' => 'guess' }, { 'root_cause' => 'x', 'root_cause_basis' => 'proven' }].each do |extra|
      source = doc('c1')
      source['findings'][0].merge!(extra)

      assert_raises(Build::Refused) { built(source) }
    end
  end

  def test_ask_starters_reach_the_finding_doc
    source = doc('c1')
    source['findings'][0]['ask_starters'] = ['Does this charge twice?', 'Which test covers it?']

    assert_equal ['Does this charge twice?', 'Which test covers it?'], built(source)['ask_starters']
  end

  def test_ask_starters_must_be_one_to_three_short_questions
    [[], ['a', 'b', 'c', 'd'], [''], [7], 'one', ['x' * 141]].each do |starters|
      source = doc('c1')
      source['findings'][0]['ask_starters'] = starters

      assert_raises(Build::Refused, starters.inspect) { built(source) }
    end
  end

  def test_local_terms_in_the_fields_are_refused_and_the_pr_own_text_is_allowed
    {
      'explanation' => 'secret-box', 'impact' => 'secret-box', 'reproduction_steps' => 'open secret-box', 'root_cause' => 'secret-box', 'ask_starters' => ['Why secret-box?']
    }.each do |field, text|
      source = doc('c1')
      source['findings'][0].merge!('root_cause_basis' => 'traced', field => text)

      assert_raises(Build::Refused) { Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: ['secret-box']).run }
    end
    own = doc('c1')
    own['findings'][0]['explanation'] = 'secret-box'

    assert Build.new(own, PrGitHub.new(sha: 'c1', text: "secret-box\nb\ntarget\n"), terms: ['secret-box']).run
  end

  def test_impact_reaches_the_finding_doc_but_not_the_body
    finding = previous['docs']['findings/f1']

    assert_equal 'charges twice', finding['impact']
    refute_includes finding['body'], 'charges twice'
  end

  def test_behavior_claim_and_steps_reach_the_finding_doc_but_not_the_body
    finding = previous['docs']['findings/f1']

    assert_equal [true, '1. add two items'], finding.values_at('behavior_claim', 'reproduction_steps')
    refute_includes finding['body'], 'add two items'
  end

  def test_a_finding_without_provenance_builds_without_the_keys
    finding = previous['docs']['findings/f1']

    refute finding.key?('found_by')
    refute finding.key?('merged_from')
  end

  def test_previous_keeps_a_finding_on_a_rewritten_commit
    old = previous['review_data']
    result = rebuild('c1', previous: old)
    data = result['review_data']
    finding = result['docs']['findings/f1']

    assert_equal ['c1'], data['rewritten_commits'].map { it['sha'] }
    assert_equal 'c1', finding['commit']
    assert_equal 'target', finding['line_text']
    assert finding['rewritten']
    assert_equal FILE, data['blobs']['blob-c1']
    assert_equal ['c2'], data['commits'].map { it['sha'] }
    assert_equal [{ 'sha' => 'c1', 'title' => 'title c1' }], result['docs']['review/meta']['rewritten_commits']
    assert_equal data['built_at'], result['docs']['review/meta']['built_at']
  end

  def test_previous_carries_earlier_rewritten_commits_again
    first = rebuild('c1', previous: previous['review_data'])['review_data']
    again = Build.new(doc('c1'), PrGitHub.new(sha: 'c3', text: NEW_FILE), terms: [], previous: first).run

    assert_equal %w[c1 c2], again['review_data']['rewritten_commits'].map { it['sha'] }.sort
    assert again['docs']['findings/f1']['rewritten']
  end

  def test_previous_still_refuses_a_commit_in_neither
    error = assert_raises(Build::Refused) { rebuild('zzz', previous: previous['review_data']) }

    assert_match(/not in the PR/, error.message)
  end

  def test_without_previous_a_removed_commit_is_refused
    error = assert_raises(Build::Refused) { rebuild('c1') }

    assert_match(/not in the PR/, error.message)
  end

  def test_without_previous_the_data_has_no_rewritten_key
    result = rebuild('c2')

    refute result['review_data'].key?('rewritten_commits')
    refute result['docs']['review/meta'].key?('rewritten_commits')
    refute result['docs']['findings/f1'].key?('rewritten')
  end

  class OutdatedCommentGitHub < PrGitHub
    attr_reader :fetched

    def initialize(comments:, **)
      super(**)
      @comments = comments
    end

    def rest_all(path) = path.end_with?('/comments') ? @comments : super

    def text_at(path, ref)
      return @text unless ref == 'd1'

      (@fetched ||= []) << [path, ref]
      raise GenerateReviewArtifact::GitHubError, 'HTTP 500' if path == 'lib/boom.rb'

      "x\ny\nat d1\n"
    end
  end

  SAMPLE_ONLY = { 'commits' => [{ 'sha' => 'd1', 'title' => 'Update DB sample', 'message' => 'Update DB sample', 'author' => 'me',
                                  'files' => [{ 'path' => 'db/sample.sql', 'status' => 'modified', 'patch' => nil, 'blob' => nil }] }],
                  'blobs' => {}, 'refs' => {} }.freeze

  def outdated(path, commit = 'd1') = { 'path' => path, 'line' => nil, 'original_line' => 3, 'commit_id' => commit, 'original_commit_id' => commit }

  def test_an_outdated_comment_on_a_file_its_commit_did_not_change_keeps_that_files_text
    github = OutdatedCommentGitHub.new(sha: 'c2', text: NEW_FILE, comments: [outdated('app.rb'), outdated('lib/boom.rb'), outdated('app.rb', 'gone'), outdated('lib/other.rb', 'c2')])
    data = Build.new(doc('c2'), github, terms: [], previous: JSON.parse(JSON.generate(SAMPLE_ONLY))).run['review_data']

    assert_equal ['d1'], data['rewritten_commits'].map { it['sha'] }
    assert_equal "x\ny\nat d1\n", data['blobs']['d1:app.rb']
    refute data['blobs'].key?('d1:lib/boom.rb')
    refute data['blobs'].keys.any? { it.start_with?('gone:', 'c2:') }
    assert_equal [%w[app.rb d1], %w[lib/boom.rb d1]], github.fetched
  end

  def test_a_rebuild_carries_a_comments_file_text_forward_without_fetching
    first = Build.new(doc('c2'), OutdatedCommentGitHub.new(sha: 'c2', text: NEW_FILE, comments: [outdated('app.rb')]), terms: [], previous: JSON.parse(JSON.generate(SAMPLE_ONLY))).run['review_data']
    github = OutdatedCommentGitHub.new(sha: 'c3', text: NEW_FILE, comments: [outdated('app.rb')])
    again = Build.new(doc('c3'), github, terms: [], previous: first).run['review_data']

    assert_equal "x\ny\nat d1\n", again['blobs']['d1:app.rb']
    assert_nil github.fetched
  end

  def reproduction_doc(dir, **run)
    entry = { 'name' => 'request', 'title' => 'Request spec', 'verdict' => 'reproduced', 'command' => 'bin/rspec spec/requests/cart_spec.rb',
              'files' => [{ 'path' => 'spec/requests/cart_spec.rb', 'text' => 'it charges once' }],
              'runs' => [{ 'label' => 'head', 'commit' => 'abc1234', 'expected' => 'pass', 'result' => 'fail', **run.transform_keys(&:to_s) }] }
    source = doc('c1')
    source['findings'][0]['reproductions'] = [entry]
    Build.new(source, PrGitHub.new(sha: 'c1', text: FILE), terms: ['secret-box'], base_dir: dir)
  end

  def test_reproductions_are_written_as_their_own_docs_with_screenshots_from_the_findings_folder
    Dir.mktmpdir do |dir|
      File.binwrite(File.join(dir, 'seen.png'), 'png-bytes')
      docs = reproduction_doc(dir, screenshots: ['seen.png']).run['docs']

      record = docs.fetch('reproduction/f1-request')
      assert_equal %w[f1 reproduced bin/rspec\ spec/requests/cart_spec.rb], record.values_at('finding', 'verdict', 'command')
      assert_equal ['f1-request-1-1'], record['runs'][0]['screenshots']
      assert_equal "data:image/png;base64,#{['png-bytes'].pack('m0')}", docs.fetch('walk/f1-request-1-1')['data_url']
      refute_includes docs.fetch('findings/f1'), 'reproductions'
    end
  end

  def test_a_screenshot_over_the_size_limit_is_refused
    Dir.mktmpdir do |dir|
      File.binwrite(File.join(dir, 'big.png'), 'x' * (801 * 1024))
      error = assert_raises(Build::Refused) { reproduction_doc(dir, screenshots: ['big.png']).run }

      assert_includes error.message, 'over the 800 KB limit'
    end
  end

  def test_a_local_term_in_a_reproduction_is_refused
    Dir.mktmpdir do |dir|
      error = assert_raises(Build::Refused) { reproduction_doc(dir, log: 'ran on secret-box').run }

      assert_includes error.message, 'f1 reproductions request run head log'
    end
  end
end
