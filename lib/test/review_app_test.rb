require 'minitest/autorun'
require_relative '../review_app'

class ReviewAppTest < Minitest::Test
  ReviewApp = GenerateReviewArtifact::ReviewApp
  HEAD = 'f25419eb0000000000000000000000000000abcd'.freeze
  OLD = 'dfa646f80000000000000000000000000000abcd'.freeze
  URL = 'https://shop-pr-11466.example.com/'.freeze

  def deployment(commit, state, url, env: 'shop-pr-11466')
    { 'deployment' => { 'environment' => env, 'commitOid' => commit, 'latestStatus' => { 'state' => state, 'environmentUrl' => url } } }
  end

  def github(nodes, head: HEAD)
    data = { 'data' => { 'repository' => { 'pullRequest' => { 'headRefOid' => head, 'timelineItems' => { 'nodes' => nodes } } } } }
    GenerateReviewArtifact::GitHub.new('acme/shop', runner: lambda { |args, input|
      @calls = [args, JSON.parse(input)]
      JSON.generate(data)
    })
  end

  def lookup(nodes, **options) = ReviewApp.lookup(github(nodes), 11466, **options)

  def test_the_successful_deployment_of_the_head_gives_its_url
    result = lookup([deployment(OLD, 'INACTIVE', nil), deployment(HEAD, 'SUCCESS', URL)])

    assert_equal({ 'url' => URL, 'environment' => 'shop-pr-11466', 'sha' => HEAD, 'checked' => true }, result)
  end

  def test_the_query_is_asked_for_the_pull_request_of_the_repository
    lookup([])

    assert_equal %w[api graphql --input -], @calls.first
    assert_equal({ 'owner' => 'acme', 'name' => 'shop', 'number' => 11466 }, @calls.last['variables'])
  end

  def test_a_pull_request_without_deployments_says_so
    result = lookup([{}])

    assert_equal({ 'url' => nil, 'sha' => HEAD, 'checked' => true, 'reason' => 'GitHub records no deployment for this PR' }, result)
  end

  def test_deployments_of_other_commits_name_the_latest_one
    result = lookup([deployment(OLD, 'INACTIVE', nil)])

    assert_equal "no deployment of head #{HEAD[0, 10]}; the latest is shop-pr-11466 at #{OLD[0, 10]} (inactive)", result['reason']
    assert_nil result['url']
    assert_equal true, result['checked']
  end

  def test_a_deployment_of_the_head_that_is_not_a_success_says_its_state
    result = lookup([deployment(HEAD, 'IN_PROGRESS', nil)])

    assert_equal "the deployment of head #{HEAD[0, 10]} to shop-pr-11466 is in_progress", result['reason']
    assert_nil result['url']
  end

  def test_a_successful_deployment_without_a_url_gives_no_url
    result = lookup([deployment(HEAD, 'SUCCESS', '')])

    assert_nil result['url']
    assert_equal "the deployment of head #{HEAD[0, 10]} to shop-pr-11466 is success", result['reason']
  end

  def test_a_deployment_without_a_status_is_unknown
    result = lookup([{ 'deployment' => { 'environment' => 'e', 'commitOid' => HEAD, 'latestStatus' => nil } }])

    assert_equal "the deployment of head #{HEAD[0, 10]} to e is unknown", result['reason']
  end

  def test_the_same_url_deployed_twice_is_one_review_app
    result = lookup([deployment(HEAD, 'SUCCESS', URL), deployment(HEAD, 'SUCCESS', URL)])

    assert_equal URL, result['url']
  end

  def test_several_urls_for_the_head_are_listed_and_none_is_picked
    other = 'https://other-qa-pr-11466.example.com/'
    result = lookup([deployment(HEAD, 'SUCCESS', URL), deployment(HEAD, 'SUCCESS', other, env: 'other')])

    assert_nil result['url']
    assert_equal "several deployments of head #{HEAD[0, 10]}: #{URL}, #{other}", result['reason']
  end

  def test_a_head_given_by_the_caller_overrides_the_pull_requests
    result = lookup([deployment(OLD, 'SUCCESS', URL)], head: OLD)

    assert_equal [URL, OLD], result.values_at('url', 'sha')
  end

  def test_a_github_failure_is_reported_as_unchecked
    failing = GenerateReviewArtifact::GitHub.new('acme/shop', runner: ->(_args, _input) { raise GenerateReviewArtifact::GitHubError, 'gh api graphql: boom' })
    result = ReviewApp.lookup(failing, 11466, head: HEAD)

    assert_equal({ 'url' => nil, 'sha' => HEAD, 'checked' => false, 'reason' => 'could not check GitHub deployments: gh api graphql: boom' }, result)
  end
end
