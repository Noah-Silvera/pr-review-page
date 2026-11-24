require 'minitest/autorun'
require 'open3'
require 'json'

class PageSubjectLineTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    %w[plainLine subjectLine].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end.join("\n")
  end

  def subject_line(finding)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(subjectLine(#{JSON.generate(finding)})));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_a_github_finding_whose_subject_is_an_html_comment_reads_as_its_first_body_line
    finding = { 'source' => 'github', 'subject' => '<!-- coderabbit-ai-generated:v1 -->',
                'body' => "<!-- coderabbit-ai-generated:v1 -->\n**Guard the nil uid before the lookup**\n\nMore detail." }
    assert_equal 'Guard the nil uid before the lookup', subject_line(finding)
  end

  def test_a_github_finding_with_a_plain_subject_keeps_it
    finding = { 'source' => 'github', 'subject' => 'Use find_by here', 'body' => 'Something else' }
    assert_equal 'Use find_by here', subject_line(finding)
  end

  def test_emphasis_underscores_go_but_underscores_inside_names_stay
    finding = { 'source' => 'github', 'subject' => '<!-- x -->', 'body' => '_Potential issue_ in `find_by_uid`' }
    assert_equal 'Potential issue in find_by_uid', subject_line(finding)
  end

  def test_heading_hashes_go_but_hashes_inside_names_stay
    finding = { 'source' => 'github', 'subject' => '<!-- x -->', 'body' => "## `States#scope` rejects #12's params" }
    assert_equal "States#scope rejects #12's params", subject_line(finding)
  end

  def test_a_claude_finding_keeps_its_subject_as_written
    finding = { 'source' => 'claude', 'subject' => 'The `quote` call does not escape', 'body' => 'Body' }
    assert_equal 'The `quote` call does not escape', subject_line(finding)
  end
end
