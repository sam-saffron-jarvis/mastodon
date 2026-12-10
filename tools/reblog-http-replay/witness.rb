# frozen_string_literal: true

# Passive dispatch receipt; never wrap a query or force a candidate path.
module ReblogHttpWitness
  KEY = :v2_reblog_ar_counts
  EVENTS = /\A(?:sql\.(?:active_record|qsql(?:\..+)?)|instantiation\.active_record)\z/

  module CheckoutWitness
    def checkout(...)
      Thread.current[KEY][:checkout] += 1 if Thread.current[KEY]
      super
    end
  end

  def self.install!
    ActiveRecord::ConnectionAdapters::ConnectionPool.prepend(CheckoutWitness)
  end

  def self.capture
    observations = []
    counts = Thread.current[KEY] = { sql: 0, instantiation: 0, checkout: 0 }
    observer = lambda do |event, *, payload|
      label = payload[:label].to_s
      if event == 'sql.active_record'
        counts[:sql] += 1
        observations << ['rails-status-insert'] if payload[:sql].to_s.start_with?('INSERT INTO "statuses"')
      elsif event == 'instantiation.active_record'
        counts[:instantiation] += 1
      elsif label == 'NativeReblogWriteQueries::InsertGuarded' || label.start_with?('NativeReblogWriteQueries::DiscardBoost')
        observations << [label, payload[:prepared], payload[:rows], payload[:error]&.class_name]
      elsif label.start_with?('NativeApiAuthQueries::', 'NativeReblogReadQueries::', 'NativeReblogWriteQueries::') || label == 'NativeStatusCreationQueries::QuoteBlockingPair'
        observations << [label]
      end
    end
    result = ActiveSupport::Notifications.subscribed(observer, EVENTS) { yield }
    [result, observations, counts]
  ensure
    Thread.current[KEY] = nil
  end
end
