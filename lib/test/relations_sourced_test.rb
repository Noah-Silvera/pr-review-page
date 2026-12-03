require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../relations'
require_relative '../state'

class RelationsSourcedTest < Minitest::Test
  Relations = GenerateReviewArtifact::Relations

  HEAD = 'aaaaaaaa11111111'.freeze
  BASE = 'bbbbbbbb22222222'.freeze
  EDGE = { 'from' => { 'path' => 'a.rb', 'line' => 1 }, 'to' => { 'path' => 'b.rb', 'line' => 2 }, 'kind' => 'constant', 'why' => 'B', 'sure' => true, 'count' => 1 }.freeze

  REGEX_PAIR = { 'from' => { 'path' => 'b.rb', 'line' => 2 }, 'to' => { 'path' => 'a.rb', 'line' => 1 }, 'kind' => 'constant', 'why' => 'A', 'sure' => false, 'basis' => 'guess', 'count' => 1 }.freeze

  def data
    { 'pr' => { 'head_sha' => HEAD, 'merge_base' => BASE },
      'head' => { 'sha' => HEAD, 'files' => [{ 'path' => 'a.rb', 'blob' => 'k1' }, { 'path' => 'b.rb', 'blob' => 'k2' }] },
      'blobs' => { 'k1' => "class A\nend\n", 'k2' => "class B\n  A\nend\n" } }
  end

  def cache(over = {})
    { 'version' => 2, 'source' => 'xref', 'head_sha' => HEAD, 'merge_base' => BASE, 'built_at' => 't', 'walk_errors' => 2,
      'plugins' => ['x'], 'unmapped' => [], 'edges' => [EDGE] }.merge(over)
  end

  def test_a_cache_for_this_head_and_merge_base_supplies_the_edges_and_the_source
    edges, source = Relations.sourced(data, cache('edges' => [EDGE, REGEX_PAIR]), nil)

    assert_equal [EDGE, REGEX_PAIR], edges
    assert_equal({ 'source' => 'xref', 'head_sha' => HEAD, 'built_at' => 't', 'plugins' => ['x'], 'walk_errors' => 2 }, source)
  end

  def test_the_outside_files_of_the_cache_are_carried_in_the_source
    _, source = Relations.sourced(data, cache('outside' => { 'c.rb' => 'rel-0123456789abcdef.txt' }), nil)

    assert_equal({ 'c.rb' => 'rel-0123456789abcdef.txt' }, source['outside'])
  end

  def test_the_js_outcome_of_the_cache_is_carried_in_the_source
    _, source = Relations.sourced(data, cache('js' => { 'source' => 'failed', 'reason' => 'x' }), nil)

    assert_equal({ 'source' => 'failed', 'reason' => 'x' }, source['js'])
  end

  def test_the_gems_outcome_of_the_cache_is_carried_in_the_source
    _, source = Relations.sourced(data, cache('gems' => { 'source' => 'failed', 'reason' => 'x' }), nil)

    assert_equal({ 'source' => 'failed', 'reason' => 'x' }, source['gems'])
  end

  def test_the_gap_notes_of_the_cache_are_carried_in_the_source
    note = { 'id' => 'calls-over-cap', 'groups' => ['Calls'], 'ext' => ['.rb'], 'text' => 'x', 'fix' => nil, 'state' => 'planned' }
    _, source = Relations.sourced(data, cache('gaps' => [note]), nil)

    assert_equal [note], source['gaps']
  end

  def test_regex_only_rows_are_merged_as_possible_with_a_regex_basis
    edges, = Relations.sourced(data, cache, nil)

    assert_equal [EDGE['from']['path'], 'b.rb'], edges.map { it['from']['path'] }
    assert_equal EDGE, edges.first
    assert_equal [%w[b.rb a.rb constant], false, 'regex'], [[edges.last['from']['path'], edges.last['to']['path'], edges.last['kind']], edges.last['sure'], edges.last['basis']]
  end

  def test_a_regex_row_for_a_pair_and_kind_the_cache_has_is_dropped
    edges, = Relations.sourced(data, cache('edges' => [REGEX_PAIR.merge('sure' => true)]), nil)

    assert_equal [REGEX_PAIR.merge('sure' => true)], edges
  end

  def test_a_stored_xref_source_for_the_same_head_is_kept_when_there_is_no_cache
    previous = data.merge('relations' => [EDGE], 'relations_source' => { 'source' => 'xref', 'head_sha' => HEAD })
    edges, source = Relations.sourced(data, nil, previous)

    assert_equal [[EDGE], { 'source' => 'xref', 'head_sha' => HEAD }], [edges, source]
  end

  def test_a_stored_xref_source_for_another_head_is_not_kept
    previous = { 'pr' => { 'head_sha' => 'other' }, 'relations' => [EDGE], 'relations_source' => { 'source' => 'xref' } }
    edges, source = Relations.sourced(data, nil, previous)

    assert_equal [[], 'none'], [edges, source['source']]
  end

  def test_a_stored_regex_source_is_not_regenerated
    previous = data.merge('relations' => [], 'relations_source' => { 'source' => 'regex', 'reason' => 'old' })
    edges, source = Relations.sourced(data, nil, previous)

    assert_empty edges
    assert_equal 'review-page relations was not run for this review', source['reason']
  end

  def test_no_cache_gives_no_relations_and_says_relations_was_not_run
    assert_equal [[], { 'source' => 'none', 'reason' => 'review-page relations was not run for this review' }], Relations.sourced(data, nil, nil)
  end

  def test_a_failed_cache_for_this_head_gives_its_reason
    assert_equal [[], { 'source' => 'none', 'reason' => 'timeout' }],
                 Relations.sourced(data, { 'version' => 2, 'source' => 'failed', 'reason' => 'timeout', 'head_sha' => HEAD }, nil)
  end

  def test_a_cache_for_another_head_says_which_heads
    edges, source = Relations.sourced(data, cache('head_sha' => 'cccccccc33333333'), nil)

    assert_empty edges
    assert_equal({ 'source' => 'none', 'reason' => 'relations.json is for cccccccc, the page is at aaaaaaaa' }, source)
  end

  def test_a_cache_for_another_merge_base_is_not_used
    edges, source = Relations.sourced(data, cache('merge_base' => 'zzz'), nil)

    assert_equal [[], 'none', 'relations.json is for aaaaaaaa, the page is at aaaaaaaa'], [edges, source['source'], source['reason']]
  end

  def test_a_version_1_cache_is_not_used
    edges, source = Relations.sourced(data, cache('version' => 1), nil)

    assert_equal [[], 'none', 'relations.json was written by an older review-page: run relations again with --force'], [edges, source['source'], source['reason']]
  end

  def test_read_cache_parses_the_file_and_treats_a_missing_or_broken_file_as_no_cache
    Dir.mktmpdir do |dir|
      state = Struct.new(:dir).new(dir)
      assert_nil Relations.read_cache(state)
      File.write(File.join(dir, 'relations.json'), '{not json')
      assert_nil Relations.read_cache(state)
      File.write(File.join(dir, 'relations.json'), JSON.generate(cache))
      assert_equal HEAD, Relations.read_cache(state)['head_sha']
    end
  end
end
