require_relative 'repro_fixture'
require_relative '../findings_edit'

class FindingsEditTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Edit = GenerateReviewArtifact::FindingsEdit
  KEY = 'acme/shop/7'.freeze
  SHAS = %w[1 2 3].map { it * 40 }.freeze
  STEPS = '1. Open the cart'.freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate('commits' => SHAS.map { { 'sha' => it } }) })
    @dir = Dir.mktmpdir
    seed('f1', commit: SHAS[1], reproduction_steps: STEPS, root_cause: 'stale flag', root_cause_basis: 'traced')
    seed('f2', commit: SHAS[1])
  end

  def teardown = FileUtils.remove_entry(@dir)

  def seed(id, **data)
    @site.touch(KEY, "findings/#{id}", { 'source' => 'claude', 'file' => 'a.rb', 'line' => 3, 'subject' => id, 'decision' => 'open' }.merge(data.transform_keys(&:to_s)))
  end

  def text_file(text)
    File.join(@dir, "t#{Dir.children(@dir).size}.txt").tap { File.write(it, text) }
  end

  def image(name = "s#{Dir.children(@dir).size}.jpg", bytes: 'jpegbytes')
    File.join(@dir, name).tap { File.binwrite(it, bytes) }
  end

  def edit(id, *args) = capture_io { Edit.run([KEY, id, *args], site: @site) }.first

  def finding(id) = @site.doc(KEY, 'findings', id)['data']

  def walk_doc(name) = @site.doc(KEY, 'walk', name)&.fetch('data')

  def walked(id) = @site.doc(KEY, 'reproduction', "#{id}-walk")&.fetch('data')

  def walk(id, *args, head: SHAS[1]) = edit(id, '--walked', 'seen', '--head', head, *args)

  def test_explanation_and_root_cause_are_written_with_a_basis
    edit('f2', '--explanation-file', text_file('It breaks.'), '--root-cause-file', text_file('A stale flag.'), '--root-cause-basis', 'hypothesis')

    assert_equal ['It breaks.', 'A stale flag.', 'hypothesis'], finding('f2').values_at('explanation', 'root_cause', 'root_cause_basis')
  end

  def test_a_root_cause_without_a_basis_is_refused_unless_the_finding_has_one
    assert_raises(Refused) { edit('f2', '--root-cause-file', text_file('A stale flag.')) }
    assert_nil finding('f2')['root_cause']

    edit('f1', '--root-cause-file', text_file('A different cause.'))

    assert_equal ['A different cause.', 'traced'], finding('f1').values_at('root_cause', 'root_cause_basis')
  end

  def test_proven_is_refused_without_a_reproduced_repro_or_a_seen_walk
    error = assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven') }

    refute_includes error.message, 'repro/f1'
    assert_includes error.message, 'a reproduction with verdict reproduced'
    assert_includes error.message, '--walked seen'
    @site.touch(KEY, 'reproduction/f1-runner', { 'finding' => 'f1', 'name' => 'runner', 'verdict' => 'not_reproduced' })
    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven') }
    assert_equal 'traced', finding('f1')['root_cause_basis']
  end

  def test_proven_is_refused_with_only_an_old_reproduced_repro_doc
    @site.touch(KEY, 'repro/f1', { 'verdict' => 'reproduced' })

    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven') }
  end

  def test_proven_is_accepted_with_a_reproduced_runner_reproduction
    @site.touch(KEY, 'reproduction/f1-runner', { 'finding' => 'f1', 'name' => 'runner', 'verdict' => 'reproduced' })
    edit('f1', '--root-cause-basis', 'proven')

    assert_equal 'proven', finding('f1')['root_cause_basis']
  end

  def test_proven_is_accepted_with_a_reproduction_of_this_finding_that_reproduced
    @site.touch(KEY, 'reproduction/f2-script', { 'finding' => 'f2', 'name' => 'script', 'verdict' => 'reproduced' })
    @site.touch(KEY, 'reproduction/f1-script', { 'finding' => 'f1', 'name' => 'script', 'verdict' => 'not_reproduced' })
    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven') }

    @site.touch(KEY, 'reproduction/f1-app', { 'finding' => 'f1', 'name' => 'app', 'verdict' => 'reproduced' })
    edit('f1', '--root-cause-basis', 'proven')

    assert_equal 'proven', finding('f1')['root_cause_basis']
  end

  def test_proven_is_accepted_with_a_seen_walk_already_recorded
    walk('f1', '--screenshot', image)
    edit('f1', '--root-cause-basis', 'proven')

    assert_equal 'proven', finding('f1')['root_cause_basis']
  end

  def test_proven_is_accepted_with_a_seen_walk_in_the_same_command
    edit('f1', '--root-cause-basis', 'proven', '--walked', 'seen', '--head', SHAS[1], '--screenshot', image)

    assert_equal ['proven', 'reproduced'], [finding('f1')['root_cause_basis'], walked('f1')['verdict']]
  end

  def test_proven_is_refused_when_the_walk_was_not_seen
    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven', '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image) }
    assert_nil walked('f1')
  end

  def test_proven_is_refused_when_a_new_walk_did_not_see_what_the_last_one_saw
    walk('f1', '--screenshot', image)

    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven', '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image) }
    assert_equal 'reproduced', walked('f1')['verdict']
  end

  def test_a_walk_writes_the_record_and_one_doc_per_screenshot_in_one_batch
    first = image('a.jpg', bytes: 'one')
    second = image('b.png', bytes: 'two')
    walk('f1', '--screenshot', first, '--screenshot', second)
    record = walked('f1')

    assert_equal ['walk', 'f1', 'reproduced', SHAS[1]], record.values_at('name', 'finding', 'verdict', 'head')
    assert_equal [{ 'label' => 'review app', 'expected' => 'pass', 'result' => 'fail', 'screenshots' => %w[f1-walk-1-1 f1-walk-1-2] }], record['runs']
    assert_match(/\A\d{4}-\d\d-\d\dT[\d:]+Z\z/, record['at'])
    assert_equal({ 'finding' => 'f1', 'reproduction' => 'f1-walk', 'n' => 1, 'data_url' => "data:image/jpeg;base64,#{['one'].pack('m0')}" }, walk_doc('f1-walk-1-1'))
    assert_equal({ 'finding' => 'f1', 'reproduction' => 'f1-walk', 'n' => 2, 'data_url' => "data:image/png;base64,#{['two'].pack('m0')}" }, walk_doc('f1-walk-1-2'))
    assert_nil finding('f1')['steps_walk']
    assert_equal 1, @site.writes.size
  end

  def test_a_walk_not_seen_is_not_reproduced_and_links_the_review_app
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => 'https://shop-pr-7.example.com' } } })
    edit('f1', '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image)

    assert_equal 'not_reproduced', walked('f1')['verdict']
    assert_equal ['pass', 'https://shop-pr-7.example.com'], walked('f1')['runs'].first.values_at('result', 'url')
  end

  def test_a_walk_on_an_older_page_replaces_its_steps_walk_and_screenshots
    seed('f1', commit: SHAS[1], reproduction_steps: STEPS, steps_walk: { 'result' => 'seen', 'head' => SHAS[1], 'screenshots' => %w[walk/f1-1 walk/f1-2] })
    @site.touch(KEY, 'walk/f1-1', { 'finding' => 'f1', 'n' => 1, 'data_url' => 'data:image/png;base64,AA' })
    @site.touch(KEY, 'walk/f1-2', { 'finding' => 'f1', 'n' => 2, 'data_url' => 'data:image/png;base64,AA' })
    out = walk('f1', '--screenshot', image)

    assert_equal "f1: updated reproduction walk\n", out
    assert_nil finding('f1')['steps_walk']
    assert_equal %w[f1-walk-1-1], @site.docs(KEY, 'walk').map { it['id'] }
  end

  def test_a_walk_at_a_later_commit_is_accepted_and_a_prefix_resolves_to_the_full_sha
    walk('f1', '--screenshot', image, head: SHAS[2][0, 7])

    assert_equal SHAS[2], walked('f1')['head']
  end

  def test_a_walk_can_come_with_the_steps
    edit('f2', '--steps-file', text_file(STEPS), '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image)

    assert_equal [STEPS, 'not_reproduced'], [finding('f2')['reproduction_steps'], walked('f2')['verdict']]
  end

  def test_a_re_walk_with_fewer_screenshots_deletes_the_extras
    walk('f1', '--screenshot', image, '--screenshot', image, '--screenshot', image)
    walk('f1', '--screenshot', image)

    assert_equal [%w[f1-walk-1-1]], walked('f1')['runs'].map { it['screenshots'] }
    assert_equal %w[f1-walk-1-1], @site.docs(KEY, 'walk').map { it['id'] }
  end

  def test_a_walk_is_refused_without_a_screenshot_a_head_or_steps
    assert_raises(Refused) { walk('f1') }
    assert_raises(Refused) { edit('f1', '--walked', 'seen', '--screenshot', image) }
    assert_raises(Refused) { walk('f2', '--screenshot', image) }
    assert_nil walked('f1')
    assert_nil walked('f2')
  end

  def test_a_screenshot_or_head_without_walked_is_refused
    assert_raises(Refused) { edit('f1', '--screenshot', image) }
    assert_raises(Refused) { edit('f1', '--impact-file', text_file('x'), '--head', SHAS[1]) }
  end

  def test_a_walk_before_the_findings_commit_or_at_an_unknown_commit_is_refused
    assert_raises(Refused) { walk('f1', '--screenshot', image, head: SHAS[0]) }
    assert_raises(Refused) { walk('f1', '--screenshot', image, head: 'f' * 40) }
    assert_raises(Refused) { walk('f1', '--screenshot', image, head: SHAS[1][0, 6]) }
    seed('f3', commit: 'e' * 40, reproduction_steps: STEPS)
    error = assert_raises(Refused) { walk('f3', '--screenshot', image) }

    assert_includes error.message, 'not one of the PR'
    assert_nil walked('f1')
    assert_empty @site.docs(KEY, 'walk')
  end

  def test_a_screenshot_over_the_limit_or_of_an_unknown_type_is_refused
    error = assert_raises(Refused) { walk('f1', '--screenshot', image('big.png', bytes: 'x' * ((800 * 1024) + 1))) }

    assert_includes error.message, 'JPEG'
    assert_raises(Refused) { walk('f1', '--screenshot', image('shot.gif')) }
    assert_empty @site.docs(KEY, 'walk')
    walk('f1', '--screenshot', image('edge.jpeg', bytes: 'x' * (800 * 1024)))

    assert walk_doc('f1-walk-1-1')
  end

  def test_a_transcript_walk_keeps_the_text_on_its_run_and_lets_proven_through
    text = "$ curl -X PUT /api/states -d '{\"id\": 3}'\nHTTP/1.1 400 Bad Request"
    out = edit('f1', '--root-cause-basis', 'proven', '--walked', 'seen', '--head', SHAS[1], '--transcript', text_file(text))
    record = walked('f1')

    assert_equal "f1: updated root_cause_basis, reproduction walk\n", out
    assert_equal ['reproduced', 'proven'], [record['verdict'], finding('f1')['root_cause_basis']]
    assert_equal [{ 'label' => 'review app', 'expected' => 'pass', 'result' => 'fail', 'log' => text }], record['runs']
    assert_empty @site.docs(KEY, 'walk')
  end

  def test_a_transcript_walk_replaces_a_screenshot_walk_and_its_screenshots
    walk('f1', '--screenshot', image)
    walk('f1', '--transcript', text_file('HTTP/1.1 400'))

    assert_equal [['HTTP/1.1 400', nil]], walked('f1')['runs'].map { it.values_at('log', 'screenshots') }
    assert_empty @site.docs(KEY, 'walk')
  end

  def test_a_walk_with_both_screenshots_and_a_transcript_or_with_neither_is_refused
    both = assert_raises(Refused) { walk('f1', '--screenshot', image, '--transcript', text_file('HTTP/1.1 400')) }
    neither = assert_raises(Refused) { walk('f1') }

    assert_includes both.message, 'either --screenshot or --transcript'
    assert_includes neither.message, 'either --screenshot or --transcript'
    assert_nil walked('f1')
  end

  def test_a_transcript_that_is_empty_over_the_limit_or_without_walked_is_refused
    assert_raises(Refused) { walk('f1', '--transcript', text_file("  \n")) }
    error = assert_raises(Refused) { walk('f1', '--transcript', text_file('x' * ((100 * 1024) + 1))) }
    assert_includes error.message, '100 KB'
    assert_raises(Refused) { edit('f1', '--transcript', text_file('HTTP/1.1 400')) }
    assert_nil walked('f1')
    walk('f1', '--transcript', text_file('x' * (100 * 1024)))

    assert_equal 100 * 1024, walked('f1')['runs'].first['log'].size
  end

  def test_subject_is_replaced_with_the_text_given
    out = edit('f2', '--subject', '  Her total counts the line twice ')

    assert_equal "f2: updated subject\n", out
    assert_equal 'Her total counts the line twice', finding('f2')['subject']
  end

  def test_tag_is_set
    out = edit('f2', '--tag', 'pre-existing')

    assert_equal "f2: updated tag\n", out
    assert_equal 'pre-existing', finding('f2')['tag']
  end

  def test_an_unknown_tag_is_refused
    assert_raises(Refused) { edit('f2', '--tag', 'urgent') }
  end

  def test_an_empty_subject_is_refused
    error = assert_raises(Refused) { edit('f2', '--subject', ' ') }

    assert_equal 'the subject is empty', error.message
    assert_equal 'f2', finding('f2')['subject']
  end

  def test_drop_retires_a_finding_as_a_dismissal
    out = capture_io { Edit.drop([KEY, 'f2'], site: @site) }.first

    assert_equal "f2: dropped\n", out
    assert_equal 'dropped', finding('f2')['decision']
    assert_match(/\A\d{4}-\d\d-\d\dT/, finding('f2')['dropped_at'])
  end

  def test_drop_refuses_a_github_comment_a_finalized_or_posted_finding_and_an_unknown_one
    seed('f3', source: 'github')
    seed('f4', finalized: true)
    @site.touch(KEY, 'gh/f1', { 'state' => 'posted' })

    { 'f3' => 'f3 is a GitHub comment; its fields are not edited here', 'f4' => 'f4 is finalized',
      'f1' => 'f1 is already posted on GitHub', 'f9' => 'no such finding f9 on acme/shop/7' }.each do |id, message|
      error = assert_raises(Refused) { Edit.drop([KEY, id], site: @site) }

      assert_equal message, error.message
    end
    assert_equal %w[open open open], %w[f1 f3 f4].map { finding(it)['decision'] }
  end

  def test_drop_needs_a_key_and_an_id
    error = assert_raises(Refused) { Edit.drop([KEY], site: @site) }

    assert_equal Edit::DROP_USAGE, error.message
  end

  def test_the_fake_site_refuses_the_names_the_real_server_refuses
    assert_equal 'bad_key', assert_raises(GenerateReviewArtifact::Site::Error) { @site.write(KEY, [{ 'op' => 'create', 'collection' => 'walk', 'id' => 'f1/1', 'data' => {} }]) }.code
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.doc(KEY, 'walk', 'a b') }
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.put_page('acme/shop/8', { 'index.html' => 'x', 'a/b.html' => 'x' }) }
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.put_page('acme/shop/8', { 'index.html' => 1 }) }
  end
end
