# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

if NewRelic::LanguageSupport.can_fork?

  class ParallelInForkedProcessTest < Minitest::Test
    include MultiverseHelpers

    setup_and_teardown_agent

    def after_teardown
      NewRelic::Agent::PipeChannelManager.listener.stop
      super
    end

    def test_parallel_workers_report_to_a_process_forked_from_a_listening_parent
      NewRelic::Agent::PipeChannelManager.listener.start

      job_pid = Process.fork do
        Parallel.each([1, 2], in_processes: 2) do
          NewRelic::Agent.record_metric('Custom/ForkedJob/Metric', 1)
        end

        assert_metrics_recorded('Custom/ForkedJob/Metric' => {call_count: 2})
        exit!(0)
      end

      job = Process.detach(job_pid)
      finished = job.join(20)
      Process.kill('KILL', job_pid) unless finished

      assert finished, 'Parallel hung inside a process forked from a listening parent'
      assert_predicate job.value, :success?, 'A check inside the forked job failed (see its output above)'
    end
  end
end
