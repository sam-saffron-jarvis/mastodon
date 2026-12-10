# frozen_string_literal: true

# Passive dispatch receipt; never wrap a query or force a candidate path.
module ReblogHttpWitness
  def self.capture
    observations = []
    observer = lambda do |event, *, payload|
      label = payload[:label].to_s
      if event == 'sql.active_record'
        observations << ['rails-status-insert'] if payload[:sql].to_s.start_with?('INSERT INTO "statuses"')
      elsif label == 'NativeReblogWriteQueries::InsertGuarded'
        observations << [label, payload[:prepared], payload[:rows], payload[:error]&.class_name]
      elsif label.start_with?('NativeApiAuthQueries::', 'NativeReblogReadQueries::', 'NativeReblogWriteQueries::') || label == 'NativeStatusCreationQueries::QuoteBlockingPair'
        observations << [label]
      end
    end
    result = ActiveSupport::Notifications.subscribed(observer, /\Asql\.(?:active_record|qsql(?:\..+)?)\z/) { yield }
    [result, observations]
  end
end
