require_relative 'repro_fixture'
require_relative '../findings_merge'

class FindingsMergeTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Merge = GenerateReviewArtifact::FindingsMerge

  def setup = setup_repro

  def teardown = teardown_repro

  def finding(id, file: 'a.rb', line: 3, subject: 'nil deref', **extra)
    { 'id' => id, 'commit' => 'c1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'file' => file, 'line' => line,
      'subject' => subject, 'discussion' => 'it breaks' }.merge(extra.transform_keys(&:to_s))
  end

  def doc(findings, number: 7, commits: [], dropped: [])
    { 'pr' => { 'repo' => 'acme/shop', 'number' => number }, 'commits' => commits, 'findings' => findings, 'dropped' => dropped }
  end

  def write(name, doc)
    path = File.join(@tmp, name)
    File.write(path, JSON.generate(doc))
    path
  end

  def out_file = File.join(@tmp, 'merged.json')

  def merge(*docs)
    files = docs.each_with_index.map { |d, i| write("in#{i}.json", d) }
    printed = capture_io { Merge.run(['--out', out_file, *files]) }.first
    [JSON.parse(File.read(out_file)), printed]
  end

  def test_findings_are_concatenated_in_order_and_renumbered
    merged, printed = merge(doc([finding('x'), finding('y', line: 4)]), doc([finding('x', file: 'b.rb')]))

    assert_equal %w[f1 f2 f3], merged['findings'].map { it['id'] }
    assert_equal [['a.rb', 3], ['a.rb', 4], ['b.rb', 3]], merged['findings'].map { it.values_at('file', 'line') }
    assert_equal "3 findings written to #{out_file} (0 duplicates dropped)\n", printed
  end

  def test_exact_duplicates_keep_the_first
    merged, printed = merge(doc([finding('a', discussion: 'first')]), doc([finding('a', discussion: 'second'), finding('b', subject: 'other')]))

    assert_equal %w[first it\ breaks], merged['findings'].map { it['discussion'] }
    assert_includes printed, '(1 duplicates dropped)'
  end

  def test_same_place_with_another_subject_is_kept
    merged, = merge(doc([finding('a')]), doc([finding('a', subject: 'another problem')]))

    assert_equal 2, merged['findings'].size
  end

  def test_commits_and_dropped_are_unioned
    one = doc([finding('a')], commits: [{ 'sha' => 's1', 'verdict' => 'ok' }], dropped: [{ 'subject' => 'x', 'reason' => 'y' }])
    two = doc([], commits: [{ 'sha' => 's1', 'verdict' => 'ok' }, { 'sha' => 's2', 'verdict' => 'fine' }], dropped: [{ 'subject' => 'x', 'reason' => 'y' }])
    merged, = merge(one, two)

    assert_equal %w[s1 s2], merged['commits'].map { it['sha'] }
    assert_equal 1, merged['dropped'].size
    assert_equal({ 'repo' => 'acme/shop', 'number' => 7 }, merged['pr'])
  end

  def test_one_input_is_renumbered
    merged, = merge(doc([finding('zzz')]))

    assert_equal ['f1'], merged['findings'].map { it['id'] }
  end

  def test_a_pr_mismatch_is_refused
    files = [write('a.json', doc([finding('a')])), write('b.json', doc([finding('b')], number: 8))]

    error = assert_raises(Refused) { Merge.run(['--out', out_file, *files]) }

    assert_match(%r{b.json is for \["acme/shop", 8\], not \["acme/shop", 7\]}, error.message)
    refute File.exist?(out_file)
  end

  def test_schema_problems_are_refused
    files = [write('a.json', doc([finding('a', label: 'bogus')]))]

    assert_match(/findings\[0\]\.label "bogus"/, assert_raises(Refused) { Merge.run(['--out', out_file, *files]) }.message)
  end

  def test_missing_arguments_are_refused
    assert_match(/findings merge --out/, assert_raises(Refused) { Merge.run([]) }.message)
    assert_match(/findings merge --out/, assert_raises(Refused) { Merge.run(['--out', out_file]) }.message)
  end

  def test_unreadable_inputs_are_refused
    File.write(File.join(@tmp, 'bad.json'), '{')

    assert_match(/nope.json/, assert_raises(Refused) { Merge.run(['--out', out_file, File.join(@tmp, 'nope.json')]) }.message)
    assert_raises(Refused) { Merge.run(['--out', out_file, File.join(@tmp, 'bad.json')]) }
  end
end
