# frozen_string_literal: true

# Compatibility for plain ActiveModel records that need the ActiveRecord
# `Model.current_transaction` contract (.open?, .after_commit, .after_rollback)
# while all writes run through the explicit qsql transaction source.
module PlainModelTransaction
  class NullTransaction
    def state = nil
    def closed? = true
    def open? = false
    def joinable? = false
    def before_commit(&block) = block&.call
    def after_commit(*_args, **_options, &block) = block&.call
    def after_rollback(*_args, **_options) = nil
  end

  class ActiveTransaction
    def initialize(state)
      @state = state
    end

    def open? = @state[:depth].to_i.positive?
    def closed? = !open?
    def joinable? = open?

    def before_commit(&block) = open? ? transaction.before_commit(&block) : block&.call

    def after_commit(*args, **options, &block)
      return transaction.after_commit(*args, **options, &block) if transaction.respond_to?(:after_commit)

      block&.call
    end

    def after_rollback(*args, **options, &block)
      return unless open?

      transaction.after_rollback(*args, **options, &block) if transaction.respond_to?(:after_rollback)
    end

    private

    def transaction
      @state[:transaction]
    end
  end

  NULL_TRANSACTION = NullTransaction.new

  def current_transaction
    if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.ar_free?
      state = Thread.current[Mastodon::QsqlRuntime::TX_KEY]
      state ? ActiveTransaction.new(state) : NULL_TRANSACTION
    elsif defined?(ActiveRecord::Base)
      ActiveRecord::Base.current_transaction
    else
      NULL_TRANSACTION
    end
  end
end
