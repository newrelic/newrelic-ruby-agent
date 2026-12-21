# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

class SemanticLoggerInstrumentationTest < Minitest::Test
  include MultiverseHelpers

  def setup
    @logger = SemanticLogger['test_logger']
    @logger.level = :trace

    @aggregator = NewRelic::Agent.agent.log_event_aggregator
    NewRelic::Agent.instance.stats_engine.reset!
    NewRelic::Agent.instance.log_event_aggregator.reset!
  end

  def teardown
    NewRelic::Agent.instance.stats_engine.reset!
    NewRelic::Agent.instance.log_event_aggregator.reset!
  end

  def setup_local_appender
    @written = StringIO.new
    @appender = SemanticLogger.add_appender(io: @written, formatter: :default)
  end

  def test_no_instrumentation_when_disabled
    with_config(:'instrumentation.semantic_logger' => 'disabled') do
      @logger.info('Test message')
    end
    _, events = @aggregator.harvest!

    assert_empty(events)
  end

  def test_level_is_recorded
    in_transaction do
      @logger.info('Test message')
    end
    _, events = @aggregator.harvest!

    assert_equal 'INFO', events[0][1]['level']
    assert_metrics_recorded(%w[Logging/lines/INFO])
  end

  def test_log_levels_are_recorded
    in_transaction do
      @logger.trace('Trace message')
      @logger.debug('Debug message')
      @logger.info('Info message')
      @logger.warn('Warning message')
      @logger.error('Error message')
      @logger.fatal('Fatal message')
    end
    _, events = @aggregator.harvest!

    assert_equal 'TRACE', events[0][1]['level']
    assert_equal 'DEBUG', events[1][1]['level']
    assert_equal 'INFO', events[2][1]['level']
    assert_equal 'WARN', events[3][1]['level']
    assert_equal 'ERROR', events[4][1]['level']
    assert_equal 'FATAL', events[5][1]['level']
    assert_metrics_recorded(%w[
      Logging/lines/TRACE
      Logging/lines/DEBUG
      Logging/lines/INFO
      Logging/lines/WARN
      Logging/lines/ERROR
      Logging/lines/FATAL
    ])
  end

  def test_semantic_logger_attributes_are_recorded
    in_transaction do
      @logger.info('Test message', user_id: 123, action: 'login')
    end
    _, events = @aggregator.harvest!

    assert_equal 'INFO', events[0][1]['level']
    assert_equal 'test_logger', events[0][1]['name']
    assert_equal 123, events[0][1]['payload.user_id']
    assert_equal 'login', events[0][1]['payload.action']
  end

  def test_logs_without_messages_are_not_recorded
    in_transaction do
      @logger.info('')
    end
    _, events = @aggregator.harvest!

    assert_predicate(events, :empty?)
  end

  def test_semantic_logger_events_include_trace_linking_metadata
    in_transaction do
      @logger.info('Test message')
    end
    _, events = @aggregator.harvest!

    assert events[0][1]['timestamp']
    assert_equal 'INFO', events[0][1]['level']
    assert_equal 'Test message', events[0][1]['message']
  end

  def test_log_decorating_enabled_records_linking_metadata
    setup_local_appender

    with_config(:'application_logging.local_decorating.enabled' => true) do
      in_transaction do
        @logger.info('Decorate me!')
        SemanticLogger.flush
      end
    end
    log_output = @written.string

    assert_match(/Decorate me!/, log_output)
    assert_match(/entity\.name|trace\.id|span\.id|NR-LINKING/, log_output)
  end

  def test_log_decorating_enabled_records_linking_metadata_for_multiple_appenders
    setup_local_appender

    second_output = StringIO.new
    SemanticLogger.add_appender(io: second_output, formatter: :json)

    with_config(:'application_logging.local_decorating.enabled' => true) do
      in_transaction do
        @logger.info('Decorate me!')
        SemanticLogger.flush
      end
    end
    log_output = @written.string
    second_log_output = second_output.string

    assert_match(/Decorate me!/, log_output)
    assert_match(/entity\.name|trace\.id|span\.id|NR-LINKING/, log_output)
    assert_match(/Decorate me!/, second_log_output)
    assert_match(/entity\.name|trace\.id|span\.id|NR-LINKING/, second_log_output)
  end

  def test_log_decorating_disabled_does_not_record_linking_metadata
    setup_local_appender

    with_config(:'application_logging.local_decorating.enabled' => false) do
      in_transaction do
        @logger.info('Do not decorate me!')
        SemanticLogger.flush
      end
    end
    log_output = @written.string

    assert_match(/Do not decorate me!/, log_output)
    refute_match(/entity\.name|trace\.id|span\.id|NR-LINKING/, log_output)
  end

  def test_forwarding_threshold_filtering
    with_config(:'application_logging.forwarding.log_level' => 'WARN') do
      in_transaction do
        @logger.debug('Debug message - should be filtered')
        @logger.info('Info message - should be filtered')
        @logger.warn('Warn message - should be forwarded')
        @logger.error('Error message - should be forwarded')
      end
      _, events = @aggregator.harvest!

      assert_equal 2, events.length
      assert_equal 'WARN', events[0][1]['level']
      assert_equal 'ERROR', events[1][1]['level']
    end
  end

  def test_multiple_appenders_record_one_event
    setup_local_appender

    second_output = StringIO.new
    SemanticLogger.add_appender(io: second_output, formatter: :json)

    in_transaction do
      @logger.info('Message to multiple appenders')
      SemanticLogger.flush # Ensure log events are processed by async appenders
    end
    _, events = @aggregator.harvest!

    assert_equal 1, events.length
    assert_equal 'INFO', events[0][1]['level']
    assert_match(/Message to multiple appenders/, @written.string)
    assert_match(/Message to multiple appenders/, second_output.string)
  end

  def test_captures_tags
    in_transaction do
      @logger.tagged('web', 'api') do
        @logger.info('Tagged message')
      end
    end
    _, events = @aggregator.harvest!

    assert_equal 'INFO', events[0][1]['level']
    assert_equal 'Tagged message', events[0][1]['message']
    assert_equal %w[web api], events[0][1]['tags']
  end

  def test_custom_logger_names
    custom_logger = SemanticLogger['CustomLogger']

    in_transaction do
      custom_logger.info('Custom logger message')
    end
    _, events = @aggregator.harvest!

    assert_equal 1, events.length
    assert_equal 'CustomLogger', events[0][1]['name']
    assert_equal 'Custom logger message', events[0][1]['message']
  end

  def test_handles_log_level_filtering_by_logger
    @logger.level = :warn

    in_transaction do
      @logger.info('Info message - should be filtered by logger')
      @logger.warn('Warn message - should be captured')
    end
    _, events = @aggregator.harvest!

    assert_equal 1, events.length
    assert_equal 'WARN', events[0][1]['level']
    assert_equal 'Warn message - should be captured', events[0][1]['message']
  end

  def test_captures_backtrace_when_available
    # Version 6.0 removed the backtrace attribute
    skip if SemanticLogger::VERSION >= '6.0'

    in_transaction do
      @logger.error('Oops external call failed')
    end
    _, events = @aggregator.harvest!

    assert_equal 'ERROR', events[0][1]['level']
    assert events[0][1]['backtrace']
  end

  def test_log_called_with_level_and_message_does_not_raise
    # rails_semantic_logger calls log(level, exception) via ActionDispatch::DebugExceptions so it needs to work like that
    in_transaction do
      assert_silent { @logger.log(:error, 'Exception message from DebugExceptions') }
    end
    _, events = @aggregator.harvest!

    assert_equal 1, events.length
    assert_equal 'ERROR', events[0][1]['level']
    assert_equal 'Exception message from DebugExceptions', events[0][1]['message']
  end

  def test_records_semantic_logger_supportability_metric
    NewRelic::Agent.config.notify_server_source_added

    assert_metrics_recorded('Supportability/Logging/Ruby/SemanticLogger/enabled')
  end

  def test_records_semantic_logger_disabled_supportability_metric
    with_config(:'instrumentation.semantic_logger' => 'disabled') do
      NewRelic::Agent.config.notify_server_source_added

      assert_metrics_recorded('Supportability/Logging/Ruby/SemanticLogger/disabled')
    end
  end
end
