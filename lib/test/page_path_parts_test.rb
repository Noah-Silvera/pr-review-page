require 'minitest/autorun'
require 'open3'
require 'json'

class PagePathPartsTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def parts(path, line = nil)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    fn = PAGE[/^function pathParts\(.*?^}$/m] or flunk 'function pathParts( not found at the start of a line'
    out, err, status = Open3.capture3('node', '-e', "#{fn}\nconsole.log(JSON.stringify(pathParts(#{JSON.generate(path)}, #{JSON.generate(line)})));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_a_root_file_has_no_folder
    assert_equal({ 'name' => 'Gemfile', 'head' => '', 'tail' => '' }, parts('Gemfile'))
  end

  def test_a_one_segment_folder_is_all_tail
    assert_equal({ 'name' => 'app.rb', 'head' => '', 'tail' => 'app/' }, parts('app/app.rb'))
  end

  def test_a_deep_folder_keeps_its_last_segment_as_the_tail
    assert_equal({ 'name' => 'step_component.html.erb', 'head' => 'app/components/layouts/checkouts/', 'tail' => 'step_component/' },
                 parts('app/components/layouts/checkouts/step_component/step_component.html.erb'))
  end

  def test_a_line_goes_after_the_name
    assert_equal 'product_extension.rb:13', parts('app/extensions/models/spree/product_extension.rb', 13)['name']
  end

  def test_a_removed_range_goes_after_the_name_as_given
    assert_equal 'order.rb:12–14 (removed)', parts('app/models/order.rb', '12–14 (removed)')['name']
  end

  def test_a_generated_file_path_splits_like_any_other
    assert_equal({ 'name' => 'schema.rb', 'head' => 'db/', 'tail' => 'sub/' }, parts('db/sub/schema.rb'))
    assert_equal({ 'name' => 'yarn.lock', 'head' => '', 'tail' => '' }, parts('yarn.lock'))
  end
end
