require 'minitest/autorun'
require 'json'
require_relative '../lifecycle'

class LifecycleTest < Minitest::Test
  Lifecycle = GenerateReviewArtifact::Lifecycle
  RULE = JSON.parse(File.read(File.join(__dir__, 'fixtures', 'lifecycle.json')))

  def test_every_case_in_the_fixture
    RULE['cases'].each do |item|
      args = { finding: item['finding'], gh: item['gh'], check: item['check'], viewer: RULE['viewer'], my_replies: item['my_replies'] || [] }
      assert_equal item['expect'], Lifecycle.state(**args), item['name']
      assert_equal item['expect'] == 'done', Lifecycle.done?(**args.slice(:finding, :gh, :viewer)), item['name']
    end
  end
end
