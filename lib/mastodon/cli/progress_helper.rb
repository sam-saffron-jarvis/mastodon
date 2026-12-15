# frozen_string_literal: true

dev_null = Logger.new(File::NULL)

Rails.logger                 = dev_null
ActiveRecord::Base.logger    = dev_null unless Mastodon::QsqlRuntime.ar_free?
ActiveJob::Base.logger       = dev_null
HttpLog.configuration.logger = dev_null if defined?(HttpLog)
Paperclip.options[:log]      = false
Chewy.logger                 = dev_null

require 'ruby-progressbar/outputs/null'

module Mastodon::CLI
  module ProgressHelper
    PROGRESS_FORMAT = '%c/%u |%b%i| %e'

    def create_progress_bar(total = nil)
      ProgressBar.create(
        {
          total: total,
          format: PROGRESS_FORMAT,
        }.merge(progress_output_options)
      )
    end

    def parallelize_with_progress(scope, &block)
      parallelize_batches_with_progress(count: -> { scope.count }, batches: scope.enum_for(:find_in_batches), &block)
    end

    def parallelize_batches_with_progress(count:, batches:)
      fail_with_message 'Cannot run with this concurrency setting, must be at least 1' if options[:concurrency] < 1

      reset_connection_pools!

      progress  = create_progress_bar(count.call)
      pool      = Concurrent::FixedThreadPool.new(options[:concurrency])
      total     = Concurrent::AtomicFixnum.new(0)
      aggregate = Concurrent::AtomicFixnum.new(0)

      # Batching owns cursor order. In particular, media scans advance by ID.
      batches.each do |items|
        futures = items.map do |item|
          Concurrent::Future.execute(executor: pool) do
            if !progress.total.nil? && progress.progress + 1 > progress.total
              # The number of items has changed between start and now,
              # since there is no good way to predict the final count from
              # here, just change the progress bar to an indeterminate one

              progress.total = nil
            end

            progress.log("Processing #{item.id}") if options[:verbose]

            Chewy.strategy(:mastodon) do
              result = begin
                if Mastodon::QsqlRuntime.ar_free?
                  yield(item)
                else
                  ActiveRecord::Base.connection_pool.with_connection { yield(item) }
                end
              ensure
                RedisConnection.pool.checkin if Thread.current[:redis]
                Thread.current[:redis] = nil
              end

              aggregate.increment(result) if result.is_a?(Integer)
            end
          rescue => e
            progress.log pastel.red("Error processing #{item.id}: #{e}")
          ensure
            progress.increment
          end
        end

        total.increment(items.size)
        futures.map(&:value)
      end

      progress.stop

      [total.value, aggregate.value]
    end

    private

    def progress_output_options
      Rails.env.test? ? { output: ProgressBar::Outputs::Null } : {}
    end
  end
end
