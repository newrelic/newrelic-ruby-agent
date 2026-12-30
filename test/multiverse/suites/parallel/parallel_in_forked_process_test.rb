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

    def test_parallel_does_not_hang_in_a_process_forked_from_a_listening_parent
      NewRelic::Agent::PipeChannelManager.listener.start

      job_pid = Process.fork do
        Parallel.each([1, 2], in_processes: 2) do
          # About 75 KB, more than a pipe can hold (64 KB), so the worker hangs unless something reads its pipe.
          1000.times { |n| NewRelic::Agent.record_metric("Custom/ForkedJob/Metric#{n}", n) }
        end
        exit!(0)
      end

      job = Process.detach(job_pid)
      finished = job.join(20)
      Process.kill('KILL', job_pid) unless finished

      assert finished, 'Parallel hung inside a process forked from a listening parent'
      assert_predicate job.value, :success?, 'The forked job exited with an error'
    end
  end
end
