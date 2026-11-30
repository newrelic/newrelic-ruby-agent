# This file is distributed under New Relic's license terms.
# See https://github.com/newrelic/newrelic-ruby-agent/blob/main/LICENSE for complete details.
# frozen_string_literal: true

require_relative 'helpers/config_docs/format'

namespace :newrelic do
  namespace :config do
    desc 'Write every public configuration setting: [text] (default) into ruby-agent-configuration.mdx, [html] into the docs website pages in config-docs/'
    task :docs, [:format] => [] do |t, args|
      format = args[:format] || 'text'
      if format == 'text'
        Format.write_text_file
      elsif format == 'html'
        Format.write_docs_pages
      else
        raise ArgumentError, "Unknown format '#{format}'. Use text or html."
      end
    end

    desc 'Generate the Fleet Control JSON Schema for agent configuration'
    task :schema => [] do
      require File.expand_path(File.join(File.dirname(__FILE__), '..', '..', '.fleetControl', 'schemaGeneration', 'generate_schema.rb'))
      GenerateSchema.run
    end

    desc 'Bump the config schema version from changes since the last release (pass [write] to apply; dry-run otherwise)'
    task :'schema:bump', [:mode] => [] do |t, args|
      require File.expand_path(File.join(File.dirname(__FILE__), '..', '..', '.fleetControl', 'schemaGeneration', 'bump_schema_version.rb'))
      BumpSchemaVersion.run(write: args[:mode] == 'write')
    end
  end
end
