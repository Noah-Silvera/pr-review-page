require 'minitest/autorun'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative '../schema'

class BuildFindingsFileTest < Minitest::Test
  LAUNCHER = File.expand_path('../../bin/review-page', __dir__)
  FINDING = { 'id' => 'f1', 'commit' => 'c1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'file' => 'app.rb', 'line' => 3,
              'subject' => 's', 'explanation' => 'd', 'impact' => 'charges twice', 'behavior_claim' => true }.freeze
  GOOD = { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [{ 'sha' => 'c1', 'verdict' => 'fine' }], 'findings' => [FINDING] }.freeze

  def build(doc)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'findings.json')
      File.write(path, JSON.generate(doc))
      env = { 'HOME' => dir, 'XDG_CONFIG_HOME' => dir, 'XDG_STATE_HOME' => dir, 'XDG_CACHE_HOME' => dir, 'GH_TOKEN' => nil, 'GITHUB_TOKEN' => nil, 'REVIEW_PAGE_UNATTENDED' => '1' }
      _out, err, status = Open3.capture3(env, RbConfig.ruby, LAUNCHER, 'build', '--findings', path, '--out', File.join(dir, 'out'))
      [err.gsub(path, '<file>'), status.exitstatus]
    end
  end

  def test_a_findings_file_without_pr_is_refused_naming_the_field_and_the_file
    err, code = build(GOOD.except('pr'))

    assert_equal 1, code
    assert_match(/<file>: pr is required: \{"repo": "owner\/name", "number": 123\}/, err)
  end

  def test_a_commits_entry_that_is_not_an_object_is_refused_naming_its_index_and_the_file
    err, code = build(GOOD.merge('commits' => [{ 'sha' => 'c1' }, 'c2']))

    assert_equal 1, code
    assert_match(/<file>: commits\[1\] must be an object with a sha, not "c2"/, err)
  end

  def test_a_commits_entry_without_a_sha_is_refused_naming_its_index_and_the_file
    err, code = build(GOOD.merge('commits' => [{ 'commit' => 'c1', 'verdict' => 'fine' }]))

    assert_equal 1, code
    assert_match(/<file>: commits\[0\]\.sha is required/, err)
  end

  def test_commits_that_are_not_a_list_are_refused
    err, code = build(GOOD.merge('commits' => { 'sha' => 'c1' }))

    assert_equal 1, code
    assert_match(/<file>: commits must be a list/, err)
  end

  def test_a_good_file_passes_the_shape_check
    assert_empty GenerateReviewArtifact::Schema.problems(GOOD)
  end
end
