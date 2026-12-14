# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative 'instrumentation'

module NewRelic::Agent::Instrumentation
  module TLS
    module Prepend
      def connect
        result = super
        NewRelic::Agent::Instrumentation::TLS.record_handshake(self)
        result
      end

      def connect_nonblock(*args, **kwargs)
        result = super
        NewRelic::Agent::Instrumentation::TLS.record_handshake(self) if result.equal?(self)
        result
      end
    end
  end
end
