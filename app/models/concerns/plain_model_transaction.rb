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

  NULL_TRANSACTION = NullTransaction.new

  # Kaminari extends ActiveRecord classes with per-model pagination defaults.
  # Plain models keep the same two class-level hooks for admin pages.
  def paginates_per(value = nil)
    if value.nil?
      @paginates_per
    else
      @paginates_per = value
    end
  end

  def default_per_page
    @paginates_per || (defined?(Kaminari) ? Kaminari.config.default_per_page : 40)
  end

  def current_transaction
    if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.respond_to?(:current_transaction) && Mastodon::QsqlRuntime.ar_free?
      Mastodon::QsqlRuntime.current_transaction
    elsif defined?(ActiveRecord::Base)
      ActiveRecord::Base.current_transaction
    else
      NULL_TRANSACTION
    end
  end

  def with_connection(**_options)
    if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.respond_to?(:connection) && Mastodon::QsqlRuntime.ar_free?
      yield Mastodon::QsqlRuntime.connection
    elsif defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:connection_pool)
      ActiveRecord::Base.connection_pool.with_connection(**_options) { |connection| yield connection }
    else
      yield nil
    end
  end
end
