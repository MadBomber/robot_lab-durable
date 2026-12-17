# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

group :development, :test do
  gem 'debug_me'
  gem 'flay'
  gem 'flog'
  gem 'minitest'
  gem 'minitest-mock' # minitest 6 no longer bundles stub/Mock
  gem 'minitest-reporters'
  gem 'rake',     '~> 13.0'
  gem 'redis' # examples/01_day_trader.rb only
  gem 'reek'
  gem 'rubocop'
end

group :test do
  gem 'simplecov', require: false
end
