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
      'subject' => subject, 'explanation' => 'it breaks', 'impact' => 'checkout 500s', 'behavior_claim' => true }.merge(extra.transform_keys(&:to_s))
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

  def test_a_file_written_with_discussion_is_read_as_explanation
    old = finding('a').except('explanation').merge('discussion' => 'it breaks', 'merged_from' => [{ 'subject' => 's', 'discussion' => 'd' }])
    merged, = merge(doc([old], dropped: [{ 'subject' => 's', 'reason' => 'r', 'discussion' => 'dd' }]))

    assert_equal 'it breaks', merged['findings'][0]['explanation']
    assert_equal [{ 'subject' => 's', 'explanation' => 'd' }], merged['findings'][0]['merged_from']
    assert_equal 'dd', merged['dropped'][0]['explanation']
    refute_includes merged['findings'][0], 'discussion'
  end

  def reproduction(name, *shots) = { 'name' => name, 'title' => name, 'verdict' => 'reproduced', 'runs' => [{ 'label' => 'head', 'result' => 'fail', 'screenshots' => shots }] }

  def test_duplicates_keep_every_reproduction_with_screenshots_from_their_own_folder
    merged, = merge(doc([finding('a', reproductions: [reproduction('spec', 'one.png')])]), doc([finding('a', reproductions: [reproduction('spec', 'shots/two.png')])]))

    reproductions = merged['findings'][0]['reproductions']
    assert_equal %w[spec spec-2], reproductions.map { it['name'] }
    assert_equal [File.join(@tmp, 'one.png'), File.join(@tmp, 'shots/two.png')], reproductions.map { it['runs'][0]['screenshots'][0] }
  end

  def test_exact_duplicates_keep_the_first
    merged, printed = merge(doc([finding('a', explanation: 'first')]), doc([finding('a', explanation: 'second'), finding('b', subject: 'other')]))

    assert_equal %w[first it\ breaks], merged['findings'].map { it['explanation'] }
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
  def sourced(*pairs, candidates: nil)
    args = ['--out', out_file]
    pairs.each_with_index { |(skill, d), i| args.push('--source', "#{skill}=#{write("s#{i}.json", d)}") }
    args.push('--candidates', candidates) if candidates
    yield args if block_given?
    capture_io { Merge.run(args) }
    JSON.parse(File.read(out_file))
  end

  def test_source_stamps_found_by
    merged = sourced(['code-review', doc([finding('a')])], ['security', doc([finding('b', line: 40, found_by: ['x'])])])

    assert_equal [['code-review'], %w[x security]], merged['findings'].map { it['found_by'] }
  end

  def test_sourced_and_bare_files_mix
    bare = write('bare.json', doc([finding('b', line: 40)]))
    capture_io { Merge.run(['--out', out_file, bare, '--source', "cr=#{write('s.json', doc([finding('a')]))}"]) }
    merged = JSON.parse(File.read(out_file))

    assert_equal [nil, ['cr']], merged['findings'].map { it['found_by'] }
  end

  def test_duplicate_unions_found_by_into_the_kept_finding
    merged = sourced(['one', doc([finding('a')])], ['two', doc([finding('a')])])

    assert_equal 1, merged['findings'].size
    assert_equal %w[one two], merged['findings'][0]['found_by']
  end

  def test_source_without_a_file_is_refused
    assert_raises(Refused) { Merge.run(['--out', out_file, '--source', 'oops']) }
  end

  def candidates_for(*sources)
    path = File.join(@tmp, 'cand.json')
    sourced(*sources, candidates: path)
    JSON.parse(File.read(path))
  end

  def test_candidates_inside_the_window
    assert_equal [%w[f1 f2]], candidates_for(['a', doc([finding('x', line: 10)])], ['b', doc([finding('y', line: 13, subject: 'other')])])
  end

  def test_candidates_outside_the_window
    assert_equal [], candidates_for(['a', doc([finding('x', line: 10)])], ['b', doc([finding('y', line: 14, subject: 'other')])])
  end

  def test_candidates_need_two_skills
    assert_equal [], candidates_for(['a', doc([finding('x', line: 10), finding('y', line: 11, subject: 'other')])])
  end

  def test_candidates_need_the_same_commit
    assert_equal [], candidates_for(['a', doc([finding('x')])], ['b', doc([finding('y', commit: 'c2', subject: 'other')])])
  end

  def test_candidates_chain_transitively
    chain = candidates_for(['a', doc([finding('x', line: 10), finding('z', line: 16, subject: 'z')])], ['b', doc([finding('y', line: 13, subject: 'y')])])

    assert_equal [%w[f1 f3 f2]], chain
  end

  def test_candidates_ignore_findings_without_found_by
    path = File.join(@tmp, 'cand.json')
    capture_io { Merge.run(['--out', out_file, '--candidates', path, write('bare.json', doc([finding('x'), finding('y', subject: 'other')]))]) }

    assert_equal [], JSON.parse(File.read(path))
  end
end
