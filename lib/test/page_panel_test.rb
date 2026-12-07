require 'minitest/autorun'
require 'open3'
require 'json'

class PagePanelTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  REF = 'https://github.com/acme/shop/blob/abc1234/app/x.rb#L10-L12'.freeze

  def extract
    functions = %w[refFor codeWindow symbolAt refWhere linesAsk].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    functions.join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    state = { data: { refs: { REF => { path: 'app/x.rb', sha: 'abc1234', blob: 'abc1234:app/x.rb', start: 10, end: 12 } } } }
    out, err, status = Open3.capture3('node', '-e', "const S = #{JSON.generate(state)};\n#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_a_stored_link_finds_its_ref_and_any_other_link_finds_none
    assert_equal 'app/x.rb', node("refFor(#{REF.to_json}).path")
    assert_nil node("refFor('https://github.com/acme/shop/blob/abc1234/app/y.rb#L1')")
    assert_nil node('refFor(null)')
  end

  def test_the_window_shows_twelve_lines_either_side_with_the_cited_lines_marked
    text = (1..30).map { "line #{it}" }.join("\n")
    rows = node("codeWindow(#{text.to_json}, 10, 12, 12)")
    assert_equal (1..24).to_a, rows.map { it['n'] }
    assert_equal [10, 11, 12], rows.select { it['mark'] }.map { it['n'] }
    assert_equal 'line 24', rows.last['text']
  end

  def test_the_whole_file_and_a_link_without_lines_show_every_line
    text = (1..30).map { "line #{it}" }.join("\n")
    assert_equal 30, node("codeWindow(#{text.to_json}, 10, 12, Infinity).length")
    assert_equal [30, 0], node("((r) => [r.length, r.filter((x) => x.mark).length])(codeWindow(#{text.to_json}, null, null, 12))")
  end

  def test_the_panel_is_a_tablist_of_four_tabs_with_its_fold_button_outside
    assert PAGE.include?("tabBtn('diff', 'diff', 'Diff'), tabBtn('code', 'code', 'Code'), tabBtn('repro', 'repro', 'Repro'), tabBtn('ask', 'ask', 'Ask Claude'))"), "tabBtn('diff', 'diff', 'Diff'), tabBtn('code', 'code', 'Code'), tabBtn('repro', 'repro', 'Repro'), tabBtn('ask', 'ask', 'Ask Claude'))"
    assert PAGE.include?("role: 'tabpanel'"), "role: 'tabpanel'"
    assert PAGE.include?("tabindex: tab === key ? '0' : '-1'"), "tabindex: tab === key ? '0' : '-1'"
    assert PAGE.include?("['ArrowLeft', 'ArrowRight', 'Home', 'End']"), "['ArrowLeft', 'ArrowRight', 'Home', 'End']"
  end

  def test_the_repro_tab_gives_the_include_spec_box_the_only_f_repro_id
    assert_equal 1, PAGE.scan("id: 'f-repro'").size
  end

  def test_code_links_open_the_code_tab_through_one_delegated_handler
    assert PAGE.include?(".plain a[href*=\"/blob/\"]"), ".plain a[href*=\"/blob/\"]"
    assert PAGE.include?("showCode(a.getAttribute('href'))"), "showCode(a.getAttribute('href'))"
  end

  RUBY = <<~RUBY.freeze
    module Shop
      class ContentService
        LIMIT = 3

        def cached_document(id)
          result = build(id)

          result.document
        end

        def self.clear
          cache.clear
        end
      end
    end
  RUBY

  def test_the_symbol_is_the_method_and_its_class_around_the_line
    assert_equal 'ContentService#cached_document', node("symbolAt(#{RUBY.to_json}, 6)")
    assert_equal 'ContentService#cached_document', node("symbolAt(#{RUBY.to_json}, 7)")
    assert_equal 'ContentService#cached_document', node("symbolAt(#{RUBY.to_json}, 5)")
    assert_equal 'ContentService.clear', node("symbolAt(#{RUBY.to_json}, 12)")
    assert_equal 'ContentService', node("symbolAt(#{RUBY.to_json}, 3)")
    assert_equal 'ContentService', node("symbolAt(#{RUBY.to_json}, 2)")
    assert_equal 'Shop', node("symbolAt(#{RUBY.to_json}, 1)")
  end

  def test_a_javascript_function_names_itself_and_plain_text_has_no_symbol
    js = "import x from 'y';\n\nexport function render(a) {\n  return a;\n}\nconst pick = (b) => {\n  return b;\n};\n"
    assert_equal 'render', node("symbolAt(#{js.to_json}, 4)")
    assert_equal 'pick', node("symbolAt(#{js.to_json}, 7)")
    assert_nil node("symbolAt(#{js.to_json}, 1)")
    assert_nil node("symbolAt('just\\ntext', 2)")
  end

  def test_the_code_says_where_it_was_read
    shas = %w[aaaaaaaaaa1111 bbbbbbbbbb2222 cccccccccc3333]
    assert_equal 'at PR head', node("refWhere('cccccccccc', 'cccccccccc3333', #{shas.to_json})")
    assert_equal 'at commit 2', node("refWhere('bbbbbbbbbb2222', 'cccccccccc3333', #{shas.to_json})")
    assert_equal 'at 1234567890', node("refWhere('1234567890abc', 'cccccccccc3333', #{shas.to_json})")
  end

  def test_asking_about_the_lines_names_the_file_lines_and_commit
    assert_equal 'About app/x.rb:10–12 at abc1234: ', node("linesAsk({ path: 'app/x.rb', sha: 'abc1234', start: 10, end: 12 })")
    assert_equal 'About app/x.rb:10 at abc1234: ', node("linesAsk({ path: 'app/x.rb', sha: 'abc1234', start: 10, end: 10 })")
    assert_equal 'About app/x.rb at abc1234: ', node("linesAsk({ path: 'app/x.rb', sha: 'abc1234', start: null, end: null })")
  end

  def test_the_code_tab_header_and_ask_button_are_wired
    view = PAGE[/^function codeView\(.*?^}$/m]
    assert_includes view, 'symbolAt(text, ref.start)'
    assert_includes view, "refWhere(ref.sha, pr().head_sha, (S.data.commits || []).map((c) => c.sha))"
    assert_includes view, "'Ask about these lines'"
    assert_includes PAGE, 'codeView(codeRefOf(routeOf(location.hash).params.code), f)'
  end
end
