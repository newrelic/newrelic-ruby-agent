# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative 'tls/chain'
require_relative 'tls/instrumentation'
require_relative 'tls/prepend'

DependencyDetection.defer do
  # tls_instrumentation.enabled is the on/off switch (default false). instrumentation.tls picks prepend or chain, and
  # disabled also turns the hook off, like the other instrumentation.<name> settings.
  named :tls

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
    if use_prepend?
      prepend_instrument OpenSSL::SSL::SSLSocket, NewRelic::Agent::Instrumentation::TLS::Prepend
    else
      chain_instrument NewRelic::Agent::Instrumentation::TLS::Chain
    end
    NewRelic::Agent::Instrumentation::TLS.subscribe(NewRelic::Agent.instance.events)
  end
end
