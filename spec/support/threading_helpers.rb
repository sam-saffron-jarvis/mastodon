# frozen_string_literal: true

require 'concurrent/atomic/cyclic_barrier'

module ThreadingHelpers
  # A committed race winner must finish on its own connection before the
  # request continues. Return its Redis and Rails leases just as the request
  # middleware would; these worker threads do not go through Rack.
  def on_separate_database_connection(model)
    Thread.new do
      model.with_connection(prevent_permanent_checkout: true) { yield }
    ensure
      begin
        RedisConnection.pool.checkin if Thread.current[:redis]
      ensure
        Thread.current[:redis] = nil
        ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
      end
    end.value
  end

  def multi_threaded_execution(thread_count)
    barrier = Concurrent::CyclicBarrier.new(thread_count)

    threads = Array.new(thread_count) do |index|
      Thread.new do
        barrier.wait
        yield(index)
      end
    end

    threads.each(&:join)
  end
end
