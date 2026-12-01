# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../../test_helper'
require 'new_relic/agent/configuration/default_source'
require 'new_relic/agent/configuration/sampler_config_validator'

module NewRelic::Agent::Configuration
  class SamplerConfigValidatorTest < Minitest::Test
    def setup
      NewRelic::Agent.config.reset_to_defaults
      SamplerConfigValidator.reset_warnings!
    end

    def teardown
      NewRelic::Agent.config.reset_to_defaults
      SamplerConfigValidator.reset_warnings!
    end

    def test_validate_sampling_ratio_accepts_valid_floats_in_range
      assert_in_delta(0.5, SamplerConfigValidator.validate_sampling_ratio(0.5))
      assert_in_delta(0.0, SamplerConfigValidator.validate_sampling_ratio(0.0))
      assert_in_delta(1.0, SamplerConfigValidator.validate_sampling_ratio(1.0))
      assert_in_delta(0.123456, SamplerConfigValidator.validate_sampling_ratio(0.123456))
    end

    def test_validate_sampling_ratio_returns_nil_for_nil_input
      assert_nil SamplerConfigValidator.validate_sampling_ratio(nil)
    end

    def test_validate_sampling_ratio_returns_nil_for_non_float
      assert_nil SamplerConfigValidator.validate_sampling_ratio(0.5.to_s)
      assert_nil SamplerConfigValidator.validate_sampling_ratio(1)
      assert_nil SamplerConfigValidator.validate_sampling_ratio('invalid')
    end

    def test_validate_sampling_ratio_returns_nil_for_out_of_range
      assert_nil SamplerConfigValidator.validate_sampling_ratio(-0.1)
      assert_nil SamplerConfigValidator.validate_sampling_ratio(1.1)
      assert_nil SamplerConfigValidator.validate_sampling_ratio(100.0)
    end

    def test_root_strategy_with_valid_ratio_returns_trace_id_ratio_based
      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => 0.5) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'trace_id_ratio_based', result
      end
    end

    def test_remote_parent_sampled_strategy_with_valid_ratio_returns_trace_id_ratio_based
      with_config(:'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio' => 0.75) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.remote_parent_sampled',
          :'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'trace_id_ratio_based', result
      end
    end

    def test_root_strategy_falls_back_to_adaptive_default_when_ratio_is_nil
      NewRelic::Agent.logger.stubs(:warn)

      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', result
      end
    end

    def test_root_strategy_falls_back_to_adaptive_default_when_ratio_is_out_of_range
      NewRelic::Agent.logger.stubs(:warn)

      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => 1.5) do
        ratio = NewRelic::Agent.config[:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio']

        assert_nil ratio, 'Out of range ratio should be transformed to nil'

        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', result
      end
    end

    def test_remote_parent_sampled_strategy_falls_back_to_adaptive_default_when_ratio_is_invalid
      NewRelic::Agent.logger.stubs(:warn)

      with_config(
        :'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio' => -0.5
      ) do
        ratio = NewRelic::Agent.config[:'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio']

        assert_nil ratio, 'Invalid ratio should be transformed to nil'

        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.remote_parent_sampled',
          :'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', result
      end
    end

    def test_remote_parent_not_sampled_strategy_falls_back_to_default_when_ratio_is_invalid
      NewRelic::Agent.logger.stubs(:warn)

      with_config(:'distributed_tracing.sampler.remote_parent_not_sampled.trace_id_ratio_based.ratio' => nil) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.remote_parent_not_sampled',
          :'distributed_tracing.sampler.remote_parent_not_sampled.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', result
      end
    end

    def test_other_strategy_values_pass_through_unchanged
      transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
        :'distributed_tracing.sampler.root',
        :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
      )

      assert_equal 'adaptive', transform.call('adaptive')
      assert_equal 'always_on', transform.call('always_on')
      assert_equal 'always_off', transform.call('always_off')
    end

    def test_warning_logged_when_ratio_is_invalid
      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/Invalid or missing ratio/)).once

      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )
        result = transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', result
      end
    end

    def test_warning_logged_only_once_per_strategy
      SamplerConfigValidator.reset_warnings!

      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/Invalid or missing ratio/)).once

      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )

        # Simulate multiple config sources
        3.times do
          result = transform.call('trace_id_ratio_based')

          assert_equal 'adaptive', result
        end
      end
    end

    def test_different_strategies_log_separate_warnings
      SamplerConfigValidator.reset_warnings!

      # Expect two separate warnings, one for each strategy
      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/Invalid or missing ratio.*root/)).once
      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/Invalid or missing ratio.*remote_parent_sampled/)).once

      with_config(
        :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil,
        :'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio' => nil
      ) do
        root_transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )
        root_result = root_transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', root_result

        remote_transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.remote_parent_sampled',
          :'distributed_tracing.sampler.remote_parent_sampled.trace_id_ratio_based.ratio'
        )
        remote_result = remote_transform.call('trace_id_ratio_based')

        assert_equal 'adaptive', remote_result
      end
    end

    def test_reset_warnings_clears_state
      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil) do
        transform = SamplerConfigValidator.validate_sampler_strategy_with_ratio(
          :'distributed_tracing.sampler.root',
          :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio'
        )

        NewRelic::Agent.logger.expects(:warn).once
        transform.call('trace_id_ratio_based')

        SamplerConfigValidator.reset_warnings!

        NewRelic::Agent.logger.expects(:warn).once
        transform.call('trace_id_ratio_based')
      end
    end

    def test_config_system_applies_ratio_validation_transform
      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => 1.5) do
        ratio = NewRelic::Agent.config[:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio']

        assert_nil ratio, 'Expected transform to convert an invalid ratio to nil'
      end
    end

    def test_config_system_preserves_valid_ratios
      with_config(:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => 0.7) do
        ratio = NewRelic::Agent.config[:'distributed_tracing.sampler.root.trace_id_ratio_based.ratio']

        assert_in_delta(0.7, ratio)
      end
    end

    def test_config_system_applies_strategy_fallback_when_accessed
      NewRelic::Agent.logger.stubs(:warn)

      with_config(
        :'distributed_tracing.sampler.root' => 'trace_id_ratio_based',
        :'distributed_tracing.sampler.root.trace_id_ratio_based.ratio' => nil
      ) do
        strategy = NewRelic::Agent.config[:'distributed_tracing.sampler.root']

        assert_equal 'adaptive', strategy, "Expected sampler strategy to be 'adaptive' when ratio is invalid"
      end
    end

    SAMPLING_TARGET_KEYS = [
      :'distributed_tracing.sampler.adaptive_sampling_target',
      :'distributed_tracing.sampler.root.adaptive.sampling_target',
      :'distributed_tracing.sampler.remote_parent_sampled.adaptive.sampling_target',
      :'distributed_tracing.sampler.remote_parent_not_sampled.adaptive.sampling_target'
    ].freeze

    VALID_SAMPLING_TARGETS = [1, 60, 120].freeze
    INVALID_SAMPLING_TARGETS = [0, 121, -5].freeze

    def test_sampling_target_defaults
      assert_equal 10, NewRelic::Agent.config[:'distributed_tracing.sampler.adaptive_sampling_target']
      SAMPLING_TARGET_KEYS.drop(1).each { |key| assert_nil NewRelic::Agent.config[key], key }
    end

    def test_sampling_target_accepts_values_in_range
      SAMPLING_TARGET_KEYS.each do |key|
        VALID_SAMPLING_TARGETS.each do |value|
          with_config(key => value) { assert_equal value, NewRelic::Agent.config[key], key }
        end
      end
    end

    def test_global_sampling_target_falls_back_to_default_when_out_of_range
      key = SAMPLING_TARGET_KEYS.first
      INVALID_SAMPLING_TARGETS.each do |value|
        with_config(key => value) { assert_equal 10, NewRelic::Agent.config[key] }
      end
    end

    def test_section_sampling_target_falls_back_to_nil_when_out_of_range
      SAMPLING_TARGET_KEYS.drop(1).each do |key|
        INVALID_SAMPLING_TARGETS.each do |value|
          with_config(key => value) { assert_nil NewRelic::Agent.config[key], "#{key} => #{value}" }
        end
      end
    end

    def test_validate_sampling_target_returns_nil_for_nil
      assert_nil SamplerConfigValidator.validate_sampling_target(:key, 10).call(nil)
    end

    def test_validate_sampling_target_rejects_non_integers
      transform = SamplerConfigValidator.validate_sampling_target(:key, 10)

      assert_equal 10, transform.call(5.5)
      assert_equal 10, transform.call('5')
    end

    def test_validate_sampling_target_warns_once_per_key
      transform = SamplerConfigValidator.validate_sampling_target(:warn_key, nil)
      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/warn_key/)).once

      3.times { transform.call(500) }
    end

    def test_section_sampling_target_warning_names_the_global_fallback
      key = :'distributed_tracing.sampler.root.adaptive.sampling_target'
      NewRelic::Agent.logger.expects(:warn).with(regexp_matches(/Using `distributed_tracing.sampler.adaptive_sampling_target` instead/))

      NewRelic::Agent::Configuration::DEFAULTS[key][:transform].call(500)
    end

    def test_sampling_target_keys_are_not_allowed_from_server
      SAMPLING_TARGET_KEYS.each do |key|
        refute NewRelic::Agent::Configuration::DEFAULTS[key][:allowed_from_server], key
      end
    end

    def test_sampling_target_defaults_to_the_global_adaptive_sampling_target
      with_config(:'distributed_tracing.sampler.adaptive_sampling_target' => 42) do
        assert_equal 42, NewRelic::Agent.config[:sampling_target]
      end
    end
  end
end
