# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../test_helper'

module NewRelic
  module Agent
    class AdaptiveSamplerResolutionTest < Minitest::Test
      ROOT = :'distributed_tracing.sampler.root.adaptive.sampling_target'
      SAMPLED = :'distributed_tracing.sampler.remote_parent_sampled.adaptive.sampling_target'
      NOT_SAMPLED = :'distributed_tracing.sampler.remote_parent_not_sampled.adaptive.sampling_target'
      GLOBAL = :'distributed_tracing.sampler.adaptive_sampling_target'

      def setup
        nr_freeze_process_time
        @original = samplers
        @original_callbacks = config_callbacks.transform_values(&:dup)
      end

      def teardown
        config_callbacks.clear
        @original_callbacks.each { |key, procs| config_callbacks[key] = procs }
        agent = NewRelic::Agent.instance
        agent.instance_variable_set(:@adaptive_sampler, @original[0])
        agent.instance_variable_set(:@adaptive_sampler_remote_parent_sampled, @original[1])
        agent.instance_variable_set(:@adaptive_sampler_remote_parent_not_sampled, @original[2])
      end

      def config_callbacks
        NewRelic::Agent.config.instance_variable_get(:@callbacks)
      end

      def samplers
        agent = NewRelic::Agent.instance
        [agent.adaptive_sampler, agent.adaptive_sampler_remote_parent_sampled, agent.adaptive_sampler_remote_parent_not_sampled]
      end

      def rebuild(config = {})
        with_config(config) do
          NewRelic::Agent.instance.send(:init_adaptive_samplers)
          yield(samplers)
        end
      end

      def target(sampler)
        sampler.stats[:target]
      end

      def test_sections_without_overrides_share_one_sampler
        rebuild do |root, sampled, not_sampled|
          assert_same root, sampled
          assert_same root, not_sampled
          assert_equal 10, target(root)
        end
      end

      def test_shared_sampler_uses_the_global_target
        rebuild(GLOBAL => 25) do |root, _sampled, _not_sampled|
          assert_equal 25, target(root)
        end
      end

      def test_section_override_gets_its_own_sampler
        rebuild(SAMPLED => 20) do |root, sampled, not_sampled|
          refute_same root, sampled
          assert_same root, not_sampled
          assert_equal 20, target(sampled)
          assert_equal 10, target(root)
        end
      end

      def test_section_override_takes_precedence_over_the_global_target
        rebuild(GLOBAL => 30, ROOT => 5) do |root, sampled, not_sampled|
          assert_equal 5, target(root)
          assert_equal 30, target(sampled)
          assert_same sampled, not_sampled
        end
      end

      def test_all_overrides_yield_distinct_samplers
        rebuild(ROOT => 1, SAMPLED => 2, NOT_SAMPLED => 3) do |root, sampled, not_sampled|
          assert_equal [1, 2, 3], [root, sampled, not_sampled].map { |s| target(s) }
          assert_equal 3, [root, sampled, not_sampled].uniq.size
        end
      end

      def test_override_counts_are_independent
        rebuild(ROOT => 2) do |root, sampled, not_sampled|
          10.times { root.sampled? }
          10.times { sampled.sampled? }

          assert_equal 2, root.stats[:sampled_count]
          assert_equal 10, sampled.stats[:sampled_count]
          assert_equal 10, not_sampled.stats[:sampled_count]
        end
      end

      def test_sections_sharing_a_sampler_share_a_count
        rebuild(GLOBAL => 4) do |root, sampled, not_sampled|
          10.times { root.sampled? }
          10.times { sampled.sampled? }
          10.times { not_sampled.sampled? }

          assert_equal 4, root.stats[:sampled_count]
          assert_equal 30, root.stats[:seen]
        end
      end

      def test_shared_sampler_follows_the_server_sampling_target
        rebuild do |root, _sampled, _not_sampled|
          with_server_source(sampling_target: 33) do
            assert_equal 33, target(root)
          end
        end
      end

      def test_logs_which_sampler_each_section_uses
        messages = []
        NewRelic::Agent.logger.stubs(:debug).with { |msg = nil, *| messages << msg }

        rebuild(SAMPLED => 20) {}

        assert_includes messages, 'Adaptive sampler for root: shared, target 10'
        assert_includes messages, 'Adaptive sampler for remote_parent_sampled: remote_parent_sampled, target 20'
        assert_includes messages, 'Adaptive sampler for remote_parent_not_sampled: shared, target 10'
      end

      def test_override_sampler_ignores_the_server_sampling_target
        rebuild(ROOT => 5) do |root, sampled, _not_sampled|
          with_server_source(sampling_target: 33) do
            assert_equal 5, target(root)
            assert_equal 33, target(sampled)
          end
        end
      end
    end
  end
end
