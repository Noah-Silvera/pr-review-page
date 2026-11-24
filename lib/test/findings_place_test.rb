require_relative 'repro_fixture'
require_relative 'placement_fixture'
require_relative '../findings_place'

class FindingsPlaceTest < Minitest::Test
  include PlacementFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Place = GenerateReviewArtifact::FindingsPlace
  KEY = 'acme/shop/7'.freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) })
  end

  def seed_finding(id, **fields) = @site.touch(KEY, "findings/#{id}", finding(id, **fields)['data'])

  def place(*args) = capture_io { Place.run(['--key', KEY, *args], site: @site) }.first

  def stored(id) = @site.doc(KEY, 'place', id)&.fetch('data')

  def test_it_prints_the_lines_and_writes_the_place_docs
    seed_finding('f1')
    seed_finding('f2', line_text: 'zzz')
    out = place

    assert_equal "f1: #{OLD[0, 10]} → #{C2[0, 10]} line 3 (blame)\nf2: #{OLD[0, 10]} outdated, #{C1[0, 10]} no longer holds it\nplaced 1, outdated 1, unchanged 0\n", out
    assert_equal [C2, 3], stored('findings_f1').values_at('commit', 'line')
    assert_equal true, stored('findings_f2')['outdated']
  end

  def test_the_items_own_commit_and_line_are_not_touched
    seed_finding('f1')
    place

    assert_equal [OLD, 3], @site.doc(KEY, 'findings', 'f1')['data'].values_at('commit', 'line')
  end

  def test_a_dry_run_writes_nothing
    seed_finding('f1')
    out = place('--dry-run')

    assert_includes out, "dry run: placed 1, outdated 0, unchanged 0\n"
    assert_empty @site.writes
    assert_nil stored('findings_f1')
  end

  def test_a_second_run_changes_nothing
    seed_finding('f1')
    place
    out = place

    assert_includes out, 'placed 0, outdated 0, unchanged 1'
    assert_equal 1, @site.writes.size
  end

  def test_a_changed_place_doc_is_rewritten
    seed_finding('f1')
    @site.touch(KEY, 'place/findings_f1', { 'item' => 'findings/f1', 'from' => OLD, 'commit' => C1, 'line' => 1, 'outdated' => false, 'how' => 'paired' })
    out = place

    assert_includes out, 'placed 1, outdated 0, unchanged 0'
    assert_equal [C2, 3], stored('findings_f1').values_at('commit', 'line')
  end

  def test_a_stale_place_doc_is_deleted
    seed_finding('f1', commit: C1)
    @site.touch(KEY, 'place/findings_f1', { 'item' => 'findings/f1', 'from' => OLD, 'commit' => C1, 'line' => 1, 'outdated' => false, 'how' => 'paired' })
    @site.touch(KEY, 'place/findings_gone', { 'item' => 'findings/gone' })
    out = place

    assert_includes out, 'placed 0, outdated 0, unchanged 0, removed 2'
    assert_empty @site.docs(KEY, 'place')
  end

  def test_a_dry_run_deletes_nothing
    @site.touch(KEY, 'place/findings_gone', { 'item' => 'findings/gone' })
    out = place('--dry-run')

    assert_includes out, 'dry run: placed 0, outdated 0, unchanged 0, removed 1'
    assert_equal 1, @site.docs(KEY, 'place').size
  end

  def test_a_missing_key_is_refused
    assert_raises(Refused) { Place.run([], site: @site) }
  end

  def test_a_page_without_data_is_refused
    assert_raises(Refused) { Place.run(['--key', 'acme/shop/9'], site: @site) }
  end

  def replace_dir(dir)
    FileUtils.mkdir_p(File.join(dir, 'build'))
    meta = { 'pr' => { 'number' => 7, 'repo' => 'acme/shop' } }
    File.write(File.join(dir, 'build', 'index.html'), '<html>new</html>')
    File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(data.merge('pr' => meta['pr'])))
    GenerateReviewArtifact::Commands.write_docs(File.join(dir, 'build'), { 'review/meta' => meta })
  end

  def publish(**options)
    Dir.mktmpdir do |dir|
      replace_dir(dir)
      capture_io { GenerateReviewArtifact::Commands.publish(@site, dir, github: nil, replace: true, sync: false, **options) }.first
    end
  end

  def test_publish_replace_places_the_items_on_rewritten_commits_before_the_sync
    seed_finding('f1')
    @site.touch(KEY, 'review/meta', { 'pr' => { 'number' => 7, 'repo' => 'acme/shop' } })
    out = publish

    assert_equal "f1: #{OLD[0, 10]} → #{C2[0, 10]} line 3 (blame)\nplaced 1, outdated 0, unchanged 0\nhttps://pages.fake/r/acme/shop/7/\n", out
    assert_equal [C2, 3], stored('findings_f1').values_at('commit', 'line')
  end

  def test_publish_replace_with_place_off_writes_no_place_docs
    seed_finding('f1')
    @site.touch(KEY, 'review/meta', { 'pr' => { 'number' => 7, 'repo' => 'acme/shop' } })
    publish(place: false)

    assert_empty @site.docs(KEY, 'place')
  end
end
