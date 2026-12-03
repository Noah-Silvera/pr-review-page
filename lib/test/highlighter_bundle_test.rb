require 'minitest/autorun'
require 'open3'
require 'json'

class HighlighterBundleTest < Minitest::Test
  BUNDLE = File.expand_path('../page/lazy/shiki.js', __dir__)

  RUBY = <<~CODE.chomp
    class Greeter
      def greet(name)
        puts "hello #{name}" if name != :nobody
        42
      end
    end
  CODE

  ERB_SAMPLE = <<~CODE.chomp
    <ul class="items">
      <% items.each do |item| %>

        <li><%= link_to item.name, item_path(item) %></li>
      <% end %>
    </ul>
  CODE

  YAML_SAMPLE = <<~CODE.chomp
    # settings
    server:
      port: 3000

      hosts: [a, b]
    name: "demo"
  CODE

  def tokens(text, lang)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = "globalThis.window = globalThis; require(#{JSON.generate(BUNDLE)});" \
             "console.log(JSON.stringify(window.ReviewShiki.tokens(#{JSON.generate(text)}, #{JSON.generate(lang)})));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def assert_round_trip(text, lang)
    lines = tokens(text, lang)
    expected = text.split("\n", -1)
    assert_equal expected.length, lines.length
    expected.each_with_index do |line, i|
      assert_equal line, lines[i].map(&:first).join, "line #{i + 1} did not round trip"
    end
  end

  def test_a_ruby_method_gets_more_than_one_distinct_light_colour
    colours = tokens(RUBY, 'ruby').flatten(1).map { |run| run[1] }.uniq
    assert_operator colours.length, :>, 1
  end

  def test_a_ruby_method_gets_more_than_one_distinct_dark_colour
    colours = tokens(RUBY, 'ruby').flatten(1).map { |run| run[2] }.uniq
    assert_operator colours.length, :>, 1
  end

  def test_ruby_runs_join_back_to_the_input_line_by_line
    assert_round_trip("#{RUBY}\n\nputs 1", 'ruby')
  end

  def test_erb_runs_join_back_to_the_input_line_by_line
    assert_round_trip(ERB_SAMPLE, 'erb')
  end

  def test_yaml_runs_join_back_to_the_input_line_by_line
    assert_round_trip(YAML_SAMPLE, 'yaml')
  end

  def test_an_unknown_language_returns_null
    assert_nil tokens('IDENTIFICATION DIVISION.', 'cobol')
  end
end
