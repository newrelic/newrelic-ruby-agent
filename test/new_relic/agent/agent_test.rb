# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../test_helper'
require 'timeout'

module NewRelic
  module Agent
    class AgentTest < Minitest::Test
      include NewRelic::TestHelpers::Exceptions

      def setup
        super
        @original_agent = NewRelic::Agent.agent
        @agent = NewRelic::Agent::Agent.new
        NewRelic::Agent.agent = @agent

        @agent.instance_variable_set(:@service, default_service)
        @agent.instance_variable_get(:@agent_command_router).stubs(:new_relic_service).returns(@agent.service)
        @agent.stubs(:start_worker_thread)

        @config = {:license_key => 'a' * 40}
        NewRelic::Agent.config.add_config_for_testing(@config)
      end

      def teardown
        NewRelic::Agent.agent = @original_agent
        NewRelic::Agent.config.reset_to_defaults
      end

      def test_after_fork_reporting_to_channel
        @agent.stubs(:connected?).returns(true)

        with_config(:monitor_mode => true) do
          @agent.after_fork(:report_to_channel => 123)
        end

        assert_kind_of(NewRelic::Agent::PipeService, @agent.service,
          'Agent should use PipeService when directed to report to pipe channel')
        NewRelic::Agent::PipeService.any_instance.expects(:shutdown).never

        assert_equal 123, @agent.service.channel_id
      end

      def test_after_fork_notifies_after_fork_subscribers
        notified = false
        @agent.events.subscribe(:after_fork) { notified = true }
        @agent.stubs(:connected?).returns(true)
        with_config(:monitor_mode => true) do
          @agent.after_fork
        end

        assert notified
      end

      def test_after_fork_should_not_collect_environment_report
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)
          @agent.stubs(:in_resque_child_process?).returns(false)
          @agent.after_fork

          refute_nil @agent.instance_variable_get(:@environment_report)
        end
      end

      def test_after_fork_reporting_to_channel_should_not_collect_environment_report
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)
          @agent.expects(:environment_for_connect).never
          @agent.after_fork(:report_to_channel => 123)
        end
      end

      def test_after_fork_should_close_pipe_if_parent_not_connected
        pipe = mock
        pipe.expects(:after_fork_in_child)
        pipe.expects(:close)
        pipe.stubs(:parent_pid).returns(:digglewumpus)
        dummy_channels = {123 => pipe}
        NewRelic::Agent::PipeChannelManager.stubs(:channels).returns(dummy_channels)

        @agent.stubs(:connected?).returns(false)
        @agent.after_fork(:report_to_channel => 123)

        assert_predicate(@agent, :disconnected?)
      end

      def test_after_fork_should_replace_stats_engine
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)
          old_engine = @agent.stats_engine

          @agent.after_fork(:report_to_channel => 123)

          refute_equal old_engine, @agent.stats_engine, 'Still got our old engine around!'
        end
      end

      def test_after_fork_restarts_the_continuous_profiling_session
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)
          @agent.continuous_profiling_session.expects(:after_fork)

          @agent.after_fork(:report_to_channel => 123)
        end
      end

      def test_after_fork_should_replace_profiles_forwarder_lock
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)
          old_lock = @agent.instance_variable_get(:@profiles_forwarder_lock)
          old_lock.lock
          @agent.instance_variable_set(:@profiles_forwarder_count, 3)

          @agent.after_fork(:report_to_channel => 123)

          refute_equal old_lock, @agent.instance_variable_get(:@profiles_forwarder_lock),
            'Still got our old (possibly fork-locked) lock around!'
          assert_equal 0, @agent.instance_variable_get(:@profiles_forwarder_count)
        end
      end

      def test_after_fork_should_reset_errors_collected
        with_config(:monitor_mode => true) do
          @agent.stubs(:connected?).returns(true)

          errors = []
          errors << NewRelic::NoticedError.new('', {}, Exception.new('boo'))
          @agent.merge_data_for_endpoint(:error_data, errors)

          @agent.after_fork(:report_to_channel => 123)
          errors = @agent.error_collector.error_trace_aggregator.harvest!

          assert_equal 0, errors.length, 'Still got errors collected in parent'
        end
      end

      def test_after_fork_should_mark_as_started
        with_config(:monitor_mode => true) do
          refute_predicate @agent, :started?
          @agent.after_fork

          assert_predicate @agent, :started?
        end
      end

      def test_after_fork_should_prevent_further_thread_restart_attempts
        with_config(:monitor_mode => true) do
          # Disconnecting will tell us not to restart the thread
          @agent.disconnect
          @agent.after_fork

          refute_predicate @agent.instance_variable_get(:@harvester), :needs_restart?
        end
      end

      def test_after_fork_should_not_start_agent_multiple_times
        with_config(:monitor_mode => true) do
          $queue = Queue.new
          def @agent.setup_and_start_agent(*_)
            $queue << 'started!'
          end

          # This is a hack to make the race condition that we're trying to test
          # for more likely for the purposes of this test.
          harvester = @agent.instance_variable_get(:@harvester)
          def harvester.mark_started
            sleep(0.01)
            super
          end

          threads = []
          100.times do
            threads << Thread.new do
              @agent.after_fork
            end
          end

          threads.each(&:join)

          assert_equal(1, $queue.size)
        end
      end

      def test_transmit_data_should_emit_before_harvest_event
        got_it = false
        @agent.events.subscribe(:before_harvest) { got_it = true }
        @agent.instance_eval { transmit_data }

        assert(got_it)
      end

      def test_transmit_data_should_transmit
        @agent.service.expects(:metric_data).at_least_once
        @agent.stats_engine.tl_record_unscoped_metrics(['foo'], 12)
        @agent.instance_eval { transmit_data }
      end

      def test_transmit_data_should_use_one_http_handle_per_harvest
        @agent.service.expects(:session).once
        @agent.instance_eval { transmit_data }
      end

      def test_transmit_data_should_close_explain_db_connections
        NewRelic::Agent::Database.expects(:close_connections)
        @agent.instance_eval { transmit_data }
      end

      def test_harvest_and_send_transaction_traces
        with_config(:'transaction_tracer.explain_threshold' => 2,
          :'transaction_tracer.explain_enabled' => true,
          :'transaction_tracer.record_sql' => 'raw') do
          trace = stub('transaction trace',
            :duration => 2.0, :threshold => 1.0,
            :transaction_name => nil,
            :force_persist => true,
            :truncate => 4000)

          @agent.transaction_sampler.stubs(:harvest!).returns([trace])
          @agent.send(:harvest_and_send_transaction_traces)
        end
      end

      def test_harvest_and_send_transaction_traces_merges_back_on_failure
        traces = [mock('tt1'), mock('tt2')]

        @agent.transaction_sampler.expects(:harvest!).returns(traces)
        @agent.service.stubs(:transaction_sample_data).raises('wat')
        @agent.transaction_sampler.expects(:merge!).with(traces)

        @agent.send(:harvest_and_send_transaction_traces)
      end

      def test_harvest_and_send_errors_merges_back_on_failure
        errors = [mock('e0'), mock('e1')]

        @agent.error_collector.error_trace_aggregator.expects(:harvest!).returns(errors)
        @agent.service.stubs(:error_data).raises('wat')
        @agent.error_collector.error_trace_aggregator.expects(:merge!).with(errors)

        @agent.send(:harvest_and_send_errors)
      end

      def test_harvest_and_send_logs_merges_back_on_failure
        logs = [{:meta => true}, [mock('l1'), mock('l2')]]

        @agent.log_event_aggregator.expects(:harvest!).returns(logs)
        @agent.service.stubs(:log_event_data).raises('wat')
        @agent.log_event_aggregator.expects(:merge!).with(logs)

        @agent.send(:harvest_and_send_log_event_data)
      end

      # This test asserts nothing about correctness of logging data from multiple
      # threads, since the get_stats + record_data_point combo is not designed
      # to be thread-safe, but it does ensure that writes to the stats hash
      # via this path that happen concurrently with harvests will not cause
      # 'hash modified during iteration' errors.
      def test_harvest_timeslice_data_should_be_thread_safe
        threads = []
        nthreads = 10
        nmetrics = 100

        nthreads.times do |tid|
          t = Thread.new do
            nmetrics.times do |mid|
              @agent.stats_engine.tl_record_unscoped_metrics("m#{mid}", 1)
            end
          end
          t.abort_on_exception = true
          threads << t
        end

        100.times { @agent.send(:harvest_and_send_timeslice_data) }
        threads.each { |t| t.join }
      end

      def test_handle_for_agent_commands
        @agent.service.expects(:drain_agent_commands).returns([]).once
        @agent.service.expects(:agent_command_results).never
        @agent.send(:check_for_and_handle_agent_commands)
      end

      def test_check_for_and_handle_agent_commands_sends_results_for_received_commands
        @agent.service.stubs(:drain_agent_commands).returns([[1, {'name' => 'unknown_command', 'arguments' => {}}]])
        @agent.service.expects(:agent_command_results).with({'1' => {}})
        @agent.send(:check_for_and_handle_agent_commands)
      end

      def test_check_for_and_handle_agent_commands_with_error
        @agent.service.stubs(:drain_agent_commands).returns([[1, {'name' => 'unknown_command', 'arguments' => {}}]])
        @agent.service.expects(:agent_command_results).raises('bad news')
        @agent.send(:check_for_and_handle_agent_commands)
      end

      def test_transmit_data_handles_agent_commands
        @agent.service.expects(:drain_agent_commands).returns([]).once
        @agent.instance_eval { transmit_data }
      end

      def test_harvest_and_send_for_agent_commands
        @agent.service.expects(:profile_data).with(any_parameters)
        @agent.instance_variable_get(:@agent_command_router).stubs(:harvest!).returns({:profile_data => [Object.new]})
        @agent.send(:harvest_and_send_for_agent_commands)
      end

      def test_merge_data_for_endpoint_empty
        @agent.stats_engine.expects(:merge!).never
        @agent.error_collector.expects(:merge!).never
        @agent.transaction_sampler.expects(:merge!).never
        @agent.transaction_event_aggregator.expects(:merge!).never
        @agent.sql_sampler.expects(:merge!).never
        @agent.log_event_aggregator.expects(:merge!).never
        @agent.service.expects(:profiles_data).never
        @agent.merge_data_for_endpoint(:metric_data, [])
        @agent.merge_data_for_endpoint(:transaction_sample_data, [])
        @agent.merge_data_for_endpoint(:error_data, [])
        @agent.merge_data_for_endpoint(:sql_trace_data, [])
        @agent.merge_data_for_endpoint(:analytic_event_data, [])
        @agent.merge_data_for_endpoint(:log_event_data, [])
        @agent.merge_data_for_endpoint(:profiles_data, '')
      end

      def test_merge_data_for_endpoint_forwards_profiles_data_to_the_service
        @agent.service.expects(:profiles_data).with('raw-profile-bytes')
        thread = @agent.merge_data_for_endpoint(:profiles_data, 'raw-profile-bytes')
        thread.join
      end

      def test_merge_data_for_endpoint_forwards_profiles_data_without_blocking_the_caller
        started = Queue.new
        release = Queue.new
        @agent.service.define_singleton_method(:profiles_data) do |*_args|
          started.push(:started)
          release.pop
        end

        thread = Timeout.timeout(1) { @agent.merge_data_for_endpoint(:profiles_data, 'raw-profile-bytes') }
        Timeout.timeout(1) { started.pop }

        assert_predicate thread, :alive?
      ensure
        release.push(:release)
        thread&.join
      end

      def test_merge_data_for_endpoint_releases_the_forwarder_slot_when_the_thread_cannot_be_created
        NewRelic::Agent::Threading::AgentThread.stubs(:create).raises(ThreadError.new('cannot create'))
        NewRelic::Agent.logger.stubs(:error)

        NewRelic::Agent::Agent::MAX_CONCURRENT_PROFILES_FORWARDERS.times do
          assert_nil @agent.merge_data_for_endpoint(:profiles_data, 'raw-profile-bytes')
        end

        assert_equal 0, @agent.instance_variable_get(:@profiles_forwarder_count)

        NewRelic::Agent::Threading::AgentThread.unstub(:create)
        @agent.service.expects(:profiles_data).with('raw-profile-bytes')

        thread = @agent.merge_data_for_endpoint(:profiles_data, 'raw-profile-bytes')

        refute_nil thread
        thread.join
      end

      def test_merge_data_for_endpoint_logs_but_does_not_raise_when_profiles_data_raises
        @agent.service.stubs(:profiles_data).raises('boom')
        NewRelic::Agent.logger.expects(:error).with(includes('Continuous Profiling Forwarder'), anything)

        thread = @agent.merge_data_for_endpoint(:profiles_data, 'raw-profile-bytes')
        thread.join
      end

      def test_merge_data_traces
        transaction_sampler = mock('transaction sampler')
        @agent.instance_eval {
          @transaction_sampler = transaction_sampler
        }
        transaction_sampler.expects(:merge!).with([1, 2, 3])
        @agent.merge_data_for_endpoint(:transaction_sample_data, [1, 2, 3])
      end

      def test_merge_data_for_endpoint_abides_by_error_queue_limit
        errors = []
        40.times { |i| errors << NewRelic::NoticedError.new('', {}, Exception.new("boo #{i}")) }

        @agent.merge_data_for_endpoint(:error_data, errors)

        error_traces = @agent.error_collector.error_trace_aggregator.harvest!

        assert_equal 20, error_traces.length

        # This method should NOT increment error counts, since that has already
        # been counted in the child
        assert_metrics_not_recorded 'Errors/all'
      end

      def test_harvest_and_send_analytic_event_data_merges_in_samples_on_failure
        service = @agent.service
        transaction_event_aggregator = @agent.transaction_event_aggregator
        samples = [{:reservoir_size => 100, :events_seen => 1}, [mock('some analytics event')]]

        transaction_event_aggregator.expects(:harvest!).returns(samples)
        transaction_event_aggregator.expects(:merge!).with(samples)

        # simulate a failure in transmitting analytics events
        service.stubs(:analytic_event_data).raises(StandardError.new)

        @agent.send(:harvest_and_send_analytic_event_data)
      end

      def test_harvest_and_send_timeslice_data_merges_back_on_failure
        timeslices = [1, 2, 3]

        @agent.stats_engine.expects(:harvest!).returns(timeslices)
        @agent.service.stubs(:metric_data).raises('wat')
        @agent.stats_engine.expects(:merge!).with(timeslices)

        @agent.send(:harvest_and_send_timeslice_data)
      end

      def test_connect_retries_on_timeout
        service = @agent.service
        service.stubs(:connect).raises(Timeout::Error).then.returns(nil)
        @agent.stubs(:connect_retry_period).returns(0)
        @agent.send(:connect)

        assert_predicate(@agent, :connected?)
      end

      def test_connect_retries_on_server_connection_exception
        service = @agent.service
        service.stubs(:connect).raises(ServerConnectionException).then.returns(nil)
        @agent.stubs(:connect_retry_period).returns(0)
        @agent.send(:connect)

        assert_predicate(@agent, :connected?)

        # status should be healthy because the retry successfully connects
        assert_equal NewRelic::Agent::HealthCheck::HEALTHY, @agent.health_check.instance_variable_get(:@status)
      end

      def test_connect_does_not_retry_if_keep_retrying_false
        @agent.service.expects(:connect).once.raises(Timeout::Error)
        @agent.send(:connect, :keep_retrying => false)
      end

      def test_agent_health_status_set_to_failed_to_connect
        # stub a valid health check, by setting @continue = true
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.service.expects(:connect).once.raises(Timeout::Error)
        @agent.send(:connect, :keep_retrying => false)

        assert_equal NewRelic::Agent::HealthCheck::FAILED_TO_CONNECT, @agent.health_check.instance_variable_get(:@status)
      end

      def test_connect_does_not_retry_on_license_error
        @agent.service.expects(:connect).raises(NewRelic::Agent::LicenseException)
        @agent.send(:connect)

        assert_predicate(@agent, :disconnected?)
      end

      def test_agent_health_status_set_to_invalid_license_key
        # stub a valid health check, by setting @continue = true
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.service.expects(:connect).raises(NewRelic::Agent::LicenseException)
        @agent.send(:connect)

        assert_predicate(@agent, :disconnected?)

        assert_equal NewRelic::Agent::HealthCheck::INVALID_LICENSE_KEY, @agent.health_check.instance_variable_get(:@status)
      end

      def test_connect_does_not_reconnect_by_default
        @agent.stubs(:connected?).returns(true)
        @agent.service.expects(:connect).never
        @agent.send(:connect)
      end

      def test_connect_does_not_reconnect_if_disconnected
        @agent.stubs(:disconnected?).returns(true)
        @agent.service.expects(:connect).never
        @agent.send(:connect)
      end

      def test_connect_does_reconnect_if_forced
        @agent.stubs(:connected?).returns(true)
        @agent.service.expects(:connect)
        @agent.send(:connect, :force_reconnect => true)
      end

      def test_connect_logs_error_for_all_exceptions
        bad = Class.new(Exception)
        @agent.stubs(:should_connect?).raises(bad)
        ::NewRelic::Agent.logger.expects(:error).once

        assert_raises(bad) do
          @agent.send(:connect)
        end
      end

      def test_connect_replaces_attribute_filter
        old_filter = @agent.attribute_filter

        # the attribute filter is only refreshed after the first connect
        # the stubbing below is fragile, but simulates that scenario
        @agent.stubs(:connected?).returns(true)
        @agent.service.expects(:connect).returns({})
        NewRelic::Agent.config.stubs(:finished_configuring?).returns(false).then.returns(true)
        @agent.send(:connect, :force_reconnect => true)

        refute_equal old_filter, @agent.attribute_filter, "#{@agent.attribute_filter} should not be equal to\n#{old_filter}"
      end

      def test_connect_replaces_transaction_rules
        old_rules = @agent.transaction_rules

        @agent.stubs(:connected?).returns(true)
        @agent.service.expects(:connect).returns({})
        @agent.send(:connect, :force_reconnect => true)

        refute_equal old_rules, @agent.transaction_rules, "#{@agent.transaction_rules} should not be equal to\n#{old_rules}"
      end

      def test_connect_replaces_stats_engine_metric_rules
        old_rules = @agent.stats_engine.metric_rules

        @agent.stubs(:connected?).returns(true)
        @agent.service.expects(:connect).returns({})
        @agent.send(:connect, :force_reconnect => true)

        refute_equal old_rules, @agent.stats_engine.metric_rules, "#{@agent.stats_engine.metric_rules} should not be equal to\n#{old_rules}"
      end

      def test_wait_on_connect
        error = nil
        connected = false
        thread = Thread.new do
          begin
            @agent.wait_on_connect(2)
            connected = true
          rescue => e
            error = e
          end
        end

        until @agent.waited_on_connect?
          # hold on there....
        end

        @agent.stubs(:connected?).returns(true)
        @agent.signal_connected
        thread.join

        refute error, error
        assert connected
      end

      def test_wait_raises_if_not_connected_once_signaled
        error = nil
        thread = Thread.new do
          begin
            @agent.wait_on_connect(2)
          rescue => e
            error = e
          end
        end

        until @agent.waited_on_connect?
          # hold on there....
        end

        @agent.stubs(:connected?).returns(false)
        @agent.signal_connected
        thread.join

        assert_kind_of NewRelic::Agent::AgentHelpers::Connect::WaitOnConnectTimeout, error
      end

      def test_wait_raises_if_not_signaled
        error = nil
        thread = Thread.new do
          begin
            @agent.wait_on_connect(0.01)
          rescue => e
            error = e
          end
        end

        until @agent.waited_on_connect?
          # hold on there....
        end

        @agent.stubs(:connected?).returns(false)
        thread.join

        assert_kind_of NewRelic::Agent::AgentHelpers::Connect::WaitOnConnectTimeout, error
      end

      def test_wait_when_already_connected
        @agent.stubs(:connected?).returns(true)
        @agent.wait_on_connect(2)

        refute_predicate @agent, :waited_on_connect?
      end

      def test_defer_start_if_resque_dispatcher_and_channel_manager_isnt_started_and_forkable
        NewRelic::LanguageSupport.stubs(:can_fork?).returns(true)
        NewRelic::Agent::PipeChannelManager.listener.stubs(:started?).returns(false)

        # :send_data_on_exit setting to avoid setting an at_exit
        with_config(:monitor_mode => true, :send_data_on_exit => false, :dispatcher => :resque) do
          @agent.start
        end

        refute_predicate @agent, :started?
      end

      def test_doesnt_defer_start_if_resque_dispatcher_and_channel_manager_started
        NewRelic::Agent::PipeChannelManager.listener.stubs(:started?).returns(true)

        with_config(:monitor_mode => true, :send_data_on_exit => false, :dispatcher => :resque) do
          @agent.start
        end

        assert_predicate @agent, :started?
      end

      def test_doesnt_defer_start_for_resque_if_non_forking_platform
        NewRelic::LanguageSupport.stubs(:can_fork?).returns(false)
        NewRelic::Agent::PipeChannelManager.listener.stubs(:started?).returns(false)

        # :send_data_on_exit setting to avoid setting an at_exit
        with_config(:monitor_mode => true, :send_data_on_exit => false, :dispatcher => :resque) do
          @agent.start
        end

        assert_predicate @agent, :started?
      end

      def test_defer_start_if_no_application_name_configured
        logdev = with_array_logger(:error) do
          with_config(:app_name => false) do
            @agent.start
          end
        end
        logmsg = logdev.array.first.delete("\n")

        refute_predicate @agent, :started?, 'agent was started'
        assert_match(/No application name configured/i, logmsg)
      end

      def test_health_status_updated_if_no_app_name_configured
        with_config(:app_name => false) do
          # stub a valid health check, by setting @continue = true
          @agent.health_check.instance_variable_set(:@continue, true)
          @agent.start
        end

        assert_equal NewRelic::Agent::HealthCheck::MISSING_APP_NAME, @agent.health_check.instance_variable_get(:@status)
      end

      def test_harvest_from_container
        container = mock
        harvested_items = %w[foo bar baz]
        container.expects(:harvest!).returns(harvested_items)
        items = @agent.send(:harvest_from_container, container, 'digglewumpus')

        assert_equal(harvested_items, items)
      end

      def test_harvest_from_container_with_error
        container = mock
        container.stubs(:harvest!).raises('an error')
        container.expects(:reset!)
        @agent.send(:harvest_from_container, container, 'digglewumpus')
      end

      def test_harvest_and_send_from_container
        container = mock('data container')
        items = [1, 2, 3]
        container.expects(:harvest!).returns(items)
        service = @agent.service
        service.expects(:dummy_endpoint).with(items)
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_does_not_harvest_if_nothing_to_send
        container = mock('data container')
        items = []
        container.expects(:harvest!).returns(items)
        service = @agent.service
        service.expects(:dummy_endpoint).never
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_resets_on_harvest_failure
        container = mock('data container')
        container.stubs(:harvest!).raises('an error')
        container.expects(:reset!)
        @agent.service.expects(:dummy_endpoint).never
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_does_not_merge_on_serialization_failure
        container = mock('data container')
        container.stubs(:harvest!).returns([1, 2, 3])
        @agent.service.stubs(:dummy_endpoint).raises(SerializationError)
        container.expects(:merge!).never
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_does_not_merge_on_unrecoverable_failure
        container = mock('data container')
        container.stubs(:harvest!).returns([1, 2, 3])
        @agent.service.expects(:dummy_endpoint).with([1, 2, 3]).raises(UnrecoverableServerException)
        container.expects(:merge!).never
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_merges_on_other_failure
        container = mock('data container')
        container.stubs(:harvest!).returns([1, 2, 3])
        @agent.service.expects(:dummy_endpoint).with([1, 2, 3]).raises('other error')
        container.expects(:merge!).with([1, 2, 3])
        @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
      end

      def test_harvest_and_send_from_container_does_not_swallow_forced_errors
        container = mock('data container')
        container.stubs(:harvest!).returns([1])

        error_classes = [
          NewRelic::Agent::ForceRestartException,
          NewRelic::Agent::ForceDisconnectException
        ]

        error_classes.each do |cls|
          @agent.service.expects(:dummy_endpoint).with([1]).raises(cls.new)
          assert_raises(cls) do
            @agent.send(:harvest_and_send_from_container, container, 'dummy_endpoint')
          end
        end
      end

      def test_check_for_and_handle_agent_commands_does_not_swallow_forced_errors
        error_classes = [
          NewRelic::Agent::ForceRestartException,
          NewRelic::Agent::ForceDisconnectException
        ]

        error_classes.each_with_index do |cls, id|
          @agent.service.stubs(:drain_agent_commands).returns([[id, {'name' => 'unknown_command', 'arguments' => {}}]])
          @agent.service.expects(:agent_command_results).raises(cls.new)
          assert_raises(cls) do
            @agent.send(:check_for_and_handle_agent_commands)
          end
        end
      end

      def test_send_agent_settings_does_not_swallow_forced_errors
        error_classes = [
          NewRelic::Agent::ForceRestartException,
          NewRelic::Agent::ForceDisconnectException
        ]

        error_classes.each do |cls|
          @agent.service.expects(:agent_settings).raises(cls.new)
          assert_raises(cls) do
            @agent.send(:send_agent_settings)
          end
        end
      end

      def test_send_agent_settings_with_error
        @agent.service.expects(:agent_settings).raises('bad news')
        @agent.send(:send_agent_settings)
      end

      def test_send_agent_settings_records_remote_unavailable
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.service.expects(:agent_settings).raises(NewRelic::Agent::ServerConnectionException)
        @agent.send(:send_agent_settings)

        assert_equal NewRelic::Agent::HealthCheck::FAILED_TO_CONNECT, @agent.health_check.instance_variable_get(:@status)
        assert_metrics_recorded(['Supportability/remote_unavailable', 'Supportability/remote_unavailable/agent_settings'])
      end

      def test_transmit_agent_settings_logs_session_errors
        @agent.service.expects(:session).raises(NewRelic::Agent::ServerConnectionException)
        @agent.service.expects(:agent_settings).never
        expects_logging(:error, 'Error transmitting agent_settings: ', instance_of(NewRelic::Agent::ServerConnectionException))

        @agent.instance_eval { transmit_agent_settings }
      end

      def test_transmit_agent_settings_does_not_swallow_forced_errors_from_session
        error_classes = [
          NewRelic::Agent::ForceRestartException,
          NewRelic::Agent::ForceDisconnectException
        ]

        error_classes.each do |cls|
          @agent.service.expects(:session).raises(cls.new)
          assert_raises(cls) do
            @agent.instance_eval { transmit_agent_settings }
          end
        end
      end

      def test_graceful_disconnect_should_emit_before_disconnect_event
        before_shutdown_call_count = 0
        @agent.events.subscribe(:before_shutdown) do
          before_shutdown_call_count += 1
        end
        @agent.stubs(:connected?).returns(true)
        @agent.send(:graceful_disconnect)

        assert_equal(1, before_shutdown_call_count)
      end

      def test_trap_signals_for_litespeed
        Signal.expects(:trap).with('SIGUSR1', 'IGNORE')
        Signal.expects(:trap).with('SIGTERM', 'IGNORE')

        with_config(:dispatcher => :litespeed) do
          @agent.trap_signals_for_litespeed
        end
      end

      def test_stop_event_loop_stops_the_loop
        fake_loop = mock
        fake_loop.expects(:stop)

        @agent.instance_variable_set(:@event_loop, fake_loop)

        @agent.stop_event_loop
      end

      def test_untraced_graceful_disconnect_logs_errors
        NewRelic::Agent.stubs(:disable_all_tracing).raises(TestError, 'test')
        ::NewRelic::Agent.logger.expects(:error).with(is_a(TestError))

        @agent.untraced_graceful_disconnect
      end

      def test_revert_to_default_configuration_removes_manual_and_server_source
        manual_source = NewRelic::Agent::Configuration::ManualSource.new(:manual => 'source')
        Agent.config.replace_or_add_config(manual_source)

        server_config = NewRelic::Agent::Configuration::ServerSource.new({})
        Agent.config.replace_or_add_config(server_config)

        config_classes = NewRelic::Agent.config.config_classes_for_testing

        assert_includes config_classes, NewRelic::Agent::Configuration::ManualSource
        assert_includes config_classes, NewRelic::Agent::Configuration::ServerSource

        @agent.revert_to_default_configuration

        config_classes = NewRelic::Agent.config.config_classes_for_testing

        refute_includes config_classes, NewRelic::Agent::Configuration::ManualSource
        refute_includes config_classes, NewRelic::Agent::Configuration::ServerSource
      end

      def test_log_ignore_url_regexes
        with_config(:rules => {:ignore_url_regexes => %w[foo bar baz]}) do
          expects_logging(:info, includes('/foo/, /bar/, /baz/'))
          @agent.log_ignore_url_regexes
        end
      end

      def test_force_restart_logs_message
        @agent.instance_variable_set(:@service, nil)
        @agent.stubs(:sleep)

        log_results = with_array_logger(:debug) do
          error = NewRelic::Agent::ForceRestartException.new
          @agent.handle_force_restart(error)
        end

        matching_lines = log_results.array.grep(/, restarting\./)

        refute_empty matching_lines, 'logs should say the agent is restarting'
      end

      def test_force_disconnect_logs_message
        @agent.instance_variable_set(:@service, nil)
        @agent.stubs(:sleep)

        log_results = with_array_logger(:debug) do
          error = NewRelic::Agent::ForceDisconnectException.new
          @agent.handle_force_disconnect(error)
        end

        matching_lines = log_results.array.grep(/, disconnecting\./)

        refute_empty matching_lines, 'logs should say the agent is disconnecting'
      end

      def test_force_disconnect_sets_health_status
        @agent.instance_variable_set(:@service, nil)
        @agent.stubs(:sleep)
        error = NewRelic::Agent::ForceDisconnectException.new
        # stub a valid health check, by setting @continue = true
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.handle_force_disconnect(error)

        assert_equal NewRelic::Agent::HealthCheck::FORCED_DISCONNECT, @agent.health_check.instance_variable_get(:@status)
      end

      def test_discarding_logs_message
        @agent.service.stubs(:send).raises(UnrecoverableServerException)

        log_results = with_array_logger(:warn) do
          @agent.send(:send_data_to_endpoint, 'some_endpoint', [], nil)
        end

        matching_lines = log_results.array.grep(/, discarding\./)

        refute_empty matching_lines, 'logs should say the agent is discarding'
      end

      # This test reproduces a bug in Net::HTTP related to Gzip decoding
      # that can trigger the agent's worker thread to hang on shutdown.
      # See also:
      # https://bugs.ruby-lang.org/issues/13882#note-4
      # https://github.com/newrelic/newrelic-ruby-agent/issues/340
      def test_exit_connecting_worker_thread
        # Mock HTTP-server thread that sends an unfinished gzip-encoded response,
        # simulating intermittent network latency.
        server = TCPServer.new('localhost', 0)
        Thread.new do
          # Write HTTP response with partial gzip content, leaving connection open.
          gzip = Zlib.gzip('Hello World!')
          headers = [
            'HTTP/1.1 200',
            'Content-Encoding: gzip',
            "Content-Length: #{gzip.length}",
            gzip.byteslice(0..-2)
          ].join("\r\n")

          server.accept.write(headers.chomp)
        end

        @agent.unstub(:start_worker_thread)
        @agent.instance_variable_set(:@service, NewRelic::Agent::NewRelicService.new(
          'license-key',
          NewRelic::Control::Server.new('localhost', server.addr[1])
        ))
        @agent.service.stubs(:setup_connection_for_ssl)

        @agent.setup_and_start_agent

        # Simulate Ruby shutdown by calling #shutdown on the agent (`at_exit` handler),
        # followed by #kill on the worker thread (main-thread exit handler).
        @agent.shutdown
        worker = @agent.instance_variable_get(:@worker_thread)
        worker.kill

        assert worker.join(1), 'Worker thread hang on shutdown'
      end

      def test_agent_health_status_set_to_shutdown_when_healthy
        # stub a valid health check, by setting @continue = true
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.setup_and_start_agent

        assert_equal NewRelic::Agent::HealthCheck::HEALTHY, @agent.health_check.instance_variable_get(:@status)

        @agent.shutdown

        assert_equal NewRelic::Agent::HealthCheck::SHUTDOWN, @agent.health_check.instance_variable_get(:@status)
      end

      def test_agent_health_status_when_not_healthy_is_same_after_shutdown
        # stub a valid health check, by setting @continue = true
        @agent.health_check.instance_variable_set(:@continue, true)
        @agent.setup_and_start_agent
        @agent.health_check.instance_variable_set(:@status, NewRelic::Agent::HealthCheck::INVALID_LICENSE_KEY)
        @agent.shutdown

        assert_equal NewRelic::Agent::HealthCheck::INVALID_LICENSE_KEY, @agent.health_check.instance_variable_get(:@status)
      end
    end

    class AgentStartingTest < Minitest::Test
      def test_abides_by_disabling_harvest_thread
        with_config(:disable_harvest_thread => true) do
          agent = NewRelic::Agent::Agent.new
          agent.send(:start_worker_thread)

          assert_nil Thread.list.find { |t| t[:newrelic_label] == 'Worker Loop' }
        end
      end
    end
  end
end
