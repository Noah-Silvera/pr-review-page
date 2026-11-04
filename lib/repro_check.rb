require 'json'
require 'tmpdir'
require_relative 'repro_config'
require_relative 'repro_runner'
require_relative 'repro_store'
require_relative 'repro_vcs'

module GenerateReviewArtifact
  module ReproCheck
    Refused = Commands::Refused

    module_function

    def call(options, start: Dir.pwd)
      %i[spec_path pass_file fail_file].each { |name| raise ReproUsage, "repro check needs --#{name.to_s.tr('_', '-')}" unless options[name] }
      ReproStore.check_spec_path!(options[:spec_path])
      [options[:pass_file], options[:fail_file], options[:patch]].compact.each { |file| raise Refused, "#{file} is not a file" unless File.file?(file) }
      root = RepoConfig.root_of(start) || raise(Refused, "no git or jj checkout found from #{start}")
      repo = options[:repo] || RepoConfig.origin_repo(root) || raise(Refused, 'cannot tell the repository from the checkout; pass --repo owner/name')
      settings = ReproConfig.new(repo, checkout: root, override: override(options[:config])).ready!
      vcs = ReproVcs.locate(repo, start: root)
      Dir.mktmpdir('repro-check') do |tmp|
        before = vcs.fingerprint
        results = runs(vcs, settings, tmp, options)
        after = vcs.fingerprint
        problems = judge(results) + (before == after ? [] : ['the checkout changed while the runs executed'])
        raise Refused, "repro check failed:\n#{problems.join("\n")}" if problems.any?

        puts "repro check: ok #{results.map { |label, run| "#{label}=#{run['status']}" }.join(' ')} at #{results.values.first['commit'][0, 10]}"
      end
    end

    def override(file)
      return {} unless file

      parsed = JSON.parse(File.read(file))
      parsed.is_a?(Hash) ? parsed : raise(Refused, "#{file}: expected a JSON object")
    rescue SystemCallError, JSON::ParserError => e
      raise Refused, "--config #{file}: #{e.message}"
    end

    def runs(vcs, settings, tmp, options)
      sha = vcs.resolve(vcs.head_rev)
      runner = ReproRunner.new(vcs:, settings:, work_parent: File.join(tmp, 'work'))
      run = lambda do |label, file, patch|
        spec_file = File.expand_path(file)
        runner.run(label:, rev: vcs.head_rev, sha:, spec_path: options[:spec_path], spec_file:, patch:, out_dir: tmp)
      end
      patch = options[:patch] && File.expand_path(options[:patch])
      { 'pass' => run.call('pass', options[:pass_file], nil), 'fail' => run.call('fail', options[:fail_file], nil) }
        .merge(patch ? { 'patch' => run.call('patch', options[:pass_file], patch) } : {})
    end

    def judge(results)
      expected = { 'pass' => 'passed', 'fail' => 'failed' }
      results.filter_map do |label, run|
        next if label == 'patch' ? run['status'] != 'error' : run['status'] == expected[label]

        "#{label} run: #{label == 'patch' ? 'errored' : "expected #{expected[label]}, got #{run['status']}"}#{run['reason'] ? " (#{run['reason']})" : ''}\n#{run['tail']}".rstrip
      end
    end
  end
end
