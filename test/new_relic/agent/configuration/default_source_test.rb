# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../../test_helper'
require 'new_relic/agent/configuration/default_source'

module NewRelic::Agent::Configuration
  class DefaultSourceTest < Minitest::Test
    def setup
      @default_source = DefaultSource.new
      @defaults = ::NewRelic::Agent::Configuration::DEFAULTS
      NewRelic::Agent.config.send(:new_cache)
    end

    def test_default_values_have_a_public_setting
      @defaults.each do |config_setting, config_value|
        refute_nil config_value[:public], "Config setting: #{config_setting}"
      end
    end

    def test_tls_instrumentation_is_off_by_default
      refute @defaults[:'tls_instrumentation.enabled'][:default]
      refute NewRelic::Agent.config[:'tls_instrumentation.enabled']
    end

    def test_tls_instrumentation_is_public_and_not_server_configurable
      setting = @defaults[:'tls_instrumentation.enabled']

      assert setting[:public]
      refute setting[:allowed_from_server]
    end

    def test_tls_hook_style_defaults_to_auto
      assert_equal 'auto', @defaults[:'instrumentation.tls'][:default]
    end

    def test_default_values_have_types
      @defaults.each do |config_setting, config_value|
        refute_nil config_value[:type], "Config setting: #{config_setting}"
      end
    end

    def test_default_values_have_descriptions
      @defaults.each do |config_setting, config_value|
        refute_nil config_value[:description]
        assert config_value[:description].length > 0, "Config setting: #{config_setting}"
      end
    end

    def test_declared_types_match_default_values
      NewRelic::Control.instance.local_env.stubs(:discovered_dispatcher).returns(:unicorn)

      @default_source.keys.each do |key|
        config_value = fetch_config_value(key)
        actual_type = get_config_value_class(config_value)
        expected_type = @defaults[key][:type]

        if @defaults[key][:allow_nil]
          assertion = (NilClass === config_value) || (expected_type === config_value)

          assert assertion, "Default value for #{key} should be NilClass or #{expected_type}, is #{actual_type}."
        else
          assertion = expected_type === config_value

          assert assertion, "Default value for #{key} should be #{expected_type}, is #{actual_type}."
        end
      end
    end

    def test_allowlists_include_their_own_default_value
      @defaults.each do |key, config_value|
        next unless config_value[:allowlist]

        assert_includes config_value[:allowlist], fetch_config_value(key),
          "Expected the default value for #{key} to be on its own allowlist"
      end
    end

    def test_default_values_maps_keys_to_their_default_values
      default_values = @default_source.default_values

      @defaults.each do |key, value|
        if value[:default].nil?
          assert_nil default_values[key]
        else
          assert_equal value[:default], default_values[key]
        end
      end
    end

    def test_config_search_paths_include_application_root
      NewRelic::Control.instance.stubs(:root).returns('app_root')
      paths = DefaultSource.config_search_paths.call

      assert paths.any? { |p| p.include?('app_root') }
    end

    def fetch_config_value(key)
      accessor = key.to_sym
      config = @default_source

      if config.has_key?(accessor)
        if config[accessor].respond_to?(:call)
          value = config[accessor]

          while value.respond_to?(:call)
            value = config.instance_eval(&value)
          end

          return value
        else
          return config[accessor]
        end
      end
      nil
    end

    def test_transform_for_returns_something_callable
      transform = DefaultSource.transform_for(:'rules.ignore_url_regexes')

      assert_respond_to transform, :call
    end

    def test_transform_for_returns_nil_for_settings_that_do_not_have_a_transform
      assert_nil DefaultSource.transform_for(:ca_bundle_path)
    end

    def test_rules_ignore_converts_comma_delimited_string_to_array
      with_config(:'rules.ignore_url_regexes' => 'Foo,Bar,Baz') do
        assert_equal [/Foo/, /Bar/, /Baz/], NewRelic::Agent.config[:'rules.ignore_url_regexes']
      end
    end

    def test_config_search_paths_with_home
      with_environment('HOME' => '/home') do
        paths = DefaultSource.config_search_paths.call()

        assert_includes paths, '/home/.newrelic/newrelic.yml'
        assert_includes paths, '/home/newrelic.yml'
      end
    end

    def test_config_search_path_in_warbler
      with_environment('GEM_HOME' => '/some/path.jar!') do
        assert_includes DefaultSource.config_search_paths.call(), '/some/path.jar!/path/config/newrelic.yml'
      end
    end

    def test_config_search_path_without_gem_home
      with_environment('GEM_HOME' => nil) do
        paths = DefaultSource.config_search_paths.call()

        refute paths.any? { |p| p.include?('.jar!') }
      end
    end

    def test_agent_attribute_settings_convert_comma_delimited_strings_into_an_arrays
      types = %w[transaction_tracer. transaction_events. error_collector. browser_monitoring.]
      types << ''

      types.each do |type|
        key = "#{type}attributes.exclude".to_sym

        with_config(key => 'foo,bar,baz') do
          expected = %w[foo bar baz]
          result = NewRelic::Agent.config[key]

          message = "Expected #{key} to convert comma delimited string into array.\nExpected: #{expected.inspect}, Result: #{result.inspect}\n"

          assert_equal(expected, result, message)
        end

        key = "#{type}attributes.include".to_sym

        with_config(key => 'foo,bar,baz') do
          assert_equal %w[foo bar baz], NewRelic::Agent.config[key]
        end
      end
    end

    def test_agent_attributes_settings_with_yaml_array
      types = %w[transaction_tracer. transaction_events. error_collector. browser_monitoring.]
      types << ''

      types.each do |type|
        key = "#{type}attributes.exclude".to_sym

        with_config(key => %w[foo bar baz]) do
          expected = %w[foo bar baz]
          result = NewRelic::Agent.config[key]

          message = "Expected #{key} not to modify settings from YAML array.\nExpected: #{expected.inspect}, Result: #{result.inspect}\n"

          assert_equal expected, result, message
        end

        key = "#{type}attributes.include".to_sym

        with_config(key => 'foo,bar,baz') do
          assert_equal %w[foo bar baz], NewRelic::Agent.config[key]
        end
      end
    end

    def test_convert_to_constant_list_does_not_mutate_its_input
      input = %w[ArgumentError KeyError]
      DefaultSource.convert_to_constant_list(input)

      assert_equal %w[ArgumentError KeyError], input
    end

    def test_convert_to_constant_list_passes_through_modules
      assert_equal [ArgumentError, KeyError], DefaultSource.convert_to_constant_list([ArgumentError, 'KeyError'])
    end

    def test_all_settings_specify_whether_they_are_allowed_from_server
      unspecified_keys = []
      bad_value_keys = []

      @defaults.each do |key, spec|
        if !spec.has_key?(:allowed_from_server)
          unspecified_keys << key
        end

        booleans = [true, false]

        if !booleans.include?(spec[:allowed_from_server])
          bad_value_keys << key
        end
      end

      assert_empty unspecified_keys, "The following keys did not specify a value for :allowed_from_server: #{unspecified_keys.join(', ')}"
      assert_empty bad_value_keys, "The following keys had incorrect :allowed_from_server values (only true or false are allowed): #{bad_value_keys.join(', ')}"
    end

    def test_host_correct_when_license_key_matches_identifier
      with_config(license_key: 'eu01xx65c637a29c3982469a3fe8d1982d002c4b') do
        assert_equal 'collector.eu01.nr-data.net', DefaultSource.host.call
      end
      with_config(license_key: 'gov01x69c637a29c3982469a3fe8d1982d002c4c') do
        assert_equal 'collector.gov01.nr-data.net', DefaultSource.host.call
      end
    end

    def test_host_correct_with_license_key_not_matching_identifer
      with_config(license_key: '08a2ad66c637a29c3982469a3fe8d1982d002c4a') do
        assert_equal 'collector.newrelic.com', DefaultSource.host.call
      end
    end

    # Tests self.instrumentation_value_from_boolean
    def test_instrumentation_logger_matches_application_logging_enabled
      with_config(:'application_logging.enabled' => true) do
        assert_equal 'auto', NewRelic::Agent.config['instrumentation.logger']
      end
    end

    def test_instrumentation_logger_matches_application_logging_disabled
      with_config(:'application_logging.enabled' => false) do
        assert_equal 'disabled', NewRelic::Agent.config['instrumentation.logger']
      end
    end

    def test_allowlist_permits_valid_values
      valid_value = 'info'
      key = :'application_logging.forwarding.log_level'

      with_config(key => valid_value) do
        assert_equal valid_value, NewRelic::Agent.config[key]
      end
    end

    def test_allowlist_blocks_invalid_values_and_uses_a_default
      key = :'application_logging.forwarding.log_level'
      default = ::NewRelic::Agent::Configuration::DefaultSource.default_for(key)

      with_config(key => 'bogus') do
        assert_equal default, NewRelic::Agent.config[key]
      end
    end

    def test_allowlisted_values_can_be_any_case
      @defaults.each do |key, config_value|
        next unless config_value[:allowlist]

        config_value[:allowlist].each do |value|
          next unless value.is_a?(String) || value.is_a?(Symbol)

          value_swapcased = value.to_s.swapcase
          standard = with_config(key => value) { NewRelic::Agent.config[key] }

          with_config(key => value_swapcased) do
            assert_equal standard, NewRelic::Agent.config[key], "Expected #{key} to treat '#{value_swapcased}' like '#{value}'"
          end
        end
      end
    end

    def test_a_value_that_is_not_on_an_allowlist_resolves_to_the_default
      @defaults.each do |key, config_value|
        next unless config_value[:allowlist]

        default = with_config(key => fetch_config_value(key)) { NewRelic::Agent.config[key] }

        with_config(key => 'not_allowed') do
          assert_equal default, NewRelic::Agent.config[key], "Expected #{key} to reject a value that is not on its allowlist"
        end
      end
    end

    def test_automatic_custom_instrumentation_method_list_supports_an_array
      key = :automatic_custom_instrumentation_method_list
      list = %w[Beano::Roger#dodge Beano::Gnasher.gnash]
      NewRelic::Agent.stub :add_tracers_once_methods_are_defined, nil do
        with_config(key => list) do
          assert_equal list, NewRelic::Agent.config[key],
            "Expected '#{key}' to be configured with the unmodified original list"
        end
      end
    end

    def test_automatic_custom_instrumentation_method_list_supports_a_comma_delmited_string
      key = :automatic_custom_instrumentation_method_list
      list = %w[Beano::Roger#dodge Beano::Gnasher.gnash]
      NewRelic::Agent.stub :add_tracers_once_methods_are_defined, nil do
        with_config(key => list.join('                                          ,')) do
          assert_equal list, NewRelic::Agent.config[key],
            "Expected '#{key}' to be configured with the given string converted into an array"
        end
      end
    end

    def test_boolean_configs_accepts_yes_on_and_true_as_strings
      key = :'send_data_on_exit'
      config_array = %w[yes on true]

      config_array.each do |value|
        with_config(key => value) do
          assert NewRelic::Agent.config[key], "The '#{value}' value failed to evaluate as truthy!"
        end
      end
    end

    def test_boolean_configs_accepts_yes_on_and_true_as_symbols
      key = :'send_data_on_exit'
      config_array = %i[yes on true]

      config_array.each do |value|
        with_config(key => value) do
          assert NewRelic::Agent.config[key], "The ':#{value}' value failed to evaluate as truthy!"
        end
      end
    end

    def test_boolean_configs_accepts_no_off_and_false_as_strings
      key = :'send_data_on_exit'

      %w[no off false].each do |value|
        with_config(key => value) do
          refute NewRelic::Agent.config[key], "The '#{value}' value failed to evaluate as falsey!"
        end
      end
    end

    def test_boolean_configs_accepts_no_off_and_false_as_strings_as_symbols
      key = :'send_data_on_exit'

      %i[no off false].each do |value|
        with_config(key => value) do
          refute NewRelic::Agent.config[key], "The ':#{value}' value failed to evaluate as falsey!"
        end
      end
    end

    def test_enforce_boolean_uses_default_on_invalid_value
      key = :'send_data_on_exit' # default value is `true`

      with_config(key => 'invalid_value') do
        assert NewRelic::Agent.config[key]
      end
    end

    def test_enforce_boolean_logs_warning_on_invalid_value
      key = :'send_data_on_exit'

      with_config(key => 'yikes!') do
        NewRelic::Agent::Configuration::Manager.stub_const(:USER_CONFIG_CLASSES, [DottedHash]) do
          expects_logging(:warn, includes('Expected to receive a value of type NewRelic::Agent::Configuration::Boolean matching pattern '))
          NewRelic::Agent.config[key]
        end
      end
    end

    def test_boolean_config_evaluates_proc_configs
      key = :agent_enabled # default value is a proc

      with_config(key => 'off') do
        refute NewRelic::Agent.config[key]
      end
    end

    def test_enforce_object_allocation_interval_range_leaves_valid_values_untouched
      assert_equal 10_000, DefaultSource.enforce_object_allocation_interval_range(10_000)
    end

    def test_object_allocation_interval_config_enforces_minimum
      expects_logging(:debug, includes('profiling.object_allocation_interval'))

      with_config(:'profiling.object_allocation_interval' => 1) do
        assert_equal 1000, NewRelic::Agent.config[:'profiling.object_allocation_interval']
      end
    end

    def test_profiling_include_falls_back_to_cpu_for_a_removed_or_invalid_value
      with_config(:'profiling.include' => 'wall') do
        assert_equal 'cpu', NewRelic::Agent.config[:'profiling.include']
      end
    end

    def get_config_value_class(value)
      type = value.class

      if type == TrueClass || type == FalseClass
        Boolean
      else
        type
      end
    end
  end
end
