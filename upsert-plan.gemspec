# frozen_string_literal: true

Gem::Specification.new do |s|
  s.name = 'upsert-plan'
  s.version = '1.0.0'
  s.summary = 'Plan an upsert by a unique key: which rows of one CSV are inserts, updates or unchanged against another CSV'
  s.description = 'Ruby CLI and library: compare an existing CSV with an incoming CSV by a key (one column or several), list the inserts, the updates with column: old -> new, the unchanged rows and the existing keys missing from the incoming file. It calls no API and deletes nothing. Offline.'
  s.authors = ['OneGTMLab']
  s.homepage = 'https://www.onegtmlab.dev/tool-directory/crm/freshsales'
  s.license = 'MIT'
  s.required_ruby_version = '>= 2.7'
  s.files = Dir['lib/**/*.rb', 'bin/*', 'README.md', 'LICENSE']
  s.bindir = 'bin'
  s.executables = ['upsert-plan']
  s.add_dependency 'csv'
  s.metadata = {
    'source_code_uri' => 'https://github.com/jaizendra-netizen/upsert-plan'
  }
end
