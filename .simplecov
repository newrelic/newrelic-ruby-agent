# frozen_string_literal: true

require 'securerandom'

if ENV['CI']
  random = SecureRandom.uuid
  SimpleCov.command_name(random)
  SimpleCov.coverage_dir("coverage_#{random}")
end

SimpleCov.configure do
  # enable_coverage(:branch)
  SimpleCov.root(File.join(File.dirname(__FILE__), '/lib'))
  # SimpleCov versions older than 1.0 don't support `cover`
  if SimpleCov.respond_to?(:cover)
    cover('**/*.rb')
  else
    track_files('**/*.rb')
  end
  formatter(SimpleCov::Formatter::SimpleFormatter) if ENV['CI']
end
