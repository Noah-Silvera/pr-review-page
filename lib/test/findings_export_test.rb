require_relative 'repro_fixture'
require_relative '../build'
require_relative '../round'
require_relative '../findings_export'

class FindingsExportTest < Minitest::Test
  include ReproFixture

  Build = GenerateReviewArtifact::Build
  Commands = GenerateReviewArtifact::Commands
  Refused = GenerateReviewArtifact::Commands::Refused

  class StackGitHub
    attr_reader :owner, :name
    attr_accessor :head

    def initialize(texts:, patches:, head:)
      @texts = texts
      @patches = patches
      @head = head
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
      return [file_json(@head)] if path.end_with?('/files')
      return [] if path.end_with?('/comments')

      shas.map { |sha| { 'sha' => sha, 'commit' => { 'message' => "title #{sha}" }, 'author' => { 'login' => 'me' } } }
    end

    def text_at(_path, ref) = @texts[ref]

    private

    def shas = @texts.keys.take(@texts.keys.index(@head) + 1)

    def file_json(sha) = { 'filename' => 'app.rb', 'status' => 'modified', 'patch' => @patches[sha], 'sha' => "blob-#{sha}" }
  end

  C1 = "a\nb\nmeant\nc\nd\n".freeze
  C2 = "new\n#{C1}".freeze
  C3 = "top\n#{C2}".freeze
  TEXTS = { 'c1' => C1, 'c2' => C2, 'c3' => C3 }.freeze
  PATCHES = { 'c1' => "@@ -0,0 +1,5 @@\n+a\n+b\n+meant\n+c\n+d", 'c2' => "@@ -1,5 +1,6 @@\n+new\n a\n b\n meant\n c\n d",
              'c3' => "@@ -1,6 +1,7 @@\n+top\n new\n a\n b\n meant\n c\n d" }.freeze

  def finding(id, commit, line, **overrides)
    { 'id' => id, 'commit' => commit, 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'file' => 'app.rb', 'line' => line,
      'subject' => "subject #{id}", 'explanation' => "explanation #{id}", 'impact' => "impact #{id}", 'behavior_claim' => true }.merge(overrides.transform_keys(&:to_s))
  end

  def findings_file
    { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [{ 'sha' => 'c1', 'verdict' => 'adds the lines' }],
      'findings' => [
        finding('f1', 'c1', 4, reproduction_steps: "1. open\n2. see", root_cause: 'the loop', root_cause_basis: 'traced', suggestion: 'drop it',
                               suggestion_code: 'x', ask_starters: ['why?'], deferred_to: 'a later ticket', found_by: ['skill-a']),
        finding('f2', 'c1', 2),
        finding('f3', 'c2', 1, label: 'nitpick', tag: 'non-blocking', behavior_claim: false),
        finding('f4', 'c1', 6, merged_from: [{ 'subject' => 'the other one', 'explanation' => 'said the same', 'found_by' => 'skill-b' }])
      ],
      'dropped' => [{ 'subject' => 'ruled out', 'reason' => 'not reachable', 'explanation' => 'only tests call it', 'file' => 'app.rb', 'line' => 5 }] }
  end

  def setup
    setup_repro
    @site = FakeSite.new
    @github = StackGitHub.new(texts: TEXTS, patches: PATCHES, head: 'c2')
    @out = File.join(@tmp, 'export', 'findings.json')
    publish(Build.new(findings_file, @github, terms: []).run, @state.dir)
    @site.touch(KEY, 'findings/f2', doc('f2').merge('decision' => 'dropped', 'dropped_at' => 'then'))
    @site.touch(KEY, 'findings/f3', doc('f3').merge('decision' => 'approved', 'finalized' => true, 'body' => 'please rename'))
    @site.touch(KEY, 'findings/c900', { 'id' => 'c900', 'source' => 'github', 'author' => 'someone', 'commit' => 'c1', 'file' => 'app.rb', 'line' => 1,
                                        'subject' => 'a comment', 'body' => 'hi', 'decision' => 'open' })
    @github.head = 'c3'
    round_finding = finding('r1-f1', 'c3', 1, line_text: 'top', subject: 'the new top line')
    capture_io do
      GenerateReviewArtifact::Round.record(@site, @state, number: 1, specs: 'static', static_reason: 'no stack', head: 'c3', terms: [], clock: -> { 'now' },
                                                          assess: { 'verdicts' => [], 'summary' => 'one new finding' }, findings: { 'findings' => [round_finding] })
    end
  end

  def teardown = teardown_repro

  def publish(result, dir, replace: false)
    out = File.join(dir, 'build')
    FileUtils.mkdir_p(out)
    data = result['review_data']
    File.write(File.join(out, 'review-data.json'), JSON.generate(data))
    File.write(File.join(out, 'index.html'), Commands.render_page(data))
    Commands.highlighter.each { |name, content| File.write(File.join(out, name), content) }
    Commands.write_docs(out, result['docs'])
    capture_io { Commands.publish(@site, dir, github: ->(_repo) { @github }, replace:, sync: false) }.first
  end

  def doc(id) = @site.doc(KEY, 'findings', id)['data']

  def finding_docs = @site.docs(KEY, 'findings').to_h { [it['id'], it['data']] }

  def export(key = KEY)
    capture_io { GenerateReviewArtifact::FindingsExport.run([key, '--out', @out], site: @site, github_for: ->(_repo) { @github }) }
  end

  def exported
    export
    JSON.parse(File.read(@out))
  end

  def rebuild_and_replace(file = @out)
    previous = JSON.parse(File.read(File.join(@state.dir, 'build', 'review-data.json')))
    result = Build.new(JSON.parse(File.read(file)), @github, terms: [], previous:, base_dir: File.dirname(file)).run
    publish(result, File.join(@tmp, 'rebuild'), replace: true)
  end

  def test_a_round_trip_through_export_rebuild_and_replace_leaves_the_finding_docs_unchanged
    before = finding_docs
    export
    rebuild_and_replace
    after = finding_docs

    assert_equal before.keys.sort, after.keys.sort
    assert_equal before.except('r1-f1'), after.except('r1-f1')
    assert_equal before['r1-f1'].merge('line_basis' => 'commit'), after['r1-f1']
  end

  def test_the_file_has_the_pr_the_commit_verdicts_and_every_finding_claude_wrote
    file = exported

    assert_empty GenerateReviewArtifact::Schema.problems(file)
    assert_equal({ 'repo' => 'acme/shop', 'number' => 7 }, file['pr'])
    assert_equal [{ 'sha' => 'c1', 'verdict' => 'adds the lines' }], file['commits']
    assert_equal %w[f1 f2 f3 f4 r1-f1], file['findings'].map { it['id'] }
    assert_equal [{ 'label' => 'thought', 'tag' => 'non-blocking', 'subject' => 'ruled out', 'explanation' => 'only tests call it', 'file' => 'app.rb', 'line' => 6, 'reason' => 'not reachable' }],
                 file['dropped']
  end

  def test_a_finding_keeps_every_field_of_the_schema_its_doc_holds
    f1 = exported['findings'].first

    assert_equal findings_file['findings'].first.except('line').merge('line' => 5, 'line_text' => 'meant', 'fingerprint' => doc('f1')['fingerprint']), f1
  end

  def test_a_line_is_written_as_the_head_line_build_maps_back_onto_the_commit_line
    lines = exported['findings'].to_h { [it['id'], it['line']] }

    assert_equal [3, 1, 1, 5], %w[f1 f2 f3 f4].map { doc(it)['line'] }
    assert_equal({ 'f1' => 5, 'f2' => 3, 'f3' => 2, 'f4' => 7, 'r1-f1' => 1 }, lines)
  end

  def test_a_dropped_finding_is_exported_with_its_fields
    f2 = exported['findings'].find { it['id'] == 'f2' }

    assert_equal ['subject f2', 'c1', 3], f2.values_at('subject', 'commit', 'line')
    refute f2.key?('decision')
  end

  def test_a_finalized_finding_is_exported
    f3 = exported['findings'].find { it['id'] == 'f3' }

    assert_equal ['nitpick', 'non-blocking', false, 'c2'], f3.values_at('label', 'tag', 'behavior_claim', 'commit')
    refute f3.key?('finalized')
  end

  def test_a_merged_finding_keeps_what_it_was_merged_from
    f4 = exported['findings'].find { it['id'] == 'f4' }

    assert_equal [{ 'subject' => 'the other one', 'explanation' => 'said the same', 'found_by' => 'skill-b' }], f4['merged_from']
  end

  def test_a_github_comment_and_a_reviewer_comment_are_left_out
    @site.touch(KEY, 'findings/n-1', { 'id' => 'n-1', 'source' => 'reviewer', 'commit' => 'c1', 'file' => 'app.rb', 'line' => 1, 'subject' => 'mine', 'decision' => 'open' })
    ids = exported['findings'].map { it['id'] }

    refute_includes ids, 'c900'
    refute_includes ids, 'n-1'
  end

  def test_a_subject_the_reviewer_edited_keeps_the_fingerprint_so_the_replace_goes_through
    @site.touch(KEY, 'findings/f1', doc('f1').merge('subject' => 'a better subject'))
    before = finding_docs
    export
    rebuild_and_replace

    assert_equal 'a better subject', JSON.parse(File.read(@out))['findings'].first['subject']
    assert_equal before['f1'], finding_docs['f1']
  end

  def test_a_reproduction_with_a_screenshot_is_exported_with_the_image_beside_the_file
    shot = File.join(@tmp, 'shot.png')
    File.binwrite(shot, "\x89PNG fake".b)
    docs = GenerateReviewArtifact::Reproduction.docs('f1', { 'name' => 'walk', 'title' => 'Walk', 'verdict' => 'reproduced',
                                                             'runs' => [{ 'label' => 'review app', 'url' => 'https://app.example.com/', 'result' => 'fail', 'screenshots' => [shot] }] }, at: 'then')
    docs.each { |path, data| @site.touch(KEY, path, data) }
    @site.touch(KEY, 'findings/f1', doc('f1').merge('root_cause_basis' => 'proven'))
    before = @site.docs(KEY).to_h { ["#{it['collection']}/#{it['id']}", it['data']] }
    f1 = exported['findings'].first

    assert_equal 'proven', f1['root_cause_basis']
    assert_equal ['findings-screenshots/f1-walk-1-1.png'], f1['reproductions'].first['runs'].first['screenshots']
    assert_equal "\x89PNG fake".b, File.binread(File.join(File.dirname(@out), 'findings-screenshots', 'f1-walk-1-1.png'))
    rebuild_and_replace
    after = @site.docs(KEY).to_h { ["#{it['collection']}/#{it['id']}", it['data']] }

    assert_equal before.slice('reproduction/f1-walk', 'walk/f1-walk-1-1'), after.slice('reproduction/f1-walk', 'walk/f1-walk-1-1')
  end

  def test_a_line_no_head_line_maps_back_to_is_named_and_written_as_the_nearest
    texts = TEXTS.merge('c4' => C3.sub("meant\n", ''))
    @github = StackGitHub.new(texts:, patches: PATCHES.merge('c4' => "@@ -1,8 +1,7 @@\n top\n new\n a\n b\n-meant\n c\n d"), head: 'c4')
    _out, err = export
    f1 = JSON.parse(File.read(@out))['findings'].first

    assert_match(/f1: no line of app\.rb at the PR head c4 maps back to line 3 of c1; exported line \d+, which a rebuild puts on line \d+/, err)
    assert_kind_of Integer, f1['line']
  end

  def test_a_finding_on_a_commit_the_pr_no_longer_has_keeps_its_line
    @github = StackGitHub.new(texts: { 'c2' => C2, 'c3' => C3 }, patches: PATCHES, head: 'c3')

    assert_equal 3, exported['findings'].first['line']
  end

  def test_a_key_without_a_page_is_refused
    error = assert_raises(Refused) { export('acme/shop/8') }

    assert_match(/no page for acme\/shop\/8/, error.message)
  end

  def test_without_out_it_is_refused_with_the_usage
    error = assert_raises(Refused) { GenerateReviewArtifact::FindingsExport.run([KEY], site: @site, github_for: ->(_repo) { @github }) }

    assert_match(/findings export <owner\/repo\/n> --out <file>/, error.message)
  end

  def test_an_unreachable_server_exits_3_and_writes_nothing
    env = { 'HOME' => @tmp, 'REVIEW_SITE_URL' => 'http://127.0.0.1:1', 'REVIEW_PAGE_UNATTENDED' => '1', 'GH_TOKEN' => nil, 'GITHUB_TOKEN' => nil }
    _out, err, status = Open3.capture3(env, RbConfig.ruby, File.expand_path('../../bin/review-page', __dir__), 'findings', 'export', KEY, '--out', @out)

    assert_equal 3, status.exitstatus, err
    assert_match(/could not check/, err)
    refute File.exist?(@out)
  end
end
