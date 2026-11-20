require_relative 'github'

module GenerateReviewArtifact
  module ReviewApp
    QUERY = 'query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { headRefOid timelineItems(itemTypes: [DEPLOYED_EVENT], last: 100) { nodes { ... on DeployedEvent { deployment { environment commitOid latestStatus { state environmentUrl } } } } } } } }'.freeze

    module_function

    def lookup(github, number, head: nil)
      pull = github.graphql(QUERY, owner: github.owner, name: github.name, number:).dig('repository', 'pullRequest')
      sha = head || pull['headRefOid']
      deployments = pull['timelineItems']['nodes'].filter_map { it['deployment'] }
      return unfound(sha, 'GitHub records no deployment for this PR') if deployments.empty?

      at_head = deployments.select { it['commitOid'] == sha }
      if at_head.empty?
        latest = deployments.last
        return unfound(sha, "no deployment of head #{sha[0, 10]}; the latest is #{latest['environment']} at #{latest['commitOid'].to_s[0, 10]} (#{state(latest)})")
      end

      live = at_head.select { state(it) == 'success' && !it.dig('latestStatus', 'environmentUrl').to_s.empty? }
      return unfound(sha, "the deployment of head #{sha[0, 10]} to #{at_head.last['environment']} is #{state(at_head.last)}") if live.empty?

      urls = live.map { it.dig('latestStatus', 'environmentUrl') }.uniq
      return unfound(sha, "several deployments of head #{sha[0, 10]}: #{urls.join(', ')}") if urls.size > 1

      { 'url' => urls.first, 'environment' => live.last['environment'], 'sha' => sha, 'checked' => true }
    rescue GitHubError => e
      { 'url' => nil, 'sha' => head, 'checked' => false, 'reason' => "could not check GitHub deployments: #{e.message}" }
    end

    def state(deployment) = (deployment.dig('latestStatus', 'state') || 'unknown').downcase

    def unfound(sha, reason) = { 'url' => nil, 'sha' => sha, 'checked' => true, 'reason' => reason }
  end
end
