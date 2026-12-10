# frozen_string_literal: true

# The version is read with a regex (not required) so that coverage tooling sees lib/notify_fcm/version.rb run.
version = File.read(File.expand_path('lib/notify_fcm/version.rb', File.dirname(__FILE__)))[/VERSION\s*=\s*'([^']+)'/, 1]

Gem::Specification.new do |gem_spec|
  gem_spec.name = 'notify_fcm'
  gem_spec.version = version
  gem_spec.authors = ['Vipin Kumar', 'Sachin Singh']
  gem_spec.email = 'buffercoder@gmail.com'
  gem_spec.summary = 'Send push notifications through the Firebase Cloud Messaging HTTP v1 API.'
  gem_spec.description = 'Zero-dependency client for the FCM HTTP v1 API: service-account OAuth, retries, concurrent ' \
                         'batches and structured results, plus the deprecated NOTIFY_FCM facade of notify_fcm 1.x.'
  gem_spec.homepage = 'https://github.com/0xV8/Notify-fcm'
  gem_spec.license = 'MIT'
  gem_spec.required_ruby_version = '>= 2.0'
  gem_spec.metadata = {
    'source_code_uri' => 'https://github.com/0xV8/Notify-fcm',
    'changelog_uri' => 'https://github.com/0xV8/Notify-fcm/blob/master/docs/releases/CHANGELOG.md',
    'bug_tracker_uri' => 'https://github.com/0xV8/Notify-fcm/issues',
    'rubygems_mfa_required' => 'true'
  }
  gem_spec.files = Dir['lib/**/*.rb'] + %w[README.md LICENSE]
  gem_spec.require_paths = ['lib']
end
