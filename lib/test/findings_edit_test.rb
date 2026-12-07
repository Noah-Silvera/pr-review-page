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

    assert_includes error.message, 'repro/f1'
    assert_includes error.message, 'steps_walk'
    @site.touch(KEY, 'repro/f1', { 'verdict' => 'not_reproduced' })
    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven') }
    assert_equal 'traced', finding('f1')['root_cause_basis']
  end

  def test_proven_is_accepted_with_a_reproduced_repro
    @site.touch(KEY, 'repro/f1', { 'verdict' => 'reproduced' })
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

    assert_equal ['proven', 'seen'], [finding('f1')['root_cause_basis'], finding('f1')['steps_walk']['result']]
  end

  def test_proven_is_refused_when_the_walk_was_not_seen
    assert_raises(Refused) { edit('f1', '--root-cause-basis', 'proven', '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image) }
    assert_nil finding('f1')['steps_walk']
  end

  def test_a_walk_writes_the_record_and_one_doc_per_screenshot_in_one_batch
    first = image('a.jpg', bytes: 'one')
    second = image('b.png', bytes: 'two')
    walk('f1', '--screenshot', first, '--screenshot', second)
    record = finding('f1')['steps_walk']

    assert_equal ['seen', SHAS[1], %w[walk/f1-1 walk/f1-2]], record.values_at('result', 'head', 'screenshots')
    assert_match(/\A\d{4}-\d\d-\d\dT[\d:]+Z\z/, record['at'])
    assert_equal({ 'finding' => 'f1', 'n' => 1, 'data_url' => "data:image/jpeg;base64,#{['one'].pack('m0')}" }, walk_doc('f1-1'))
    assert_equal({ 'finding' => 'f1', 'n' => 2, 'data_url' => "data:image/png;base64,#{['two'].pack('m0')}" }, walk_doc('f1-2'))
    refute(finding('f1').values.any? { it.to_s.include?('base64') })
    assert_equal 1, @site.writes.size
  end

  def test_a_walk_at_a_later_commit_is_accepted_and_a_prefix_resolves_to_the_full_sha
    walk('f1', '--screenshot', image, head: SHAS[2][0, 7])

    assert_equal SHAS[2], finding('f1')['steps_walk']['head']
  end

  def test_a_walk_can_come_with_the_steps
    edit('f2', '--steps-file', text_file(STEPS), '--walked', 'not_seen', '--head', SHAS[1], '--screenshot', image)

    assert_equal [STEPS, 'not_seen'], [finding('f2')['reproduction_steps'], finding('f2')['steps_walk']['result']]
  end

  def test_a_re_walk_with_fewer_screenshots_deletes_the_extras
    walk('f1', '--screenshot', image, '--screenshot', image, '--screenshot', image)
    walk('f1', '--screenshot', image)

    assert_equal ['walk/f1-1'], finding('f1')['steps_walk']['screenshots']
    assert walk_doc('f1-1')
    assert_nil walk_doc('f1-2')
    assert_nil walk_doc('f1-3')
  end

  def test_a_walk_is_refused_without_a_screenshot_a_head_or_steps
    assert_raises(Refused) { walk('f1') }
    assert_raises(Refused) { edit('f1', '--walked', 'seen', '--screenshot', image) }
    assert_raises(Refused) { walk('f2', '--screenshot', image) }
    assert_nil finding('f1')['steps_walk']
    assert_nil finding('f2')['steps_walk']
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
    assert_nil finding('f1')['steps_walk']
    assert_empty @site.docs(KEY, 'walk')
  end

  def test_a_screenshot_over_the_limit_or_of_an_unknown_type_is_refused
    error = assert_raises(Refused) { walk('f1', '--screenshot', image('big.png', bytes: 'x' * ((800 * 1024) + 1))) }

    assert_includes error.message, 'JPEG'
    assert_raises(Refused) { walk('f1', '--screenshot', image('shot.gif')) }
    assert_empty @site.docs(KEY, 'walk')
    walk('f1', '--screenshot', image('edge.jpeg', bytes: 'x' * (800 * 1024)))

    assert walk_doc('f1-1')
  end

  def test_the_fake_site_refuses_the_names_the_real_server_refuses
    assert_equal 'bad_key', assert_raises(GenerateReviewArtifact::Site::Error) { @site.write(KEY, [{ 'op' => 'create', 'collection' => 'walk', 'id' => 'f1/1', 'data' => {} }]) }.code
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.doc(KEY, 'walk', 'a b') }
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.put_page('acme/shop/8', { 'index.html' => 'x', 'a/b.html' => 'x' }) }
    assert_raises(GenerateReviewArtifact::Site::Error) { @site.put_page('acme/shop/8', { 'index.html' => 1 }) }
  end
end
