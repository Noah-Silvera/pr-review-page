require 'minitest/autorun'
require 'open3'
require 'json'
require_relative '../schema'

class PageWrittenRuleTest < Minitest::Test
  Schema = GenerateReviewArtifact::Schema
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  CASES = [
    nil, '', "  \n\t ", 'a', "  x \n",
    "<!-- repro:start f-1 -->\nspec\n<!-- repro:end f-1 -->",
    "<!-- fix:start f-1 -->\n```suggestion\nx\n```\n<!-- fix:end f-1 -->",
    "<!-- repro:start f-1 -->\nspec\n<!-- repro:end f-1 -->\n\n<!-- fix:start f-1 -->\nx\n<!-- fix:end f-1 -->\n",
    "Looks wrong.\n\n<!-- fix:start f-1 -->\nx\n<!-- fix:end f-1 -->",
    "<!-- fix:start f-1 -->\nx\n<!-- fix:end f-2 -->",
    "<!-- repro:start f-1 -->\nx\n<!-- fix:end f-1 -->",
    "<!-- repro:start f-1 -->\nx",
    "<!-- repro:start F_1 -->\nx\n<!-- repro:end F_1 -->",
    "<!-- repro:start f-1 -->a<!-- repro:end f-1 --> b <!-- repro:start f-2 -->c<!-- repro:end f-2 -->",
    " ",
    "　"
  ].freeze

  def test_the_page_carries_the_written_rule_and_both_marker_kinds
    assert_includes PAGE, 'function written('
    Schema::MARKER_BLOCKS.each do |kind|
      assert_includes PAGE, "<!-- #{kind}:start "
      assert_includes PAGE, "<!-- #{kind}:end "
    end
  end

  def test_the_page_names_the_comment_it_is_waiting_for
    assert_includes PAGE, 'Needs your comment'
    assert_includes PAGE, 'Write the comment first'
  end

  def test_the_page_names_the_reply_it_is_waiting_for
    assert_includes PAGE, 'Your reply'
    assert_includes PAGE, 'Write the reply first'
    assert_includes PAGE, 'Write the reply from the verdict and evidence above'
  end

  def test_the_page_rule_gives_the_same_answers_as_the_ruby_rule
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    source = PAGE[/^function written\(.*?^}$/m]
    refute_nil source, 'function written( not found at the start of a line'
    cases = CASES.map { |c| c.nil? ? 'undefined' : JSON.generate(c) }.join(', ')
    script = "#{source}\nconsole.log(JSON.stringify([#{cases}].map((c) => written(c))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    assert_equal CASES.map { |c| Schema.written?(c) }, JSON.parse(out)
  end
end
