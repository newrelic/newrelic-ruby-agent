# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../../test_helper'
require 'new_relic/agent/agent'

class NewRelic::Agent::Agent::RequestBuilderTest < Minitest::Test
  def setup
    @service = default_service
    NewRelic::Agent.reset_config
    @event_harvest_config = NewRelic::Agent.agent.event_harvest_config
    @environment_report = []
    @request_builder = NewRelic::Agent::Connect::RequestBuilder.new( \
      @service,
      NewRelic::Agent.config,
      @event_harvest_config,
      @environment_report
    )
  end

  def test_sanitize_environment_report
    environment_report = ['not empty']
    @service.stubs(:valid_to_marshal?).returns(true)

    assert_equal environment_report, @request_builder.sanitize_environment_report(environment_report)
  end

  def test_sanitize_environment_report_cannot_be_serialized
    @service.stubs(:valid_to_marshal?).returns(false)

    assert_empty(@request_builder.sanitize_environment_report(['not empty']))
  end

  def test_connect_settings
    with_config(:app_name => ['apps']) do
      keys = %w[pid host identifier display_host app_name language agent_version environment settings].map(&:to_sym)

      settings = @request_builder.connect_payload
      keys.each do |k|
        assert_includes(settings.keys, k)
        refute_nil(settings[k], "expected a value for #{k}")
      end
    end
  end

  def test_connect_settings_includes_correct_identifier
    with_config(:app_name => 'b;a;c') do
      NewRelic::Agent::Connect::RequestBuilder.any_instance.stubs(:local_host).returns('lo-calhost')
      @environment_report = {}

      settings = @request_builder.connect_payload

      assert_equal 'ruby:lo-calhost:a,b,c', settings[:identifier]
    end
  end

  def test_connect_settings_includes_labels_from_config
    with_config({:labels => {'Server' => 'East'}}) do
      expected = [{'label_type' => 'Server', 'label_value' => 'East'}]

      assert_equal expected, @request_builder.connect_payload[:labels]
    end
  end

  def test_connect_settings_includes_labels_from_semicolon_separated_config
    with_config(:labels => 'Server:East;Server:West;') do
      expected = [
        {'label_type' => 'Server', 'label_value' => 'West'}
      ]

      assert_equal expected, @request_builder.connect_payload[:labels]
    end
  end

  def test_environment_metadata_empty
    expected = {}

    assert_equal expected, @request_builder.connect_payload[:metadata]
  end

  def test_enviroment_metadata
    key = 'NEW_RELIC_METADATA_ONE'
    value = 'hypogeal flushing'
    expected = {key => value}

    ENV[key] = value

    assert_equal expected, @request_builder.connect_payload[:metadata]
  ensure
    ENV[key] = nil
  end

  def test_connect_payload_metadata_does_not_include_other_new_relic_environment_variables
    env_vars = {
      'NEW_RELIC_METADATA_SERVICE_VERSION' => '1.2.3',
      'NEW_RELIC_LICENSE_KEY' => 'secret-key'
    }

    with_environment(env_vars) do
      metadata = @request_builder.connect_payload[:metadata]

      assert_equal '1.2.3', metadata['NEW_RELIC_METADATA_SERVICE_VERSION']
      refute_includes metadata.keys, 'NEW_RELIC_LICENSE_KEY'
    end
  end

  def test_excluded_config_settings_are_in_fact_excluded
    excluded = NewRelic::Agent::Configuration::DEFAULTS.select { |k, h|
      k if h.fetch(:exclude_from_reported_settings, false)
    }

    refute @request_builder.connect_payload[:settings].keys.detect { |k| excluded.include?(k) },
      "Did not expect the request builder's connect payload to include any excluded config settings"
  end

  def test_connect_settings_nest_the_adaptive_sampling_target
    with_config(:'distributed_tracing.sampler.adaptive_sampling_target' => 25) do
      assert_equal 25, nested_adaptive_sampling_target
    end
  end

  def test_connect_settings_nest_the_validated_adaptive_sampling_target
    with_config(:'distributed_tracing.sampler.adaptive_sampling_target' => 500) do
      assert_equal 10, nested_adaptive_sampling_target
    end
  end

  private

  def nested_adaptive_sampling_target
    @request_builder.connect_payload[:settings]['distributed_tracing']['sampler']['adaptive_sampling_target']
  end
end
