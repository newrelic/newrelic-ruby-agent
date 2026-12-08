# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative '../../../test_helper'
require 'net/http'
require 'openssl'
require 'socket'
require 'new_relic/agent/instrumentation/tls'

module NewRelic::Agent::Instrumentation
  class TLSTest < Minitest::Test
    TLS_FILE = File.expand_path('../../../../../lib/new_relic/agent/instrumentation/tls.rb', __FILE__)
    CONNECTION = TLS::CONNECTION_EVENT
    CERTIFICATE = TLS::CERTIFICATE_EVENT

    module Fixtures
      module_function

      def key(kind)
        kind == :rsa ? OpenSSL::PKey::RSA.new(3072) : OpenSSL::PKey::EC.generate('secp384r1')
      end

      def cert(key, subject:, issuer: nil, issuer_key: nil, ca: false, serial: rand(1..2**62))
        cert = OpenSSL::X509::Certificate.new
        cert.version = 2
        cert.serial = serial
        cert.subject = OpenSSL::X509::Name.parse(subject)
        issuer_cert = issuer || cert
        cert.issuer = issuer_cert.subject
        cert.public_key = key
        cert.not_before = Time.now - 60
        cert.not_after = Time.now + 86_400
        factory = OpenSSL::X509::ExtensionFactory.new(issuer_cert, cert)
        cert.add_extension(factory.create_extension('basicConstraints', ca ? 'CA:TRUE' : 'CA:FALSE', true))
        cert.add_extension(factory.create_extension('subjectAltName', 'DNS:localhost,IP:127.0.0.1'))
        cert.sign(issuer_key || key, OpenSSL::Digest.new('SHA256'))
      end

      def chain
        @chain ||= begin
          ca_key = key(:rsa)
          ca = cert(ca_key, subject: '/CN=TLS Test CA', ca: true)
          leaf_key = key(:ec)
          leaf = cert(leaf_key, subject: '/CN=localhost', issuer: ca, issuer_key: ca_key)
          {ca: ca, leaf: leaf, leaf_key: leaf_key}
        end
      end

      def multi_rdn
        @multi_rdn ||= begin
          k = key(:ec)
          {cert: cert(k, subject: '/C=US/O=TLS Test/CN=localhost', ca: true, serial: 0x0abc), key: k}
        end
      end
    end

    def setup
      @original_socket = OpenSSL::SSL::SSLSocket
      hooked = Class.new(@original_socket) { prepend TLS::Prepend }
      swap_socket(hooked)
      TLS.reset
      NewRelic::Agent.agent.custom_event_aggregator.reset!
      NewRelic::Agent.agent.stubs(:service).returns(stub(:collector => stub(:name => 'collector.example.test')))
    end

    def teardown
      swap_socket(@original_socket)
      TLS.reset
      NewRelic::Agent.agent.custom_event_aggregator.reset!
    end

    def swap_socket(klass)
      OpenSSL::SSL.send(:remove_const, :SSLSocket)
      OpenSSL::SSL.const_set(:SSLSocket, klass)
    end

    def enabled(extra = {}, &block)
      with_config({:'tls_instrumentation.enabled' => true, :host => 'collector.example.test'}.merge(extra), &block)
    end

    def recorded(type)
      NewRelic::Agent.agent.custom_event_aggregator.harvest![1].select { |intrinsics, _| intrinsics['type'] == type }.map(&:last)
    end

    def harvest_by_type
      NewRelic::Agent.agent.custom_event_aggregator.harvest![1].group_by { |intrinsics, _| intrinsics['type'] }
    end

    def chain_ctx
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.cert = Fixtures.chain[:leaf]
      ctx.key = Fixtures.chain[:leaf_key]
      ctx.extra_chain_cert = [Fixtures.chain[:ca]]
      ctx
    end

    def multi_rdn_ctx
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.cert = Fixtures.multi_rdn[:cert]
      ctx.key = Fixtures.multi_rdn[:key]
      ctx
    end

    def with_server(ctx)
      tcp = TCPServer.new('127.0.0.1', 0)
      server = OpenSSL::SSL::SSLServer.new(tcp, ctx)
      worker = Thread.new do
        Thread.current.report_on_exception = false
        loop do
          sock = begin
            server.accept
          rescue StandardError
            next
          end
          begin
            while (line = sock.gets) && line != "\r\n"; end
            sock.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
          rescue StandardError
            nil
          ensure
            sock.close
          end
        end
      end
      yield(tcp.addr[1])
    ensure
      worker&.kill
      tcp&.close
    end

    def trust(cert)
      store = OpenSSL::X509::Store.new
      store.add_cert(cert)
      store
    end

    def https_get(port, cert = Fixtures.chain[:ca])
      http = Net::HTTP.new('localhost', port)
      http.use_ssl = true
      http.cert_store = trust(cert)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.get('/').body
    end

    def client_socket(port, cert, max_version: nil)
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.cert_store = trust(cert)
      ctx.verify_mode = OpenSSL::SSL::VERIFY_PEER
      ctx.min_version = ctx.max_version = max_version if max_version
      ssl = OpenSSL::SSL::SSLSocket.new(TCPSocket.new('127.0.0.1', port), ctx)
      ssl.sync_close = true
      ssl
    end

    def test_net_http_handshake_records_connection_details
      enabled(:entity_guid => 'GUID-1') do
        with_server(chain_ctx) { |port| assert_equal 'ok', https_get(port) }

        conn = recorded(CONNECTION).first

        assert_equal 'localhost', conn['peerHostName']
        assert_kind_of Integer, conn['peerPort']
        assert_match(/\ATLS_/, conn['cipherSuite'])
        assert_equal 'TLSv1.3', conn['protocolVersion']
        assert_equal 'CN=localhost', conn['principalName']
        assert_equal 'ruby', conn['language']
        assert_equal NewRelic::Agent::Hostname.get, conn['host']
        assert_equal 'GUID-1', conn['entityGuid']
        assert_includes TLS::GROUP_NAMES.values, conn['keyExchangeGroup'] if conn.key?('keyExchangeGroup')
      end
    end

    def test_net_http_handshake_records_every_certificate_in_the_chain
      enabled(:entity_guid => 'GUID-1') do
        with_server(chain_ctx) { |port| https_get(port) }
        certs = recorded(CERTIFICATE).sort_by { |c| c['sequence'] }

        assert_equal [0, 1], certs.map { |c| c['sequence'] }
        leaf, ca = certs

        assert_equal 'EC', leaf['keyAlgorithm']
        assert_equal 384, leaf['keySize']
        assert_equal 'CN=TLS Test CA', leaf['issuerName']
        assert_equal 'CN=localhost', leaf['principalName']
        assert_equal 'localhost', leaf['peerHostName']
        assert_equal Fixtures.chain[:leaf].serial.to_i.to_s(16), leaf['serialNumber']
        assert_equal Fixtures.chain[:leaf].not_after.to_i * 1000, leaf['expiresEpochMillis']
        assert_operator leaf['expirationInMillis'], :>, 0
        assert_equal 'sha256WithRSAEncryption', leaf['signatureAlgorithm']
        assert_equal 'GUID-1', leaf['entityGuid']
        assert_equal 'ruby', leaf['language']
        refute leaf.key?('host')
        assert_equal 'RSA', ca['keyAlgorithm']
        assert_equal 3072, ca['keySize']
        assert_equal 'CN=TLS Test CA', ca['principalName']
      end
    end

    def test_multi_rdn_subject_is_rfc2253_and_serial_is_unpadded_lowercase_hex
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert])
          ssl.connect
          ssl.close
        end

        assert_equal 'CN=localhost,O=TLS Test,C=US', recorded(CONNECTION).first['principalName']
        TLS.reset
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert])
          ssl.connect
          ssl.close
        end
        leaf = recorded(CERTIFICATE).first

        assert_equal 'CN=localhost,O=TLS Test,C=US', leaf['principalName']
        assert_equal 'CN=localhost,O=TLS Test,C=US', leaf['issuerName']
        assert_equal 'abc', leaf['serialNumber']
      end
    end

    def test_raw_socket_without_sni_uses_the_remote_address
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert])
          ssl.connect
          ssl.close
        end

        conn = recorded(CONNECTION).first

        assert_equal '127.0.0.1', conn['peerHostName']
        assert_kind_of Integer, conn['peerPort']
      end
    end

    def test_tls12_handshake_records_the_key_exchange_group
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert], max_version: OpenSSL::SSL::TLS1_2_VERSION)
          ssl.connect
          # The openssl gem bundled with Ruby 2.6 returns a bare PKey::PKey here, with no oid or group to name
          @group_exposed = ssl.tmp_key.respond_to?(:oid) || ssl.tmp_key.respond_to?(:group)
          ssl.close
        end

        skip 'This runtime does not expose the TLS 1.2 key exchange group through tmp_key' unless @group_exposed

        conn = recorded(CONNECTION).first

        assert_equal 'TLSv1.2', conn['protocolVersion']
        assert_equal 'x25519', conn['keyExchangeGroup']
      end
    end

    def test_tls12_p256_handshake_records_secp256r1
      ctx = multi_rdn_ctx
      ctx.ecdh_curves = 'prime256v1'
      enabled do
        with_server(ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert], max_version: OpenSSL::SSL::TLS1_2_VERSION)
          ssl.connect
          ssl.close
        end

        conn = recorded(CONNECTION).first

        assert_equal 'TLSv1.2', conn['protocolVersion']
        assert_equal 'secp256r1', conn['keyExchangeGroup']
      end
    end

    def test_key_exchange_group_is_omitted_when_the_runtime_does_not_name_it
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert], max_version: OpenSSL::SSL::TLS1_2_VERSION)
          ssl.stubs(:tmp_key).returns(Object.new)
          ssl.connect
          ssl.close
        end

        conn = recorded(CONNECTION).first

        assert_equal 'TLSv1.2', conn['protocolVersion']
        refute conn.key?('keyExchangeGroup')
      end
    end

    def test_connect_nonblock_records_only_once_the_handshake_completes
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert])
          io = ssl.to_io

          assert_includes %i[wait_readable wait_writable], ssl.connect_nonblock(exception: false)
          assert_empty recorded(CONNECTION)

          loop do
            result = ssl.connect_nonblock(exception: false)
            break if result.equal?(ssl)

            result == :wait_readable ? IO.select([io], nil, nil, 5) : IO.select(nil, [io], nil, 5)
          end
          ssl.close
        end

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_identical_connections_are_deduplicated_within_a_window
      enabled do
        with_server(chain_ctx) { |port| 2.times { https_get(port) } }

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_certificates_are_deduplicated_with_their_connection
      enabled do
        with_server(chain_ctx) { |port| 2.times { https_get(port) } }

        assert_equal 2, recorded(CERTIFICATE).size
      end
    end

    def test_a_new_window_reports_a_repeat_connection_again
      enabled do
        with_server(chain_ctx) do |port|
          https_get(port)
          TLS.instance_variable_set(:@window_started, Process.clock_gettime(Process::CLOCK_MONOTONIC) - TLS::WINDOW_SECONDS - 1)
          https_get(port)

          assert_equal 2, recorded(CONNECTION).size
        end
      end
    end

    def test_repeat_handshake_skips_chain_parsing
      parsed = 0
      counter = Module.new do
        define_method(:peer_cert_chain) do
          parsed += 1
          super()
        end
      end
      OpenSSL::SSL::SSLSocket.prepend(counter)
      enabled do
        with_server(chain_ctx) do |port|
          2.times { https_get(port) }

          assert_equal 1, parsed
        end
      end
    end

    def test_events_are_recorded_straight_into_the_aggregator
      enabled do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_each_event_type_is_capped_at_100_per_hour
      enabled do
        105.times { |i| TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(i), "host#{i}.test")) }
        counts = harvest_by_type

        assert_equal 100, counts[CONNECTION].size
        assert_equal 100, counts[CERTIFICATE].size
      end
    end

    def test_a_full_bucket_stops_new_handshakes_from_being_parsed
      enabled do
        100.times { |i| TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(i), "host#{i}.test")) }
        extra = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(500), 'extra.test')
        extra.expects(:peer_cert_chain).never
        TLS.record_handshake(extra)
      end
    end

    def test_a_failed_parse_is_not_remembered_as_seen
      enabled do
        socket = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'retry.test')
        socket.stubs(:peer_cert_chain).raises(RuntimeError, 'boom').then.returns([Fixtures.multi_rdn[:cert]])
        TLS.record_handshake(socket)
        TLS.record_handshake(socket)

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_long_strings_end_up_capped_at_4095_characters
      enabled do
        TLS.send(:record, CONNECTION, {peerHostName: 'x' * 5000, peerPort: 1})

        assert_equal 4095, recorded(CONNECTION).first['peerHostName'].length
      end
    end

    def test_expiration_is_computed_when_the_event_is_recorded
      enabled do
        TLS.send(:record, CERTIFICATE, {expiresEpochMillis: (Time.now.to_f * 1000).to_i + 60_000})
        attrs = recorded(CERTIFICATE).first

        assert_operator attrs['expirationInMillis'], :<=, 60_000
        assert_operator attrs['expirationInMillis'], :>, 59_000
      end
    end

    def test_entity_guid_is_omitted_when_unknown
      enabled(:entity_guid => nil) do
        TLS.send(:record, CONNECTION, {peerPort: 1})

        refute recorded(CONNECTION).first.key?('entityGuid')
      end
    end

    def test_nothing_is_recorded_when_the_setting_is_off
      with_config(:'tls_instrumentation.enabled' => false) do
        with_server(chain_ctx) { |port| https_get(port) }
      end

      assert_empty recorded(CONNECTION)
      assert_empty recorded(CERTIFICATE)
    end

    def test_nothing_is_recorded_in_high_security_mode
      enabled(:high_security => true) do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_empty recorded(CONNECTION)
        assert_empty recorded(CERTIFICATE)
      end
    end

    def test_nothing_is_recorded_when_custom_events_are_disabled
      enabled(:'custom_insights_events.enabled' => false) do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_empty recorded(CONNECTION)
        assert_empty recorded(CERTIFICATE)
      end
    end

    def test_collector_connections_are_not_recorded
      enabled(:host => 'localhost') do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_empty recorded(CONNECTION)
        assert_empty recorded(CERTIFICATE)
      end
    end

    def test_trace_observer_connections_are_not_recorded
      enabled(:'infinite_tracing.trace_observer.host' => 'localhost') do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_empty recorded(CONNECTION)
      end
    end

    def test_redirected_collector_connections_are_not_recorded
      NewRelic::Agent.agent.stubs(:service).returns(stub(:collector => stub(:name => 'localhost')))
      enabled do
        with_server(chain_ctx) { |port| https_get(port) }

        assert_empty recorded(CONNECTION)
      end
    end

    def test_a_failure_while_describing_a_handshake_does_not_break_the_connection
      TLS.stubs(:describe).raises(RuntimeError, 'boom')
      enabled do
        with_server(chain_ctx) { |port| assert_equal 'ok', https_get(port) }
      end

      assert_empty recorded(CONNECTION)
    end

    def test_a_describe_failure_is_logged_once_at_debug
      TLS.stubs(:describe).raises(RuntimeError, 'boom')
      logger = stub_everything
      logger.expects(:log_once).with(:debug, :tls_instrumentation_record_failed, includes('boom'))
      NewRelic::Agent.stubs(:logger).returns(logger)

      enabled do
        assert_nil TLS.record_handshake(Object.new)
      end
    end

    def test_a_failure_while_recording_into_the_aggregator_does_not_break_the_connection
      NewRelic::Agent.agent.custom_event_aggregator.stubs(:record).raises(RuntimeError, 'down')
      enabled do
        with_server(chain_ctx) { |port| assert_equal 'ok', https_get(port) }
      end
    end

    def never_logging
      logger = stub_everything
      logger.expects(:log_once).never
      NewRelic::Agent.stubs(:logger).returns(logger)
    end

    def test_a_deduplicated_handshake_is_skipped_without_logging
      never_logging
      enabled do
        socket = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test')
        3.times { TLS.record_handshake(socket) }

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_the_agents_own_host_is_skipped_without_logging
      never_logging
      enabled do
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'collector.example.test'))

        assert_empty recorded(CONNECTION)
      end
    end

    def test_spent_budgets_are_skipped_without_logging_or_parsing
      never_logging
      enabled do
        TLS.instance_variable_set(:@window_started, Process.clock_gettime(Process::CLOCK_MONOTONIC))
        counts = TLS.instance_variable_get(:@counts)
        counts[CONNECTION] = counts[CERTIFICATE] = TLS::MAX_EVENTS_PER_TYPE
        socket = stub
        socket.expects(:peer_cert).never
        socket.expects(:to_io).never

        assert_nil TLS.record_handshake(socket)
        assert_empty harvest_by_type
      end
    end

    def test_a_socket_without_a_peer_certificate_is_ignored
      enabled do
        socket = stub(:peer_cert => nil)

        assert_nil TLS.record_handshake(socket)
      end
    end

    FakeIO = Struct.new(:port) do
      def remote_address
        Struct.new(:ip_address, :ip_port).new('10.0.0.1', port)
      end
    end

    FakeSocket = Struct.new(:peer_cert, :io, :hostname) do
      def peer_cert_chain
        [peer_cert]
      end

      def to_io
        io
      end

      def cipher
        ['TLS_AES_256_GCM_SHA384', 'TLSv1.3', 256, 256]
      end

      def ssl_version
        'TLSv1.3'
      end

      def tmp_key
        nil
      end
    end

    def test_an_unreadable_remote_address_omits_the_port_but_keeps_the_event
      enabled do
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], Object.new, 'example.test'))

        conn = recorded(CONNECTION).first

        assert_equal 'example.test', conn['peerHostName']
        refute conn.key?('peerPort')
      end
    end

    def test_the_remote_ip_is_not_resolved_when_sni_names_the_peer
      remote = mock
      remote.expects(:ip_port).returns(443)
      remote.expects(:ip_address).never
      io = stub(:remote_address => remote)

      enabled do
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], io, 'example.test'))

        conn = recorded(CONNECTION).first

        assert_equal 'example.test', conn['peerHostName']
        assert_equal 443, conn['peerPort']
      end
    end

    EdKey = Struct.new(:oid)

    # openssl gem 2.1 (Ruby 2.6) has no PKey.generate_key or Ed25519 support, so use a stand-in with the same #oid
    def edwards_key(name)
      OpenSSL::PKey.respond_to?(:generate_key) ? OpenSSL::PKey.generate_key(name) : EdKey.new(name)
    end

    def test_key_algorithm_names
      assert_equal 'Ed25519', TLS.send(:key_algorithm, edwards_key('ED25519'))
      assert_equal 'Ed448', TLS.send(:key_algorithm, edwards_key('ED448'))
      assert_equal 'DSA', TLS.send(:key_algorithm, OpenSSL::PKey::DSA.allocate)
      assert_nil TLS.send(:key_size, edwards_key('ED25519'))
    end

    def test_signature_algorithm_maps_oids_to_long_names
      ec_key = Fixtures.key(:ec)
      cert = Fixtures.cert(ec_key, subject: '/CN=x')

      assert_equal 'ecdsa-with-SHA256', TLS.send(:signature_algorithm, cert)
      assert_equal 'sha256WithRSAEncryption', TLS.send(:signature_algorithm, Fixtures.chain[:ca])
    end

    def test_cipher_suite_uses_iana_names_and_falls_back_to_the_runtime_name
      assert_equal 'TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384', TLS.send(:cipher_suite, 'ECDHE-RSA-AES256-SHA384')
      assert_equal 'TLS_AES_256_GCM_SHA384', TLS.send(:cipher_suite, 'TLS_AES_256_GCM_SHA384')
      assert_equal 'UNKNOWN-SUITE', TLS.send(:cipher_suite, 'UNKNOWN-SUITE')
    end

    def test_reset_clears_dedup_state
      enabled do
        socket = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test')
        TLS.record_handshake(socket)
        TLS.reset
        TLS.record_handshake(socket)

        assert_equal 2, recorded(CONNECTION).size
      end
    end

    def test_the_after_fork_event_resets_dedup_state_in_the_child
      enabled do
        socket = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test')
        TLS.record_handshake(socket)
        reader, writer = IO.pipe
        pid = fork do
          reader.close
          events = NewRelic::Agent::EventListener.new
          TLS.subscribe(events)
          events.notify(:after_fork)
          writer.write(TLS.instance_variable_get(:@seen).size)
          exit!(0)
        end
        writer.close
        child_seen = reader.read
        Process.wait(pid)

        assert_equal '0', child_seen
        assert_equal 1, TLS.instance_variable_get(:@seen).size
      end
    end

    def test_key_exchange_groups_use_iana_names
      {'prime256v1' => 'secp256r1', 'secp384r1' => 'secp384r1', 'X25519' => 'x25519', 'X448' => 'x448',
       'X25519MLKEM768' => 'X25519MLKEM768', 'bogus' => nil}.each do |runtime, iana|
        key = stub(:oid => runtime)

        assert_equal iana, TLS.send(:key_exchange_group, stub(:tmp_key => key)), runtime
      end
      ec = stub(:group => stub(:curve_name => 'prime256v1'))

      assert_equal 'secp256r1', TLS.send(:key_exchange_group, stub(:tmp_key => ec))
      assert_nil TLS.send(:key_exchange_group, stub(:tmp_key => nil))
    end

    GOLDEN = File.expand_path('../tls_golden_dn_cert.pem', __FILE__)
    GOLDEN_NAME = "OU=Dept+CN=localhost,O=Caf\u00E9,emailAddress=a@x.test,C=US"

    def test_golden_certificate_name_is_exact
      cert = OpenSSL::X509::Certificate.new(File.read(GOLDEN))

      assert_equal GOLDEN_NAME, TLS.send(:distinguished_name, cert.subject)
      assert_equal Encoding::UTF_8, TLS.send(:distinguished_name, cert.subject).encoding
    end

    def test_golden_certificate_name_is_recorded_as_principal_name
      enabled do
        TLS.record_handshake(FakeSocket.new(OpenSSL::X509::Certificate.new(File.read(GOLDEN)), FakeIO.new(1), 'g.test'))

        assert_equal GOLDEN_NAME, recorded(CONNECTION).first['principalName']
      end
    end

    def test_latin1_t61_string_is_decoded_as_iso_8859_1
      name = OpenSSL::X509::Name.new([['CN', "caf\xE9".b, OpenSSL::ASN1::T61STRING]])
      result = TLS.send(:distinguished_name, name)

      assert_equal "CN=caf\u00E9", result
      assert_equal Encoding::UTF_8, result.encoding
    end

    def test_a_certificate_with_a_latin1_t61_subject_is_recorded
      enabled do
        name = OpenSSL::X509::Name.new([['CN', "caf\xE9".b, OpenSSL::ASN1::T61STRING]])
        key = Fixtures.key(:ec)
        cert = Fixtures.cert(key, subject: '/CN=x')
        cert.subject = name
        cert.sign(key, OpenSSL::Digest.new('SHA256'))
        TLS.record_handshake(FakeSocket.new(cert, FakeIO.new(1), 'latin.test'))

        assert_equal "CN=caf\u00E9", recorded(CONNECTION).first['principalName']
      end
    end

    def test_invalid_utf8_in_other_string_types_is_scrubbed
      node = OpenSSL::ASN1::UTF8String.new('ok')
      node.stubs(:value).returns("a\xFFb".b)

      assert_equal "a\uFFFDb", TLS.send(:escape_value, TLS.send(:attribute_value, node))
    end

    def test_unlisted_attributes_are_written_as_dotted_oids_and_values_are_escaped
      name = OpenSSL::X509::Name.new([['CN', 'a,b'], ['title', 'Boss']])

      assert_equal '2.5.4.12=Boss,CN=a\\,b', TLS.send(:distinguished_name, name)
    end

    def test_connection_events_continue_when_the_certificate_budget_is_used_up
      enabled do
        TLS.instance_variable_set(:@window_started, Process.clock_gettime(Process::CLOCK_MONOTONIC))
        TLS.instance_variable_get(:@counts)[CERTIFICATE] = TLS::MAX_EVENTS_PER_TYPE
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test'))
        events = harvest_by_type

        assert_equal 1, events[CONNECTION].size
        assert_nil events[CERTIFICATE]
      end
    end

    def test_certificate_events_continue_when_the_connection_budget_is_used_up
      enabled do
        TLS.instance_variable_set(:@window_started, Process.clock_gettime(Process::CLOCK_MONOTONIC))
        TLS.instance_variable_get(:@counts)[CONNECTION] = TLS::MAX_EVENTS_PER_TYPE
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test'))
        events = harvest_by_type

        assert_nil events[CONNECTION]
        assert_equal 1, events[CERTIFICATE].size
      end
    end

    def test_concurrent_identical_handshakes_record_once
      enabled do
        socket = FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(1), 'a.test')
        Array.new(8) { Thread.new { TLS.record_handshake(socket) } }.each(&:join)

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_a_connection_without_sni_falls_back_to_the_remote_ip
      enabled do
        TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(443), nil))

        assert_equal '10.0.0.1', recorded(CONNECTION).first['peerHostName']
      end
    end

    def test_instrumentation_is_not_installed_when_the_setting_is_off
      fake = Class.new
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => false) { DependencyDetection.detect! }
      end

      refute_includes fake.ancestors, TLS::Prepend
    end

    def test_instrumentation_is_not_installed_in_high_security_mode
      fake = Class.new
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => true, :high_security => true) { DependencyDetection.detect! }
      end

      refute_includes fake.ancestors, TLS::Prepend
    end

    def test_instrumentation_is_installed_when_the_setting_is_on
      fake = Class.new
      TLS.expects(:subscribe).with(NewRelic::Agent.instance.events)
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => true) { DependencyDetection.detect! }
      end

      assert_includes fake.ancestors, TLS::Prepend
    end

    def test_instrumentation_prepends_by_default
      fake = Class.new
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => true) { DependencyDetection.detect! }
      end

      assert_includes fake.ancestors, TLS::Prepend
      refute_includes fake.instance_methods, :connect_with_new_relic
    end

    def test_instrumentation_chains_when_configured
      fake = Class.new { def connect; end; def connect_nonblock(*); end }
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => true, :'instrumentation.tls' => 'chain') { DependencyDetection.detect! }
      end

      refute_includes fake.ancestors, TLS::Prepend
      assert_includes fake.instance_methods, :connect_with_new_relic
      assert_includes fake.instance_methods, :connect_nonblock_with_new_relic
    end

    def test_instrumentation_is_not_installed_when_instrumentation_tls_is_disabled
      fake = Class.new
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => true, :'instrumentation.tls' => 'disabled') { DependencyDetection.detect! }
      end

      refute_includes fake.ancestors, TLS::Prepend
    end

    def test_instrumentation_tls_does_not_enable_the_instrumentation
      fake = Class.new { def connect; end; def connect_nonblock(*); end }
      with_isolated_dependencies(fake) do
        with_config(:'tls_instrumentation.enabled' => false, :'instrumentation.tls' => 'chain') { DependencyDetection.detect! }
      end

      refute_includes fake.instance_methods, :connect_with_new_relic
    end

    def test_chained_handshake_records
      swap_socket(chained_socket)
      enabled do
        with_server(chain_ctx) { |port| assert_equal 'ok', https_get(port) }

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_chained_connect_nonblock_records_only_once_the_handshake_completes
      swap_socket(chained_socket)
      enabled do
        with_server(multi_rdn_ctx) do |port|
          ssl = client_socket(port, Fixtures.multi_rdn[:cert])
          ssl.connect_nonblock(exception: false) until ssl.connect_nonblock(exception: false).equal?(ssl)
          ssl.close
        end

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_a_library_alias_chaining_after_the_chain_instrumentation_does_not_recurse
      socket = chained_socket
      socket.class_eval do
        alias_method(:connect_without_other, :connect)
        def connect(*args)
          connect_without_other(*args)
        end

        alias_method(:connect_nonblock_without_other, :connect_nonblock)
        def connect_nonblock(*args, **kwargs)
          connect_nonblock_without_other(*args, **kwargs)
        end
      end
      swap_socket(socket)
      enabled do
        with_server(chain_ctx) { |port| assert_equal 'ok', https_get(port) }

        assert_equal 1, recorded(CONNECTION).size
      end
    end

    def test_a_non_main_ractor_is_skipped_before_any_agent_state_is_touched
      skip 'Ractor requires Ruby 3.0' unless defined?(Ractor)

      Ractor.stubs(:current).returns(Object.new)
      NewRelic::Agent.expects(:config).never
      NewRelic::Agent.expects(:logger).never
      TLS.expects(:describe).never

      assert_nil TLS.record_handshake(FakeSocket.new(Fixtures.multi_rdn[:cert], FakeIO.new(443), 'example.test'))
    end

    private

    def chained_socket
      chained = Class.new(@original_socket)
      TLS::Chain.instrument!(chained)
      chained
    end

    def with_isolated_dependencies(fake_socket)
      original = DependencyDetection.instance_variable_get(:@items)
      DependencyDetection.instance_variable_set(:@items, [])
      # reset_cache keeps the :unsatisfied/:prepend/:chain values that dependency detection wrote into the cache
      NewRelic::Agent.config.send(:new_cache)
      OpenSSL::SSL.stub_const(:SSLSocket, fake_socket) do
        load(TLS_FILE)
        yield
      end
    ensure
      DependencyDetection.instance_variable_set(:@items, original)
      NewRelic::Agent.config.send(:new_cache)
    end
  end
end
