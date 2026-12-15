# frozen_string_literal: true

require_relative 'base'

module Mastodon::CLI
  class Cache < Base
    desc 'clear', 'Clear out the cache storage'
    def clear
      Rails.cache.clear
      say('OK', :green)
    end

    option :concurrency, type: :numeric, default: 5, aliases: [:c]
    option :verbose, type: :boolean, aliases: [:v]
    desc 'recount TYPE', 'Update hard-cached counters'
    long_desc <<~LONG_DESC
      Update hard-cached counters of TYPE by counting referenced
      records from scratch. TYPE can be "accounts" or "statuses".

      It may take a very long time to finish, depending on the
      size of the database.
    LONG_DESC
    def recount(type)
      case type
      when 'accounts'
        processed = recount_batches(CounterRecount.each_account_page) { |ids| CounterRecount.recount_accounts(ids) }
      when 'statuses'
        processed = recount_batches(CounterRecount.each_status_page) { |ids| CounterRecount.recount_statuses(ids) }
      else
        fail_with_message "Unknown type: #{type}"
      end

      say
      say("OK, recounted #{processed} records", :green)
    end

    private

    def recount_batches(pages)
      batches = pages.lazy.map do |ids|
        size = ids.size.fdiv(options[:concurrency]).ceil
        ids.each_slice(size).map { |slice| CounterRecount::Batch.new(slice) }
      end
      _, processed = parallelize_batches_with_progress(count: -> {}, batches:) do |batch|
        yield batch.ids
        batch.ids.size
      end
      processed
    end
  end
end
