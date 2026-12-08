# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative 'tls/instrumentation'
require_relative 'tls/prepend'

DependencyDetection.defer do
  # Set directly: +named+ would require an instrumentation.tls setting, and tls_instrumentation.enabled is the toggle.
  @name = :tls

  depends_on do
    NewRelic::Agent.config[:'tls_instrumentation.enabled'] &&
      !NewRelic::Agent.config[:high_security] &&
      begin
        require 'openssl'
        defined?(OpenSSL::SSL::SSLSocket)
      rescue LoadError
        false
      end
  end

  executes do
    prepend_instrument OpenSSL::SSL::SSLSocket, NewRelic::Agent::Instrumentation::TLS::Prepend
    NewRelic::Agent::Instrumentation::TLS.subscribe(NewRelic::Agent.instance.events)
  end
end
