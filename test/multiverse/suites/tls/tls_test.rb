# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require 'net/http'
require 'openssl'
require 'socket'
require 'excon'
require 'httpclient'

class TLSInstrumentationTest < Minitest::Test
  def setup
    NewRelic::Agent::Instrumentation::TLS.reset
    NewRelic::Agent.agent.custom_event_aggregator.reset!
    key = OpenSSL::PKey::EC.generate('secp384r1')
    @cert = OpenSSL::X509::Certificate.new
    @cert.version = 2
    @cert.serial = 0x0abc
    @cert.subject = @cert.issuer = OpenSSL::X509::Name.parse('/C=US/O=Multiverse/CN=localhost')
    @cert.public_key = key
    @cert.not_before = Time.now - 60
    @cert.not_after = Time.now + 86_400
    @cert.sign(key, OpenSSL::Digest.new('SHA256'))
    ctx = OpenSSL::SSL::SSLContext.new
    ctx.cert = @cert
    ctx.key = key
    @tcp = TCPServer.new('127.0.0.1', 0)
    @port = @tcp.addr[1]
    server = OpenSSL::SSL::SSLServer.new(@tcp, ctx)
    @worker = Thread.new { serve(server) }
  end

  def teardown
    @worker.kill
    @tcp.close
  end

  def serve(server)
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

  def harvested
    NewRelic::Agent.agent.custom_event_aggregator.harvest![1].group_by { |i, _| i['type'] }.transform_values { |v| v.map(&:last) }
  end

  def assert_inventoried
    events = harvested
    conn = events['SSLConnectionDetails']
    certs = events['SSLPeerCertificate']

    assert_equal 1, conn.size
    assert_equal '127.0.0.1', conn.first['peerHostName']
    assert_equal @port, conn.first['peerPort']
    assert_equal 'ruby', conn.first['language']
    assert_equal 1, certs.size
    assert_equal 'abc', certs.first['serialNumber']
    assert_equal 'EC', certs.first['keyAlgorithm']
    assert_equal 384, certs.first['keySize']
  end

  def test_net_http
    http = Net::HTTP.new('127.0.0.1', @port)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_NONE

    assert_equal 'ok', http.get('/').body
    assert_inventoried
  end

  def test_httpclient
    client = HTTPClient.new
    client.ssl_config.verify_mode = OpenSSL::SSL::VERIFY_NONE

    assert_equal 'ok', client.get_content("https://127.0.0.1:#{@port}/")
    assert_inventoried
  end

  def test_excon
    assert_equal 'ok', Excon.get("https://127.0.0.1:#{@port}/", ssl_verify_peer: false).body
    assert_inventoried
  end

  def test_the_configured_method_installed_the_hook
    hooked = OpenSSL::SSL::SSLSocket.instance_method(:connect)

    if $instrumentation_method.to_s == 'chain'
      assert_equal :connect_with_new_relic, hooked.original_name
    else
      assert_equal NewRelic::Agent::Instrumentation::TLS::Prepend, hooked.owner
    end
  end

  # Alias-chaining over a prepended hook recurses forever, which is why instrumentation.tls has a chain mode.
  if $instrumentation_method.to_s == 'chain'
    def test_a_library_alias_chaining_after_the_agent_does_not_recurse
      socket = OpenSSL::SSL::SSLSocket
      socket.class_eval do
        alias_method(:connect_without_other_library, :connect)
        def connect(*args)
          connect_without_other_library(*args)
        end

        alias_method(:connect_nonblock_without_other_library, :connect_nonblock)
        def connect_nonblock(*args, **kwargs)
          connect_nonblock_without_other_library(*args, **kwargs)
        end
      end
      http = Net::HTTP.new('127.0.0.1', @port)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_NONE

      assert_equal 'ok', http.get('/').body
      assert_inventoried
    ensure
      socket.class_eval do
        alias_method(:connect, :connect_without_other_library)
        alias_method(:connect_nonblock, :connect_nonblock_without_other_library)
      end
    end
  end

  FakeSocket = Struct.new(:peer_cert) do
    def peer_cert_chain
      [peer_cert]
    end

    def hostname
      'golden.test'
    end

    def to_io
      nil
    end

    def cipher
      ['TLS_AES_256_GCM_SHA384']
    end

    def ssl_version
      'TLSv1.3'
    end

    def tmp_key
      nil
    end
  end

  def test_golden_certificate_principal_name
    cert = OpenSSL::X509::Certificate.new(File.read(File.expand_path('../golden-dn-cert.pem', __FILE__)))
    NewRelic::Agent::Instrumentation::TLS.record_handshake(FakeSocket.new(cert))

    assert_equal "OU=Dept+CN=localhost,O=Caf\u00E9,emailAddress=a@x.test,C=US",
      harvested['SSLConnectionDetails'].first['principalName']
  end
end
