# frozen_string_literal: true

# Runs the whole unit suite: ruby -Ilib -Itest test/all.rb
Dir[File.expand_path('*_test.rb', __dir__)].sort.each { |file| require file }
