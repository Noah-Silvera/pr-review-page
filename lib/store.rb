require 'json'
require_relative 'reproduction'

module GenerateReviewArtifact
  class Store
    attr_reader :meta, :findings, :gh, :assess, :gh_reply, :snapshot, :submit, :versions, :repro, :reproductions, :runner_docs, :pushes, :pcommit, :review_data

    def self.load(dir)
      read = ->(collection) { Dir[File.join(dir, collection, '*.json')].sort.to_h { [File.basename(it, '.json'), JSON.parse(File.read(it))] } }
      versions_file = File.join(dir, 'versions.json')
      data_file = File.join(dir, 'review-data.json')
      review = read.('review')
      reproductions = read.('reproduction').values
      new(
        meta: review['meta'] || raise(ArgumentError, "no review/meta.json under #{dir}"),
        submit: review['submit'],
        findings: read.('findings'),
        gh: read.('gh'),
        assess: read.('assess'),
        gh_reply: read.('gh_reply'),
        repro: read.('repro').merge(Reproduction.runner_records(reproductions)),
        reproductions: reproductions.group_by { it['finding'] },
        runner_docs: reproductions.select { it['name'] == Reproduction::RUNNER }.to_h { [it['finding'], it] },
        snapshot: read.('github')['snapshot'],
        pushes: read.('pushes')['log'],
        pcommit: read.('pcommit'),
        review_data: File.exist?(data_file) ? JSON.parse(File.read(data_file)).slice('commits', 'rewritten_commits') : nil,
        versions: File.exist?(versions_file) ? JSON.parse(File.read(versions_file)) : {}
      )
    end

    def initialize(meta:, findings:, gh: {}, assess: {}, gh_reply: {}, snapshot: nil, submit: nil, versions: {}, repro: {}, reproductions: {}, runner_docs: {}, pushes: nil, pcommit: {}, review_data: nil)
      @meta = meta
      @findings = findings
      @gh = gh
      @assess = assess
      @gh_reply = gh_reply
      @snapshot = snapshot
      @submit = submit
      @versions = versions
      @repro = repro
      @reproductions = reproductions
      @runner_docs = runner_docs
      @pushes = pushes
      @pcommit = pcommit
      @review_data = review_data
    end

    def current(key)
      collection, id = key.split('/', 2)
      case collection
      when 'findings' then @findings[id]
      when 'gh' then @gh[id]
      when 'assess' then @assess[id]
      when 'gh_reply' then @gh_reply[id]
      when 'repro' then @repro[id]
      when 'github' then @snapshot
      when 'pushes' then @pushes
      when 'pcommit' then @pcommit[id]
      when 'review' then id == 'meta' ? @meta : @submit
      end
    end
  end
end
