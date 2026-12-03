require 'minitest/autorun'
require 'open3'
require 'json'

class PageRelatedTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  COMMITS = [{ 'sha' => 'a', 'files' => [{ 'path' => 'app/a.rb' }, { 'path' => 'app/b.rb' }] },
             { 'sha' => 'b', 'files' => [{ 'path' => 'app/b.rb' }, { 'path' => 'app/c.rb' }] }].freeze

  def edge(from, to, kind, sure: true, count: 1, from_line: 1, to_line: 2, why: 'w', basis: nil)
    { 'from' => { 'path' => from, 'line' => from_line }, 'to' => { 'path' => to, 'line' => to_line }, 'kind' => kind, 'why' => why, 'sure' => sure, 'count' => count, 'basis' => basis }.compact
  end

  def rows(relations, path, commits = COMMITS)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function relatedRows\(.*?^}$/m] or flunk 'function relatedRows( not found at the start of a line'
    script = "#{function}\nconsole.log(JSON.stringify(relatedRows(#{relations.to_json}, #{path.to_json}, #{commits.to_json})));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def test_an_outgoing_edge_opens_the_target_line_and_an_incoming_one_the_source_line
    out = rows([edge('app/a.rb', 'app/b.rb', 'constant', from_line: 3, to_line: 9, count: 2, why: 'Order')], 'app/a.rb')
    assert_equal [{ 'dir' => 'out', 'kind' => 'constant', 'other' => 'app/b.rb', 'line' => 9, 'label' => 'Uses', 'why' => 'Order', 'fromLine' => 3, 'sure' => true, 'basis' => nil, 'count' => 2, 'commit' => 2, 'inPr' => true }], out
    inc = rows([edge('app/a.rb', 'app/b.rb', 'constant', from_line: 3, to_line: 9)], 'app/b.rb')
    assert_equal ['in', 'app/a.rb', 3, 'Used by', 9, 1], inc.first.values_at('dir', 'other', 'line', 'label', 'fromLine', 'commit')
  end

  def test_every_kind_has_both_labels
    pairs = { 'constant' => %w[Uses Used\ by], 'association' => ['Association', 'Associated from'], 'factory' => ['Builds', 'Built by'], 'method' => ['Calls', 'Called from'],
              'renders' => ['Renders', 'Rendered by'], 'partial' => ['Partial', 'Partial of'], 'template' => %w[Template Component], 'stimulus' => ['Stimulus', 'Stimulus in'],
              'route' => ['Routes to', 'Routed from'], 'i18n' => ['Text', 'Text used by'], 'tests' => ['Tests', 'Tested by'], 'import' => ['Imports', 'Imported by'], 'extends' => ['Extends', 'Extended by'] }
    pairs.each do |kind, (out, inc)|
      assert_equal out, rows([edge('app/a.rb', 'app/b.rb', kind)], 'app/a.rb').first['label'], kind
      assert_equal inc, rows([edge('app/a.rb', 'app/b.rb', kind)], 'app/b.rb').first['label'], kind
    end
  end

  def test_sure_rows_come_first_then_outgoing_then_label_then_path
    relations = [edge('app/a.rb', 'app/z.rb', 'method', sure: false),
                 edge('app/q.rb', 'app/a.rb', 'tests'),
                 edge('app/a.rb', 'app/c.rb', 'method'),
                 edge('app/a.rb', 'app/b.rb', 'method'),
                 edge('app/a.rb', 'app/b.rb', 'constant')]
    out = rows(relations, 'app/a.rb')
    assert_equal [['out', 'Calls', 'app/b.rb', true], ['out', 'Calls', 'app/c.rb', true], ['out', 'Uses', 'app/b.rb', true], ['in', 'Tested by', 'app/q.rb', true], ['out', 'Calls', 'app/z.rb', false]],
                 out.map { [it['dir'], it['label'], it['other'], it['sure']] }
  end

  def test_the_last_commit_holding_the_other_file_wins_and_a_missing_one_is_null
    assert_equal 2, rows([edge('app/a.rb', 'app/b.rb', 'method')], 'app/a.rb').first['commit']
    assert_equal 1, rows([edge('app/b.rb', 'app/a.rb', 'method')], 'app/b.rb').first['commit']
    assert_equal 2, rows([edge('app/a.rb', 'app/c.rb', 'method')], 'app/a.rb').first['commit']
    assert_nil rows([edge('app/a.rb', 'app/elsewhere.rb', 'method')], 'app/a.rb').first['commit']
  end

  def test_a_possible_row_carries_its_basis_and_a_row_outside_the_pr_is_not_in_pr
    out = rows([edge('app/a.rb', 'app/z.rb', 'method', sure: false, basis: 'guess'), edge('app/a.rb', 'app/b.rb', 'method', sure: false, basis: 'runtime'),
                edge('app/a.rb', 'app/c.rb', 'method', basis: 'guess'), edge('app/a.rb', 'app/q.rb', 'method', sure: false)], 'app/a.rb')
    assert_equal [['app/c.rb', true, nil, true], ['app/b.rb', false, 'runtime', true], ['app/q.rb', false, nil, false], ['app/z.rb', false, 'guess', false]],
                 out.map { [it['other'], it['sure'], it['basis'], it['inPr']] }
  end

  def test_missing_relations_and_unrelated_files_give_nothing
    assert_empty rows(nil, 'app/a.rb')
    assert_empty rows([edge('app/x.rb', 'app/y.rb', 'method')], 'app/a.rb')
  end

  def test_a_gem_edge_is_one_outgoing_possible_row_keyed_by_gem_and_never_an_incoming_one
    gem = { 'from' => { 'path' => 'app/a.rb', 'line' => 4 }, 'to' => { 'gem' => 'solidus_core-4.8.1', 'path' => 'app/b.rb', 'line' => 9 }, 'kind' => 'method', 'why' => 'w', 'sure' => false, 'count' => 2, 'basis' => 'gem' }
    out = rows([gem], 'app/a.rb')
    assert_equal [{ 'dir' => 'out', 'kind' => 'method', 'other' => 'app/b.rb', 'line' => 9, 'label' => 'Calls', 'why' => 'w', 'fromLine' => 4, 'sure' => false, 'basis' => 'gem', 'count' => 2, 'commit' => nil,
                    'inPr' => false, 'gem' => 'solidus_core-4.8.1', 'key' => 'gem:solidus_core-4.8.1/app/b.rb' }], out
    assert_empty rows([gem], 'app/b.rb')
  end

  def gap_notes(gaps, path)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function relGapNotes\(.*?^}$/m] or flunk 'function relGapNotes( not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{function}\nconsole.log(JSON.stringify(relGapNotes(#{gaps.to_json}, #{path.to_json})));")
    assert status.success?, err
    JSON.parse(out)
  end

  GAPS = [{ 'id' => 'calls-over-cap', 'groups' => ['Calls', 'Called from'], 'ext' => %w[.rb .erb], 'text' => 'Left out.', 'fix' => 'https://github.com/Shopify/rubydex/pull/959', 'state' => 'planned' },
          { 'id' => 'erb-route-helpers', 'groups' => ['Routes to'], 'ext' => ['.erb'], 'text' => 'No answer.', 'fix' => 'https://github.com/Shopify/ruby-lsp-rails/issues/685', 'state' => 'none found' },
          { 'id' => 'git-gem-targets', 'groups' => ['Calls'], 'ext' => ['.rb'], 'text' => 'Git gems.', 'fix' => nil, 'state' => 'ours to fix' }].freeze

  def test_gap_notes_are_the_ones_for_the_file_extension
    assert_equal %w[calls-over-cap git-gem-targets], gap_notes(GAPS, 'app/models/a.rb').map { it['id'] }
    assert_equal %w[calls-over-cap erb-route-helpers], gap_notes(GAPS, 'app/views/a/_form.html.erb').map { it['id'] }
    assert_empty gap_notes(GAPS, 'app/javascript/a.js')
    assert_empty gap_notes(nil, 'app/models/a.rb')
  end

  def test_a_gap_note_names_its_groups_and_its_fix_as_a_short_reference
    over = gap_notes(GAPS, 'app/models/a.rb').first
    assert_equal({ 'id' => 'calls-over-cap', 'groups' => 'Calls · Called from', 'text' => 'Left out.', 'fix' => { 'url' => 'https://github.com/Shopify/rubydex/pull/959', 'label' => 'rubydex#959' }, 'state' => 'planned' }, over)
    assert_equal 'ruby-lsp-rails#685', gap_notes(GAPS, 'a.erb').last.dig('fix', 'label')
    assert_nil gap_notes(GAPS, 'a.rb').last['fix']
  end

  def test_a_fix_that_is_not_an_https_link_is_not_linked
    assert_nil gap_notes([GAPS.first.merge('fix' => 'javascript:alert(1)')], 'a.rb').first['fix']
  end

  def source_text(rows)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    function = PAGE[/^function relSourceCount\(.*?^}$/m] or flunk 'function relSourceCount( not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{function}\nconsole.log(JSON.stringify(relSourceCount(#{rows.to_json})));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_a_section_counts_its_rows_by_source
    rows = [{ 'source' => 'official' }] * 2 + [{ 'source' => 'interim' }] * 3 + [{}]
    assert_equal '2 from Ruby LSP · 3 from our rules', source_text(rows)
    assert_equal '0 from Ruby LSP · 1 from our rules', source_text([{ 'source' => 'interim' }])
  end

  def test_no_count_is_shown_when_no_row_has_a_source
    assert_nil source_text([{}, {}])
  end

  def test_a_row_carries_the_source_of_its_edge
    out = rows([edge('app/a.rb', 'app/b.rb', 'method').merge('source' => 'official'), edge('app/a.rb', 'app/c.rb', 'method')], 'app/a.rb')
    assert_equal ['official', nil], out.map { it['source'] }
  end
end
