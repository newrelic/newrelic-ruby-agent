# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../test_helper'
require 'new_relic/agent/javascript_instrumentor'

class NewRelic::Agent::JavaScriptInstrumentorTest < Minitest::Test
  attr_reader :instrumentor

  def setup
    @config = {
      :application_id => '5, 6', # collector can return app multiple ids
      :beacon => 'beacon',
      :browser_key => 'browserKey',
      :js_agent_loader => 'loader',
      :license_key => "\0", # no-op obfuscation key
      :'rum.enabled' => true,
      :disable_harvest_thread => true
    }
    NewRelic::Agent.config.add_config_for_testing(@config)

    events = stub(:subscribe => nil)
    @instrumentor = NewRelic::Agent::JavaScriptInstrumentor.new(events)

    # By default we expect our transaction to have a start time
    # All sorts of basics don't output without this setup initially
    NewRelic::Agent::Tracer.state.reset
  end

  def teardown
    NewRelic::Agent::Tracer.clear_state
    NewRelic::Agent.config.reset_to_defaults
  end

  def test_default_loader
    assert_equal 'rum', NewRelic::Agent.config[:'browser_monitoring.loader']
  end

  def test_auto_instrumentation_config_defaults_to_enabled
    assert NewRelic::Agent.config[:'browser_monitoring.auto_instrument']
  end

  def test_browser_timing_header_outside_transaction
    assert_equal '', instrumentor.browser_timing_header
  end

  def test_browser_timing_scripts_with_rum_enabled_false
    with_config(:'rum.enabled' => false) do
      in_transaction do
        assert_equal '', instrumentor.browser_timing_header
      end
    end
  end

  def test_browser_timing_header_disable_all_tracing
    in_transaction do
      NewRelic::Agent.disable_all_tracing do
        assert_equal '', instrumentor.browser_timing_header
      end
    end
  end

  def test_browser_timing_header_without_loader
    with_config(:js_agent_loader => '') do
      in_transaction do
        assert_equal '', instrumentor.browser_timing_header
      end
    end
  end

  def test_warns_when_requested_version_did_not_return_a_loader
    with_config(:'browser_monitoring.version' => '1.317.0', :js_agent_loader => '') do
      expects_logging(:warn, includes('1.317.0'))
      instrumentor.warn_if_requested_version_not_used
    end
  end

  def test_browser_timing_header_without_beacon
    with_config(:beacon => '') do
      in_transaction do
        assert_equal '', instrumentor.browser_timing_header
      end
    end
  end

  def test_browser_timing_header_without_browser_key
    with_config(:browser_key => '') do
      in_transaction do
        assert_equal '', instrumentor.browser_timing_header
      end
    end
  end

  def test_browser_timing_header_with_ignored_enduser
    in_transaction do |txn|
      txn.ignore_enduser!

      assert_equal '', instrumentor.browser_timing_header
    end
  end

  def test_browser_timing_header_with_default_settings
    in_transaction do
      header = instrumentor.browser_timing_header

      assert_has_js_agent_loader(header)
      assert_has_text(BEGINNING_OF_FOOTER, header)
      assert_has_text(END_OF_FOOTER, header)
    end
  end

  def test_browser_timing_header_with_nonce
    in_transaction do
      header = instrumentor.browser_timing_header('NONCE_TEST')

      assert_has_js_agent_loader_with_nonce(header)
      assert_has_text(BEGINNING_OF_FOOTER_WITH_NONCE, header)
      assert_has_text(END_OF_FOOTER, header)
    end
  end

  def test_browser_timing_header_safe_when_insert_js_fails
    in_transaction do
      begin
        NewRelic::Agent.stubs(:config).raises('Hahahaha')

        assert_equal '', instrumentor.browser_timing_header
      ensure
        # stopping the transaction touches config, so we need to ensure we
        # clean up after ourselves here.
        NewRelic::Agent.unstub(:config)
      end
    end
  end

  def test_browser_timing_header_safe_when_loader_generation_fails
    in_transaction do
      instrumentor.stubs(:html_safe_if_needed).raises('Hahahaha')

      assert_equal '', instrumentor.browser_timing_header
    end
  end

  def test_browser_timing_header_safe_when_json_dump_fails
    in_transaction do
      ::JSON.stubs(:dump).raises('Serialize? Hahahaha')

      assert_equal '', instrumentor.browser_timing_header
    end
  end

  def test_config_data_for_js_agent
    nr_freeze_process_time
    with_config(ATTRIBUTES_ENABLED => true) do
      in_transaction('most recent transaction') do
        txn = NewRelic::Agent::Transaction.tl_current
        txn.stubs(:queue_time).returns(0)
        txn.stubs(:start_time).returns(Process.clock_gettime(Process::CLOCK_REALTIME) - 10)
        txn.stubs(:guid).returns('ABC')

        state = NewRelic::Agent::Tracer.state

        data = instrumentor.data_for_js_agent(txn)
        expected = {
          'beacon' => 'beacon',
          'errorBeacon' => '',
          'licenseKey' => 'browserKey',
          'applicationID' => '5, 6',
          'transactionName' => pack('most recent transaction'),
          'queueTime' => 0,
          'applicationTime' => 10000,
          'agent' => ''
        }

        js = instrumentor.browser_timing_config(state)
        expected.each do |key, value|
          assert_equal(value, data[key])
          assert_match(/"#{key.to_s}":#{formatted_for_matching(value)}/, js)
        end
      end
    end
  end

  def test_config_data_for_js_agent_attributes
    nr_freeze_process_time
    with_config(ATTRIBUTES_ENABLED => true) do
      in_transaction('most recent transaction') do |txn|
        NewRelic::Agent.add_custom_attributes(:user => 'user')
        NewRelic::Agent::Transaction.add_agent_attribute(:agent, 'attribute', NewRelic::Agent::AttributeFilter::DST_ALL)

        data = instrumentor.data_for_js_agent(txn)

        # Handle packed atts key specially since it's obfuscated
        actual = unpack_to_object(data['atts'])
        expected = {
          'u' => {'user' => 'user'},
          'a' => {'agent' => 'attribute'}
        }

        assert_equal expected, actual
      end
    end
  end

  def test_ssl_for_http_not_included_by_default
    in_transaction do |txn|
      data = instrumentor.data_for_js_agent(txn)

      assert_not_includes data, 'sslForHttp'
    end
  end

  def test_ssl_for_http_enabled
    with_config(:'browser_monitoring.ssl_for_http' => true) do
      in_transaction do |txn|
        data = instrumentor.data_for_js_agent(txn)

        assert data['sslForHttp']
      end
    end
  end

  def test_ssl_for_http_disabled
    with_config(:'browser_monitoring.ssl_for_http' => false) do
      in_transaction do |txn|
        data = instrumentor.data_for_js_agent(txn)

        assert_false data['sslForHttp']
      end
    end
  end

  ATTRIBUTES_ENABLED = :'browser_monitoring.attributes.enabled'

  def test_data_for_js_agent_doesnt_get_custom_attributes_by_default
    with_config({}) do
      in_transaction do
        NewRelic::Agent.add_custom_attributes({:boo => 'hoo'})

        assert_attributes_missing
      end
    end
  end

  def test_data_for_js_agent_doesnt_get_custom_attributes_outside_transaction
    with_config(ATTRIBUTES_ENABLED => true) do
      NewRelic::Agent.add_custom_attributes({:boo => 'hoo'})

      assert_attributes_missing
    end
  end

  def test_data_for_js_agent_gets_custom_attributes_with_old_config
    with_config(ATTRIBUTES_ENABLED => true) do
      in_transaction do
        NewRelic::Agent.add_custom_attributes({:boo => 'hoo'})

        assert_attributes_are('{"u":{"boo":"hoo"}}')
      end
    end
  end

  def test_data_for_js_agent_gets_custom_attributes_when_configured
    with_config(ATTRIBUTES_ENABLED => true) do
      in_transaction do
        NewRelic::Agent.add_custom_attributes({:boo => 'hoo'})

        assert_attributes_are('{"u":{"boo":"hoo"}}')
      end
    end
  end

  def test_data_for_js_agent_produced_a_log_statement_for_custom_attributes
    logger = Object.new
    logger.instance_variable_set(:@seen, false)
    def logger.debug(msg = yield); @seen = true if msg.match?(/Appending the following.*\["pather_panchali"\]/); end
    with_config(ATTRIBUTES_ENABLED => true) do
      in_transaction do
        NewRelic::Agent.stub :logger, logger do
          NewRelic::Agent.add_custom_attributes(pather_panchali: :apu)

          assert_attributes_are('{"u":{"pather_panchali":"apu"}}')
        end
      end

      assert logger.instance_variable_get(:@seen), 'Expected log statement was not seen'
    end
  end

  def test_data_for_js_agent_produced_a_log_statement_for_empty_custom_attributes
    logger = Object.new
    logger.instance_variable_set(:@seen, false)
    def logger.debug(msg = yield); @seen = true if msg.include?('No custom attributes found'); end
    with_config(ATTRIBUTES_ENABLED => false) do
      in_transaction do
        NewRelic::Agent.stub :logger, logger do
          NewRelic::Agent.add_custom_attributes(pather_panchali: :subir)

          assert_attributes_missing
        end
      end

      assert logger.instance_variable_get(:@seen), 'Expected log statement was not seen'
    end
  end

  def test_data_for_js_agent_ignores_custom_attributes_by_config
    with_config(ATTRIBUTES_ENABLED => false) do
      in_transaction do
        NewRelic::Agent.add_custom_attributes({:boo => 'hoo'})

        assert_attributes_missing
      end
    end
  end

  def test_html_safe_if_needed_unsafe
    string = mock('string')
    # here to handle 1.9 encoding - we stub this out because it should
    # be handled automatically and is outside the scope of this test
    string.stubs(:respond_to?).with(:encoding).returns(false)
    string.expects(:respond_to?).with(:html_safe).returns(false)

    assert_equal(string, instrumentor.html_safe_if_needed(string))
  end

  def test_html_safe_if_needed_safe
    string = mock('string')
    string.expects(:respond_to?).with(:html_safe).returns(true)
    string.expects(:html_safe).returns(string)
    # here to handle 1.9 encoding - we stub this out because it should
    # be handled automatically and is outside the scope of this test
    string.stubs(:respond_to?).with(:encoding).returns(false)

    assert_equal(string, instrumentor.html_safe_if_needed(string))
  end

  # Helpers

  BEGINNING_OF_FOOTER = '<script type="text/javascript">window.NREUM||(NREUM={});NREUM.info='
  BEGINNING_OF_FOOTER_WITH_NONCE = '<script type="text/javascript" nonce="NONCE_TEST">window.NREUM||(NREUM={});NREUM.info='
  END_OF_FOOTER = '}</script>'

  def assert_has_js_agent_loader(header)
    assert_match(%Q(\n<script type="text/javascript">loader</script>),
      header,
      "expected new JS agent loader 'loader' but saw '#{header}'")
  end

  def assert_has_js_agent_loader_with_nonce(header)
    assert_match(%Q(\n<script type="text/javascript" nonce="NONCE_TEST">loader</script>),
      header,
      "expected new JS agent loader 'loader' but saw '#{header}'")
  end

  def assert_has_text(snippet, footer)
    assert_includes(footer, snippet, "Expected footer to include snippet: #{snippet}, but instead was #{footer}")
  end

  def assert_attributes_are(expected)
    in_transaction do |txn|
      data = instrumentor.data_for_js_agent(txn)

      assert_equal pack(expected), data['atts']
    end
  end

  def assert_attributes_missing
    in_transaction do |txn|
      data = instrumentor.data_for_js_agent(txn)

      assert_not_includes data, 'atts'
    end
  end

  def pack(text)
    [text].pack('m0').delete("\n")
  end

  def unpack_to_object(text)
    unpacked_atts = instrumentor.obfuscator.deobfuscate(text)
    ::JSON.load(unpacked_atts)
  end

  def formatted_for_matching(value)
    case value
    when String
      %Q("#{value}")
    when NilClass
      'null'
    else
      value
    end
  end
end
