require 'minitest/autorun'
require 'open3'
require 'json'

class PageRelationTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  COMMITS = [{ 'sha' => 'a', 'files' => [{ 'path' => 'app/a.rb' }, { 'path' => 'app/b.rb' }] },
             { 'sha' => 'b', 'files' => [{ 'path' => 'app/b.rb' }, { 'path' => 'app/c.rb' }] }].freeze

  def edge(from, to, kind, sure: true, count: 1, from_line: 1, to_line: 2, why: 'w', gem: nil)
    { 'from' => { 'path' => from, 'line' => from_line }, 'to' => { 'path' => to, 'line' => to_line, 'gem' => gem }.compact, 'kind' => kind, 'why' => why, 'sure' => sure, 'count' => count }
  end

  def boxes(relations, path)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    functions = %w[relatedRows relBoxes relationEnds].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }
    script = "#{functions.join("\n")}\nconst boxes = relBoxes(relatedRows(#{relations.to_json}, #{path.to_json}, #{COMMITS.to_json}), #{path.to_json});\n" \
             "console.log(JSON.stringify(boxes.map((b) => ({ path: b.path, row: b.row, ends: relationEnds(b, #{path.to_json}) }))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def ends_for(relations, path, other)
    boxes(relations, path).find { it['path'] == other }['ends']
  end

  def test_an_outgoing_relation_points_right_with_the_lines_of_each_end
    ends = ends_for([edge('app/a.rb', 'app/b.rb', 'constant', from_line: 3, to_line: 9)], 'app/a.rb', 'app/b.rb')
    assert_equal({ 'left' => { 'path' => 'app/a.rb', 'line' => 3 }, 'right' => { 'path' => 'app/b.rb', 'line' => 9, 'inPr' => true }, 'arrow' => '→', 'words' => 'uses' }, ends)
  end

  def test_an_incoming_relation_points_left_and_the_file_under_review_keeps_the_left_pane
    ends = ends_for([edge('app/a.rb', 'app/b.rb', 'constant', from_line: 3, to_line: 9)], 'app/b.rb', 'app/a.rb')
    assert_equal({ 'path' => 'app/b.rb', 'line' => 9 }, ends['left'])
    assert_equal({ 'path' => 'app/a.rb', 'line' => 3, 'inPr' => true }, ends['right'])
    assert_equal '←', ends['arrow']
  end

  def test_a_file_related_both_ways_gets_a_double_arrow_and_joined_words
    rels = [edge('app/a.rb', 'app/b.rb', 'constant'), edge('app/b.rb', 'app/a.rb', 'tests')]
    ends = ends_for(rels, 'app/a.rb', 'app/b.rb')
    assert_equal '↔', ends['arrow']
    assert_equal 'uses · tests', ends['words']
  end

  def test_the_first_row_that_is_as_sure_as_the_box_is_the_one_whose_lines_are_shown
    rels = [edge('app/a.rb', 'app/b.rb', 'constant', sure: false, from_line: 1, to_line: 1),
            edge('app/a.rb', 'app/b.rb', 'method', from_line: 5, to_line: 6)]
    box = boxes(rels, 'app/a.rb').first
    assert_equal 'method', box['row']['kind']
    assert_equal [5, 6], [box['ends']['left']['line'], box['ends']['right']['line']]
    assert_equal 'calls', box['ends']['words']
  end

  def test_missing_lines_stay_null
    rels = [{ 'from' => { 'path' => 'app/a.rb' }, 'to' => { 'path' => 'app/b.rb' }, 'kind' => 'constant', 'why' => 'w', 'sure' => true, 'count' => 1 }]
    ends = ends_for(rels, 'app/a.rb', 'app/b.rb')
    assert_nil ends['left']['line']
    assert_nil ends['right']['line']
  end

  def test_a_gem_row_is_boxed_by_its_key_and_is_not_in_the_pr
    rels = [edge('app/a.rb', 'lib/x.rb', 'constant', sure: false, gem: 'foo-1.2')]
    box = boxes(rels, 'app/a.rb').first
    assert_equal 'gem:foo-1.2/lib/x.rb', box['path']
    assert_equal 'gem:foo-1.2/lib/x.rb', box['ends']['right']['path']
    assert_equal false, box['ends']['right']['inPr']
    assert_equal 'possible · uses', box['ends']['words']
  end

  def test_boxes_come_sure_first_then_in_the_pr_then_by_count_then_by_path
    rels = [edge('app/a.rb', 'app/z.rb', 'constant', sure: false),
            edge('app/a.rb', 'app/c.rb', 'constant'),
            edge('app/a.rb', 'app/b.rb', 'constant', count: 3),
            edge('app/a.rb', 'lib/out.rb', 'constant', count: 9)]
    assert_equal %w[app/b.rb app/c.rb lib/out.rb app/z.rb], boxes(rels, 'app/a.rb').map { it['path'] }
  end
end
