# frozen_string_literal: true

module Mastodon
  # Stock Doorkeeper runs twice: the throttle assigns buckets and the
  # controller authorizes. Both extract credentials independently, but Rails
  # caches the token SELECT (including a miss) until the request writes.
  # Standalone has no general query cache. Share only this one row, never
  # an authenticated token object, owner, application or authorization result.
  class RequestToken
    KEY = :mastodon_request_token
    private_constant :KEY

    def self.during_request
      Thread.current[KEY] = new
      yield
    ensure
      invalidate
    end

    def self.invalidate
      Thread.current[KEY] = nil
    end

    def self.fetch(stored, &block)
      entry = Thread.current[KEY]
      return yield unless entry && QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?

      entry.fetch(stored, &block)
    end

    def fetch(stored)
      return @attributes&.deep_dup if defined?(@key) && @key == stored

      attributes = yield
      @key = stored.dup.freeze
      @attributes = attributes&.deep_dup
      attributes
    end

    def inspect = '#<Mastodon::RequestToken>'
    alias to_s inspect
    def as_json(*) = inspect
    def pretty_print(printer) = printer.text(inspect)
  end
end
