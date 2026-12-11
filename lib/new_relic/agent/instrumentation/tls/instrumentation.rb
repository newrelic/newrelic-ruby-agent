# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require 'openssl'
require 'new_relic/agent/hostname'

module NewRelic::Agent::Instrumentation
  module TLS
    LANGUAGE = 'ruby'
    MAX_STRING = 4096
    MAX_EVENTS_PER_TYPE = 100
    CONNECTION_EVENT = 'SSLConnectionDetails'
    CERTIFICATE_EVENT = 'SSLPeerCertificate'
    KEY_NAMES = {'ED25519' => 'Ed25519', 'ED448' => 'Ed448'}.freeze
    SIGNATURE_NAMES = {
      '1.2.840.113549.1.1.5' => 'sha1WithRSAEncryption',
      '1.2.840.113549.1.1.11' => 'sha256WithRSAEncryption',
      '1.2.840.113549.1.1.12' => 'sha384WithRSAEncryption',
      '1.2.840.113549.1.1.13' => 'sha512WithRSAEncryption',
      '1.2.840.113549.1.1.10' => 'rsassaPss',
      '1.2.840.10045.4.3.2' => 'ecdsa-with-SHA256',
      '1.2.840.10045.4.3.3' => 'ecdsa-with-SHA384',
      '1.2.840.10045.4.3.4' => 'ecdsa-with-SHA512',
      '1.3.101.112' => 'ED25519',
      '1.3.101.113' => 'ED448'
    }.freeze
    IANA_CIPHER_NAMES = {
      'ECDHE-ECDSA-AES128-GCM-SHA256' => 'TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256',
      'ECDHE-ECDSA-AES256-GCM-SHA384' => 'TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384',
      'ECDHE-RSA-AES128-GCM-SHA256' => 'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256',
      'ECDHE-RSA-AES256-GCM-SHA384' => 'TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384',
      'ECDHE-ECDSA-CHACHA20-POLY1305' => 'TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256',
      'ECDHE-RSA-CHACHA20-POLY1305' => 'TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256',
      'DHE-RSA-AES128-GCM-SHA256' => 'TLS_DHE_RSA_WITH_AES_128_GCM_SHA256',
      'DHE-RSA-AES256-GCM-SHA384' => 'TLS_DHE_RSA_WITH_AES_256_GCM_SHA384',
      'DHE-RSA-CHACHA20-POLY1305' => 'TLS_DHE_RSA_WITH_CHACHA20_POLY1305_SHA256',
      'AES128-GCM-SHA256' => 'TLS_RSA_WITH_AES_128_GCM_SHA256',
      'AES256-GCM-SHA384' => 'TLS_RSA_WITH_AES_256_GCM_SHA384',
      'ECDHE-ECDSA-AES128-SHA256' => 'TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA256',
      'ECDHE-ECDSA-AES256-SHA384' => 'TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA384',
      'ECDHE-RSA-AES128-SHA256' => 'TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA256',
      'ECDHE-RSA-AES256-SHA384' => 'TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA384',
      'DHE-RSA-AES128-SHA256' => 'TLS_DHE_RSA_WITH_AES_128_CBC_SHA256',
      'DHE-RSA-AES256-SHA256' => 'TLS_DHE_RSA_WITH_AES_256_CBC_SHA256',
      'AES128-SHA256' => 'TLS_RSA_WITH_AES_128_CBC_SHA256',
      'AES256-SHA256' => 'TLS_RSA_WITH_AES_256_CBC_SHA256',
      'ECDHE-ECDSA-AES128-SHA' => 'TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA',
      'ECDHE-ECDSA-AES256-SHA' => 'TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA',
      'ECDHE-RSA-AES128-SHA' => 'TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA',
      'ECDHE-RSA-AES256-SHA' => 'TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA',
      'DHE-RSA-AES128-SHA' => 'TLS_DHE_RSA_WITH_AES_128_CBC_SHA',
      'DHE-RSA-AES256-SHA' => 'TLS_DHE_RSA_WITH_AES_256_CBC_SHA',
      'AES128-SHA' => 'TLS_RSA_WITH_AES_128_CBC_SHA',
      'AES256-SHA' => 'TLS_RSA_WITH_AES_256_CBC_SHA',
      'ECDHE-RSA-DES-CBC3-SHA' => 'TLS_ECDHE_RSA_WITH_3DES_EDE_CBC_SHA',
      'DES-CBC3-SHA' => 'TLS_RSA_WITH_3DES_EDE_CBC_SHA'
    }.freeze

    WINDOW_SECONDS = 3600
    GROUP_NAMES = {
      'prime256v1' => 'secp256r1',
      'secp256r1' => 'secp256r1',
      'secp384r1' => 'secp384r1',
      'secp521r1' => 'secp521r1',
      'X25519' => 'x25519',
      'x25519' => 'x25519',
      'X448' => 'x448',
      'x448' => 'x448',
      'X25519MLKEM768' => 'X25519MLKEM768',
      'SecP256r1MLKEM768' => 'SecP256r1MLKEM768',
      'SecP384r1MLKEM1024' => 'SecP384r1MLKEM1024'
    }.freeze
    ATTRIBUTE_NAMES = {
      '2.5.4.3' => 'CN',
      '2.5.4.7' => 'L',
      '2.5.4.8' => 'ST',
      '2.5.4.10' => 'O',
      '2.5.4.11' => 'OU',
      '2.5.4.6' => 'C',
      '2.5.4.9' => 'STREET',
      '0.9.2342.19200300.100.1.25' => 'DC',
      '0.9.2342.19200300.100.1.1' => 'UID',
      '1.2.840.113549.1.9.1' => 'emailAddress',
      '2.5.4.5' => 'serialNumber',
      '1.3.6.1.4.1.311.60.2.1.3' => 'jurisdictionC',
      '1.3.6.1.4.1.311.60.2.1.2' => 'jurisdictionST',
      '1.3.6.1.4.1.311.60.2.1.1' => 'jurisdictionL',
      '2.5.4.15' => 'businessCategory',
      '2.5.4.17' => 'postalCode'
    }.freeze

    @mutex = Mutex.new
    @seen = {}
    @counts = Hash.new(0)
    @window_started = nil

    LOAD_RACTOR = defined?(Ractor) ? Ractor.current : nil

    class << self
      def subscribe(events)
        events.subscribe(:after_fork) { reset }
      end

      def reset
        @mutex.synchronize do
          @seen = {}
          @counts = Hash.new(0)
          @window_started = nil
        end
      end

      def record_handshake(socket)
        return if non_main_ractor?
        return unless recording_enabled?

        described = describe(socket)
        return unless described

        connection, certificates = described
        record(CONNECTION_EVENT, connection) if connection
        certificates.each { |attrs| record(CERTIFICATE_EVENT, attrs) }
        nil
      rescue StandardError => e
        NewRelic::Agent.logger.log_once(:debug, :tls_instrumentation_record_failed,
          "TLS instrumentation could not record a handshake: #{e.class}: #{e.message}")
        nil
      end

      private

      # Module state and NewRelic::Agent.logger are unreachable from a non-main Ractor, so even the rescue below would
      # raise. This file loads in the main Ractor, so LOAD_RACTOR is the main one on every Ruby that has Ractor.
      def non_main_ractor?
        !LOAD_RACTOR.nil? && !Ractor.current.equal?(LOAD_RACTOR)
      end

      def recording_enabled?
        config = NewRelic::Agent.config
        config[:'tls_instrumentation.enabled'] &&
          config[:'custom_insights_events.enabled'] &&
          !config[:high_security]
      end

      def record(type, attrs)
        attrs = attrs.transform_values { |value| value.is_a?(String) ? value[0, MAX_STRING] : value }
        attrs[:host] = NewRelic::Agent::Hostname.get if type == CONNECTION_EVENT
        guid = NewRelic::Agent.config[:entity_guid]
        attrs[:entityGuid] = guid if guid
        if attrs.key?(:expiresEpochMillis)
          attrs[:expirationInMillis] = attrs[:expiresEpochMillis] - (Time.now.to_f * 1000).to_i
        end
        NewRelic::Agent.agent.custom_event_aggregator.record(type, attrs)
      end

      def describe(socket)
        return if budgets_spent?

        leaf = socket.peer_cert
        return unless leaf

        remote = remote_address(socket)
        port = remote_part(remote, :ip_port)
        host = socket.hostname || remote_part(remote, :ip_address)
        return if agent_host?(host)

        cipher = socket.cipher&.first
        key = [host, port, socket.ssl_version, cipher, OpenSSL::Digest::SHA256.digest(leaf.to_der)]
        budget = claim(key)
        return unless budget

        begin
          connection = budget[:connection] && connection_attributes(socket, leaf, host, port, cipher)
          certificates = budget[:certificate] ? chain_attributes(socket, leaf, host, port) : []
          [connection, trim_certificates(certificates)]
        rescue StandardError
          release(key, budget)
          raise
        end
      end

      def connection_attributes(socket, leaf, host, port, cipher)
        {
          peerHostName: host,
          peerPort: port,
          cipherSuite: cipher_suite(cipher),
          protocolVersion: socket.ssl_version,
          principalName: distinguished_name(leaf.subject),
          keyExchangeGroup: key_exchange_group(socket),
          language: LANGUAGE
        }.compact
      end

      def chain_attributes(socket, leaf, host, port)
        chain = socket.peer_cert_chain || [leaf]
        chain.each_with_index.map { |cert, sequence| certificate_attributes(cert, sequence, host, port) }
      end

      def certificate_attributes(cert, sequence, host, port)
        key = cert.public_key
        {
          peerHostName: host,
          peerPort: port,
          sequence: sequence,
          principalName: distinguished_name(cert.subject),
          issuerName: distinguished_name(cert.issuer),
          serialNumber: cert.serial.to_i.to_s(16),
          expiresEpochMillis: (cert.not_after.to_f * 1000).to_i,
          keyAlgorithm: key_algorithm(key),
          keySize: key_size(key),
          signatureAlgorithm: signature_algorithm(cert),
          language: LANGUAGE
        }.compact
      end

      def agent_host?(host)
        return false unless host

        config = NewRelic::Agent.config
        host == config[:host] || host == config[:'infinite_tracing.trace_observer.host'] ||
          host == redirected_collector_name
      end

      def redirected_collector_name
        service = NewRelic::Agent.agent&.service
        service&.collector&.name
      end

      def claim(key)
        @mutex.synchronize do
          roll_window
          return if @seen.key?(key)

          budget = {
            connection: @counts[CONNECTION_EVENT] < MAX_EVENTS_PER_TYPE,
            certificate: @counts[CERTIFICATE_EVENT] < MAX_EVENTS_PER_TYPE
          }
          return unless budget.value?(true)

          @seen[key] = true
          @counts[CONNECTION_EVENT] += 1 if budget[:connection]
          budget
        end
      end

      def budgets_spent?
        @mutex.synchronize do
          roll_window
          @counts[CONNECTION_EVENT] >= MAX_EVENTS_PER_TYPE && @counts[CERTIFICATE_EVENT] >= MAX_EVENTS_PER_TYPE
        end
      end

      def release(key, budget)
        @mutex.synchronize do
          @seen.delete(key)
          @counts[CONNECTION_EVENT] -= 1 if budget[:connection] && @counts[CONNECTION_EVENT] > 0
        end
      end

      def trim_certificates(certificates)
        @mutex.synchronize do
          certificates = certificates.first(MAX_EVENTS_PER_TYPE - @counts[CERTIFICATE_EVENT])
          @counts[CERTIFICATE_EVENT] += certificates.size
          certificates
        end
      end

      def roll_window
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        return if @window_started && now - @window_started < WINDOW_SECONDS

        @window_started = now
        @seen = {}
        @counts = Hash.new(0)
      end

      def cipher_suite(name)
        IANA_CIPHER_NAMES.fetch(name, name)
      end

      def signature_algorithm(cert)
        oid = OpenSSL::ASN1.decode(cert.to_der).value[1].value[0].oid
        SIGNATURE_NAMES.fetch(oid, oid)
      rescue StandardError
        nil
      end

      def remote_address(socket)
        socket.to_io.remote_address
      rescue StandardError
        nil
      end

      # ip_address runs getnameinfo (about 20 us per call), ip_port does not, so read the address only when needed.
      def remote_part(remote, reader)
        remote&.public_send(reader)
      rescue StandardError
        nil
      end

      def distinguished_name(name)
        rdns = OpenSSL::ASN1.decode(name.to_der).value
        rdns.reverse.map { |rdn| rdn.value.map { |pair| attribute_string(pair) }.join('+') }.join(',')
      end

      def attribute_string(pair)
        oid = pair.value[0].oid
        "#{ATTRIBUTE_NAMES.fetch(oid, oid)}=#{escape_value(attribute_value(pair.value[1]))}"
      end

      def attribute_value(node)
        value = node.value
        case node.tag
        when OpenSSL::ASN1::BMPSTRING then transcode(value, Encoding::UTF_16BE)
        when 28 then transcode(value, Encoding::UTF_32BE)
        when OpenSSL::ASN1::T61STRING then transcode(value, Encoding::ISO_8859_1)
        else value.dup.force_encoding(Encoding::UTF_8).scrub
        end
      end

      def transcode(value, encoding)
        value.dup.force_encoding(encoding).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end

      def escape_value(value)
        escaped = value.gsub(/[,+"\\<>;]/) { |char| "\\#{char}" }
        escaped = escaped.gsub(/[\x00-\x1f\x7f]/) { |char| format('\\%02X', char.ord) }
        escaped = "\\#{escaped}" if escaped.start_with?('#', ' ')
        escaped = "#{escaped[0...-1]}\\ " if escaped.end_with?(' ') && escaped.length > 1
        escaped
      end

      def key_exchange_group(socket)
        key = socket.tmp_key
        name = key.respond_to?(:group) ? key.group.curve_name : (key.oid if key.respond_to?(:oid))
        GROUP_NAMES[name]
      rescue StandardError
        nil
      end

      def key_algorithm(key)
        case key
        when OpenSSL::PKey::RSA then 'RSA'
        when OpenSSL::PKey::EC then 'EC'
        when OpenSSL::PKey::DSA then 'DSA'
        else
          oid = key.respond_to?(:oid) ? key.oid : nil
          KEY_NAMES.fetch(oid) { oid || key.class.name }
        end
      end

      def key_size(key)
        case key
        when OpenSSL::PKey::RSA then key.n.num_bits
        when OpenSSL::PKey::EC then key.group.degree
        end
      end
    end
  end
end
