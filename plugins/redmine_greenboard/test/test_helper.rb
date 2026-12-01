# frozen_string_literal: true

# Run from the Redmine root:
#   bin/rails redmine:plugins:test NAME=redmine_greenboard
require 'tmpdir'
# __FILE__ (not __dir__) so a plugin linked into plugins/ still finds Redmine's helper.
require File.expand_path('../../../test/test_helper', File.dirname(__FILE__))

module GreenboardMigrationTestHelper
  Migration = RedmineGreenboard::Migration

  FIXTURES = File.expand_path('fixtures/migration', File.dirname(__FILE__))

  def migration_csv(name)
    File.binread(File.join(FIXTURES, "#{name}.csv"))
  end

  # The CSV read the way the admin screen reads it: local times in +zone+
  def from_csv(source, csv = migration_csv(source), zone: 'Tokyo')
    Time.use_zone(zone) { Migration::Sources.klass(source).from_csv(Migration::Table.read(csv)) }
  end
end

# Stands in for Migration::Http in the API sources: answers each path from +routes+ (a value,
# an exception to raise, or a lambda — given the query unless it takes no arguments) and fails on
# any request the test did not expect. +requests+ keeps each path with its query.
class GreenboardFakeHttp
  attr_reader :calls, :requests

  def initialize(routes)
    @routes = routes
    @calls = []
    @requests = []
  end

  def get_json(path, params = {}) = answer(path, params)
  def post_json(path, body) = answer(path, body)

  def download(path, dest)
    answer(path)
    File.binwrite(dest, 'x')
    1
  end

  private

  def answer(path, params = {})
    @calls << path
    @requests << [path, params]
    value = @routes.fetch(path) { raise "unexpected request #{path}" }
    value = value.arity.zero? ? value.call : value.call(params) if value.respond_to?(:call)
    raise value if value.is_a?(Exception)

    value
  end
end

# The parts of Migration::Run a source uses while collecting
class GreenboardFakeRun
  attr_reader :logs, :files_dir

  def initialize(include: [])
    @include = include
    @logs = []
    @files_dir = Dir.mktmpdir('gb-migrate')
  end

  def [](key) = { 'include' => @include }[key.to_s]
  def log(message) = @logs << message
  def progress(_done, _total) = nil
  def heartbeat = nil
  def destroy = FileUtils.rm_rf(@files_dir)
end
