require 'minitest/autorun'
require_relative '../xref_relations'

class XrefRelationsTest < Minitest::Test
  Fold = GenerateReviewArtifact::XrefRelations

  def edge(from, to, kind: 'call', via: 'index', line: 1, col: 0, to_line: 5)
    { 'from' => { 'path' => from, 'line' => line, 'col' => col, 'end_col' => col + 3, 'symbol' => 's' },
      'to' => { 'path' => to, 'line' => to_line }, 'via' => via, 'kind' => kind }
  end

  def fold(edges, changed: ['a.rb'], files: {}) = Fold.fold(edges, changed:, read: ->(path) { files[path] })

  def test_a_guess_only_group_is_possible_with_a_guess_basis
    result = fold([edge('a.rb', 'b.rb', via: 'guess')])

    assert_equal [false, 'guess', 1], result['edges'].first.values_at('sure', 'basis', 'count')
    assert_empty result['unmapped']
  end

  def test_an_official_answer_is_verified_and_an_official_guess_is_possible
    result = fold([edge('a.rb', 'b.rb', via: 'lsp').merge('source' => 'official'), edge('a.rb', 'c.rb', via: 'guess').merge('source' => 'official')])

    assert_equal [[true, nil, 'official'], [false, 'guess', 'official']], result['edges'].map { it.values_at('sure', 'basis', 'source') }
  end

  def test_guesses_from_measured_rules_are_verified
    result = fold([edge('a.rb', 'b.rb', via: 'guess/receiver'), edge('a.rb', 'c.rb', via: 'guess/unique'), edge('a.rb', 'd.rb', via: 'guess/other')])

    assert_equal [[true, nil], [true, nil], [false, 'guess']], result['edges'].map { it.values_at('sure', 'basis') }
  end

  def test_a_runtime_site_makes_the_basis_runtime
    result = fold([edge('a.rb', 'b.rb', via: 'guess', line: 1), edge('a.rb', 'b.rb', via: 'runtime', line: 2)])

    assert_equal [false, 'runtime', 2], result['edges'].first.values_at('sure', 'basis', 'count')
  end

  def test_a_runtime_only_group_is_possible
    assert_equal [false, 'runtime'], fold([edge('a.rb', 'b.rb', via: 'runtime')])['edges'].first.values_at('sure', 'basis')
  end

  def test_a_group_with_a_verified_site_is_sure_and_shows_only_verified_sites
    result = fold([edge('a.rb', 'b.rb', via: 'guess', line: 1), edge('a.rb', 'b.rb', via: 'convention', line: 4, to_line: 8), edge('a.rb', 'b.rb', via: 'index', line: 6)],
                  files: { 'a.rb' => "guessed


conv

idx
" })
    row = result['edges'].first

    assert_equal [true, 4, 8, 'conv', 2], [row['sure'], row['from']['line'], row['to']['line'], row['why'], row['count']]
    refute row.key?('basis')
  end

  def test_an_edge_without_via_is_verified
    refute fold([edge('a.rb', 'b.rb', via: nil)])['edges'].first.key?('basis')
  end

  def test_kinds_map_to_page_kinds
    map = {
      'call' => 'method', 'ruby.super' => 'method', 'ruby.send' => 'method', 'ruby.alias' => 'method', 'rails.callback' => 'method',
      'rails.mailer_call' => 'method', 'rails.job' => 'method', 'ruby.const' => 'constant', 'vc.preview' => 'constant',
      'rails.factory' => 'factory', 'rails.factory_model' => 'factory', 'rails.described_class' => 'tests',
      'rails.association' => 'association', 'rails.render_partial' => 'partial', 'rails.action_view' => 'renders',
      'rails.render_view' => 'renders', 'rails.mailer_view' => 'renders', 'rails.layout' => 'renders', 'vc.template' => 'template',
      'stimulus.controller' => 'stimulus', 'stimulus.target' => 'stimulus', 'rails.route_helper' => 'route',
      'rails.route_action' => 'route', 'rails.i18n' => 'i18n', 'rails.config_key' => 'config'
    }
    map.each do |kind, mapped|
      result = fold([edge('a.rb', 'b.rb', kind:)])

      assert_equal [mapped], result['edges'].map { it['kind'] }, kind
    end
  end

  def test_unmapped_kinds_are_dropped_and_counted
    result = fold([edge('a.rb', 'b.rb', kind: 'weird'), edge('a.rb', 'c.rb', kind: 'weird'), edge('a.rb', 'd.rb', kind: 'odd')])

    assert_empty result['edges']
    assert_equal({ 'weird' => 2, 'odd' => 1 }, result['unmapped'])
  end

  def test_same_file_edges_are_dropped
    assert_empty fold([edge('a.rb', 'a.rb')])['edges']
  end

  def test_an_edge_stays_when_either_end_is_changed
    result = fold([edge('a.rb', 'x.rb'), edge('y.rb', 'a.rb'), edge('y.rb', 'x.rb')])

    assert_equal [%w[a.rb x.rb], %w[y.rb a.rb]], result['edges'].map { [it['from']['path'], it['to']['path']] }
  end

  def test_sites_group_by_from_to_and_kind_with_the_earliest_site_shown
    result = fold([edge('a.rb', 'b.rb', line: 9, to_line: 1), edge('a.rb', 'b.rb', line: 3, col: 8, to_line: 2),
                   edge('a.rb', 'b.rb', line: 3, col: 2, to_line: 3), edge('a.rb', 'b.rb', kind: 'ruby.const', line: 1)])

    assert_equal 2, result['edges'].size
    method = result['edges'].find { it['kind'] == 'method' }
    assert_equal({ 'from' => { 'path' => 'a.rb', 'line' => 3 }, 'to' => { 'path' => 'b.rb', 'line' => 3 }, 'kind' => 'method', 'why' => '', 'sure' => true, 'count' => 3 }, method)
    assert_equal 1, result['edges'].find { it['kind'] == 'constant' }['count']
  end

  def test_why_is_the_stripped_from_line
    result = fold([edge('a.rb', 'b.rb', line: 2)], files: { 'a.rb' => "one\n   call_it(1)  \nthree\n" })

    assert_equal 'call_it(1)', result['edges'].first['why']
  end

  def test_why_is_cut_at_120_characters
    result = fold([edge('a.rb', 'b.rb')], files: { 'a.rb' => "#{'x' * 130}\n" })

    assert_equal "#{'x' * 120}…", result['edges'].first['why']
  end

  def test_why_is_empty_for_a_missing_file_or_line
    result = fold([edge('a.rb', 'b.rb'), edge('a.rb', 'c.rb', line: 40)], files: { 'a.rb' => "only\n" })

    assert_equal ['only', ''], result['edges'].map { it['why'] }
    assert_equal [''], fold([edge('a.rb', 'b.rb')])['edges'].map { it['why'] }
  end

  def test_each_file_is_read_once
    reads = Hash.new(0)
    Fold.fold([edge('a.rb', 'b.rb'), edge('a.rb', 'c.rb'), edge('a.rb', 'd.rb')], changed: ['a.rb'], read: ->(path) { reads[path] += 1; nil })

    assert_equal({ 'a.rb' => 1 }, reads)
  end

  def test_edges_are_sorted_by_from_to_and_kind
    result = fold([edge('b.rb', 'a.rb'), edge('a.rb', 'z.rb'), edge('a.rb', 'c.rb', kind: 'ruby.const'), edge('a.rb', 'c.rb')], changed: %w[a.rb b.rb])

    assert_equal [['a.rb', 'c.rb', 'constant'], ['a.rb', 'c.rb', 'method'], ['a.rb', 'z.rb', 'method'], ['b.rb', 'a.rb', 'method']],
                 result['edges'].map { [it['from']['path'], it['to']['path'], it['kind']] }
  end

  def test_js_kinds_fold_to_import_method_and_extends
    result = fold([edge('a.rb', 'b.js', kind: 'js.import'), edge('a.rb', 'c.js', kind: 'js.call', via: 'guess/js-unique'), edge('a.rb', 'd.js', kind: 'js.extends')])

    assert_equal [['b.js', 'import', true, nil], ['c.js', 'method', false, 'guess'], ['d.js', 'extends', true, nil]],
                 result['edges'].map { [it['to']['path'], it['kind'], it['sure'], it['basis']] }
    assert_empty result['unmapped']
  end

  def gem_edge(from, gem, to, via: 'index', line: 1)
    edge(from, to, via:, line:).merge('to' => { 'gem' => gem, 'path' => to, 'line' => 7 })
  end

  def test_a_gem_edge_from_a_pr_file_is_a_possible_gem_row_whatever_its_via
    row = fold([gem_edge('a.rb', 'solidus_core-4.8.1', 'lib/x.rb')], files: { 'a.rb' => "call_it\n" })['edges'].first

    assert_equal({ 'from' => { 'path' => 'a.rb', 'line' => 1 }, 'to' => { 'gem' => 'solidus_core-4.8.1', 'path' => 'lib/x.rb', 'line' => 7 },
                   'kind' => 'method', 'why' => 'call_it', 'sure' => false, 'count' => 1, 'basis' => 'gem' }, row)
  end

  def test_a_gem_edge_from_a_file_outside_the_pr_is_dropped
    assert_empty fold([gem_edge('x.rb', 'solidus_core-4.8.1', 'a.rb')])['edges']
  end

  def test_a_gem_row_never_merges_with_a_project_row_of_the_same_path
    result = fold([edge('a.rb', 'lib/x.rb'), gem_edge('a.rb', 'solidus_core-4.8.1', 'lib/x.rb', line: 2), gem_edge('a.rb', 'solidus_core-4.8.1', 'lib/x.rb', line: 3)])

    assert_equal [[nil, true, 1], ['solidus_core-4.8.1', false, 2]], result['edges'].map { [it['to']['gem'], it['sure'], it['count']] }
  end
end
