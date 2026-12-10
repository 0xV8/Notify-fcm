# frozen_string_literal: true

task default: :test

desc 'Run the unit suite'
task :test do
  ruby '-Ilib', '-Itest', 'test/all.rb'
end

desc 'Run the unit suite with the 100% line and branch coverage gate (Ruby 4.0)'
task :coverage do
  ENV['COVERAGE'] = '1'
  ruby '-Ilib', '-Itest', 'test/all.rb'
end

desc 'Build the gem, install it into an empty directory and send through it'
task :package_smoke do
  require 'tmpdir'
  Dir.mktmpdir('notify_fcm_smoke') do |dir|
    sh 'gem', 'build', 'notify_fcm.gemspec', '--output', File.join(dir, 'notify_fcm.gem')
    home = File.join(dir, 'gems')
    sh 'gem', 'install', '--local', '--no-document', '--install-dir', home, File.join(dir, 'notify_fcm.gem')
    sh({ 'GEM_HOME' => home, 'GEM_PATH' => home }, RbConfig.ruby, File.expand_path('test/package_smoke.rb', __dir__),
       chdir: dir)
  end
end

desc 'Opt-in checks against the real Google endpoints (NOTIFY_FCM_LIVE=1, no credentials needed)'
task :live do
  abort 'Set NOTIFY_FCM_LIVE=1 to run the live checks.' unless ENV['NOTIFY_FCM_LIVE'] == '1'
  Dir['test/live/*_test.rb'].sort.each { |file| ruby '-Ilib', '-Itest', file }
end
