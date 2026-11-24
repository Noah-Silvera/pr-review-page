require 'minitest/autorun'
require 'json'
require_relative '../placement'

module PlacementFixture
  OLD = 'ee' * 20
  C1 = 'c1' * 20
  C2 = 'c2' * 20

  def data(commits: [commit(C1, 'Add target', 'c1-a', "@@ -0,0 +1,2 @@\n+one\n+two"), commit(C2, 'Move', 'head-a', "@@ -1,2 +1,3 @@\n one\n two\n+target")], old_title: 'Add target')
    {
      'head' => { 'sha' => commits.last['sha'], 'files' => [{ 'path' => 'a.rb', 'blob' => 'head-a' }] },
      'commits' => commits,
      'rewritten_commits' => [commit(OLD, old_title, 'old-a', "@@ -0,0 +1,3 @@\n+x\n+two\n+target")],
      'blobs' => { 'c1-a' => "one\ntwo\n", 'head-a' => "one\ntwo\ntarget\n", 'old-a' => "x\ntwo\ntarget\n" }
    }
  end

  def commit(sha, title, blob, patch) = { 'sha' => sha, 'title' => title, 'files' => [{ 'path' => 'a.rb', 'blob' => blob, 'patch' => patch }] }

  def finding(id, **fields)
    { 'collection' => 'findings', 'id' => id, 'version' => 1, 'data' => { 'commit' => OLD, 'file' => 'a.rb', 'line' => 3, 'line_text' => 'target', 'decision' => 'open' }.merge(fields.transform_keys(&:to_s)) }
  end

  def thread(id, status: 'held', **anchor)
    { 'collection' => 'threads', 'id' => id, 'version' => 1, 'data' => { 'status' => status, 'anchor' => { 'kind' => 'line', 'commit' => OLD, 'path' => 'a.rb', 'start' => 2, 'end' => 2 }.merge(anchor.transform_keys(&:to_s)) } }
  end
end
