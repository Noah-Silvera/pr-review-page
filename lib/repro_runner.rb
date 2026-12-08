require 'json'
require 'fileutils'
require_relative 'repro_judge'
require_relative 'repro_vcs'

module GenerateReviewArtifact
  class ReproRunner
    Exec = Struct.new(:exit, :timed_out, :error)

    def initialize(vcs:, settings:, work_parent:)
      @vcs = vcs
      @settings = settings
      @work_parent = work_parent
    end

    def run(label:, rev:, sha:, spec_path:, spec_file:, patch:, out_dir:, command: nil)
      files = { 'spec_path' => spec_path, 'spec_file' => spec_file, 'patch' => patch.to_s, 'command' => command,
                'json_out' => File.join(out_dir, "#{label}.json"), 'report' => File.join(out_dir, "#{label}.xml"), 'log' => File.join(out_dir, "#{label}.log") }
      FileUtils.rm_f([files['json_out'], files['report'], files['log']])
      run = @settings.runner == 'auto' ? auto(sha, files) : command(sha, files)
      { 'rev' => rev, 'commit' => sha }.merge(run).tap { it['tail'] = tail(files['log']) }
    end

    private

    def auto(sha, files)
      FileUtils.mkdir_p(@work_parent)
      @vcs.with_checkout(sha, @work_parent) do |dir|
        target = File.join(dir, files['spec_path'])
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(files['spec_file'], target)
        problem = files['patch'].empty? ? nil : apply(dir, files['patch'])
        next error("patch does not apply: #{problem}") if problem

        failed = setup(dir, files, sha)
        next failed if failed

        finish(execute(substitute(files['command'] || @settings.test_command, files, sha), dir, files['log']), files)
      end
    end

    def command(sha, files)
      finish(execute(substitute(@settings.command, files, sha), @vcs.root, files['log']), files, runner_exit: true)
    end

    def setup(dir, files, sha)
      @settings.setup.each do |argv|
        result = execute(substitute(argv, files, sha), dir, files['log'])
        return failure(result, "setup failed: #{argv.first}") if result.error || result.timed_out || result.exit != 0
      end
      nil
    end

    def apply(dir, patch)
      _out, err, status = ReproVcs.capture('git', 'apply', '--whitespace=nowarn', patch, chdir: dir)
      status.success? ? nil : err.lines.first.to_s.strip
    end

    def substitute(argv, files, sha)
      values = { 'rev' => sha, 'spec_file' => files['spec_file'], 'spec_path' => files['spec_path'], 'file' => files['spec_file'], 'path' => files['spec_path'], 'patch' => files['patch'],
                 'json_out' => files['json_out'], 'report' => files['report'], 'repo_dir' => @vcs.root }
      argv.map { |arg| arg.gsub(/\{(\w+)\}/) { values.fetch(Regexp.last_match(1)) { Regexp.last_match(0) } } }
    end

    def execute(argv, dir, log)
      timeout = @settings.timeout
      pid = Process.spawn(*argv, chdir: dir, in: File::NULL, out: [log, 'a'], err: %i[child out], pgroup: true)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        done, status = Process.wait2(pid, Process::WNOHANG)
        return Exec.new(status.exitstatus || 128 + status.termsig, false, nil) if done

        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.02
      end
      begin
        Process.kill('KILL', -pid)
      rescue Errno::ESRCH
        nil
      end
      Process.wait(pid)
      Exec.new(nil, true, nil)
    rescue SystemCallError => e
      Exec.new(nil, false, "could not start #{argv.first}: #{e.message}")
    end

    def finish(result, files, runner_exit: false)
      return failure(result, 'run failed') if result.error || result.timed_out
      return error(['runner could not run', last_line(files['log'])].compact.join(': '), result.exit) if runner_exit && result.exit == 3

      verdict = ReproJudge.classify(@settings.classifier, result.exit, files['json_out'], report: files['report'])
      verdict = verdict.merge('json' => files['json_out']) if @settings.classifier == 'rspec' && !verdict['reason'].to_s.start_with?('rspec JSON')
      verdict.merge('exit' => result.exit)
    end

    def failure(result, prefix)
      return error(result.error) if result.error
      return error("timed out after #{@settings.timeout}s") if result.timed_out

      error("#{prefix} (exit #{result.exit})", result.exit)
    end

    def error(reason, code = nil) = { 'status' => 'error', 'exit' => code, 'examples' => 0, 'failures' => [], 'reason' => reason }

    def last_line(log) = tail(log).lines.map(&:strip).reject(&:empty?).last

    def tail(log) = File.file?(log) ? File.binread(log).force_encoding('UTF-8').scrub.lines.last(20).join : ''
  end
end
