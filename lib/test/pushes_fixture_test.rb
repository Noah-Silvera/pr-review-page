require 'minitest/autorun'
require 'json'
require_relative '../pushes'

class PushesFixtureTest < Minitest::Test
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/pushes_changes.json', __dir__)))

  def test_every_fixture_case_gets_its_expected_changes
    FIXTURE['cases'].each do |c|
      assert_equal c['expect'], GenerateReviewArtifact::Pushes.changes(c['before'], c['after']), c['name']
    end
  end
end
