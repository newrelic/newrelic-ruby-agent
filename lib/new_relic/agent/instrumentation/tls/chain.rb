# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative 'instrumentation'

module NewRelic::Agent::Instrumentation
  module TLS
    module Chain
      def self.instrument!(target = OpenSSL::SSL::SSLSocket)
        target.class_eval do
          def connect_with_new_relic
            result = connect_without_new_relic
            NewRelic::Agent::Instrumentation::TLS.record_handshake(self)
            result
          end

          def connect_nonblock_with_new_relic(*args, **kwargs)
            result = connect_nonblock_without_new_relic(*args, **kwargs)
            NewRelic::Agent::Instrumentation::TLS.record_handshake(self) if result.equal?(self)
            result
          end

          alias_method(:connect_without_new_relic, :connect)
          alias_method(:connect, :connect_with_new_relic)

          alias_method(:connect_nonblock_without_new_relic, :connect_nonblock)
          alias_method(:connect_nonblock, :connect_nonblock_with_new_relic)
        end
      end
    end
  end
end
